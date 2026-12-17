// Ported 1:1 from kit/kit/.../kit/touch/Scroll.kt (GPL-3.0-or-later).
//
// The fling / coasting / overscroll physics of a list. This is pure numeric
// logic: no Compose, no coroutines. The only platform-bound piece in the
// original is `Fling.Platform`, which wraps a Compose FloatDecayAnimationSpec
// and a VelocityTracker; HarmonyOS has no equivalent, so the port keeps the
// `Fling.Board` path (the original's default and the one every list here uses)
// in full, and models Platform as a no-op decay that falls through to the
// board math. `Track` is the one seam the host fills: `by(delta)` moves the
// list and returns how much it actually used, `atEnd(fwd)` reports the edge.
//
// Float boundaries are reproduced with Math.fround: retention.pow, the exp
// decay in the return-to-edge loop, and lead() all divide/multiply in Float in
// Kotlin. Integer ms are kept as JS numbers (exact up to 2^53, far past the
// millisecond clocks used here).

import { Tok } from '../../gen/Tok';
import { Curves } from '../motion/Curves';
import { px } from '../Fonts';

const MS_PER_S = 1000;
const SAMPLES = 32;
const NO_TIME = Number.MIN_SAFE_INTEGER;

// 全局 List 手感参数（board 单位；改这里对所有列表页生效）。
/** 惯性衰减：0.945/16ms，一次正常轻扫约滑 500~700px，不再只挪一两行。 */
const LIST_RETENTION = 0.945;
/** 松手后速度低于 16u/s（约 85px/s）就停，避免尾部慢速爬行。 */
const LIST_FLING_STOP = 16;
/** 触顶/触底拉伸上限 24u（1272px 屏约 128px），回弹幅度肉眼可见。 */
const LIST_OVERSCROLL_CAP = 24;
/** 惯性撞边时的过冲系数（px / 1000px/s），最高到上限。 */
const LIST_OVERSCROLL_LEAD = 44;
/** 列表回弹的总时长（ms）：cubicOut 收尾，260ms 内干净落回边缘，不拖长尾。 */
const LIST_OVERSCROLL_BACK_MS = 260;

export enum Kind { List, Quickplay, Grid }

export enum Edge { Follow, Lead }

/** `Fling`: only Board is a platform-independent decay. */
export class Fling {
  static readonly Board: Fling = new Fling(0, false);

  /** Platform decay is unsupported on HarmonyOS; kept as a tagged value. */
  static platform(cap: number): Fling {
    return new Fling(cap, true);
  }

  readonly cap: number;
  readonly platform: boolean;

  private constructor(cap: number, platform: boolean) {
    this.cap = cap;
    this.platform = platform;
  }
}

/** `Track`: the host's list motion. */
export interface Track {
  readonly canMove: boolean;
  by(delta: number): number;
  atEnd(forward: boolean): boolean;
}

function f(v: number): number {
  return Math.fround(v);
}

/** `Velocity`: a fixed-window, fixed-sample velocity estimator. */
export class Velocity {
  private readonly ms: number[] = [];
  private readonly y: number[] = [];
  private readonly windowMs: number;

  constructor(windowMs: number) {
    this.windowMs = windowMs;
  }

  add(t: number, v: number): void {
    while (this.ms.length > 1 && this.ms[1] <= t - this.windowMs) {
      this.ms.shift();
      this.y.shift();
    }
    if (this.ms.length === SAMPLES) {
      this.ms.shift();
      this.y.shift();
    }
    this.ms.push(t);
    this.y.push(v);
  }

  perS(): number {
    if (this.ms.length <= 1) {
      return 0;
    }
    const lt = this.ms[this.ms.length - 1];
    const at = lt - this.windowMs;
    let tAt = this.ms[0];
    let yAt = this.y[0];
    if (tAt < at) {
      let i = 0;
      while (this.ms[i + 1] < at) {
        i++;
      }
      const frac = f(f(at - this.ms[i]) / f(this.ms[i + 1] - this.ms[i]));
      yAt = f(f(this.y[i + 1] - this.y[i]) * frac + this.y[i]);
      tAt = at;
    }
    const dt = lt - tAt;
    if (dt <= 0) {
      return 0;
    }
    return f(f(f(this.y[this.y.length - 1] - yAt) * MS_PER_S) / dt);
  }

  clear(): void {
    this.ms.length = 0;
    this.y.length = 0;
  }
}

/** `Scroll`: the gesture-to-motion state machine of one list. */
export class Scroll {
  readonly kind: Kind;
  private readonly hasForm: boolean;
  private readonly retention: number;
  private readonly backMs: number;
  private readonly k: number;
  private readonly stop: number;
  private readonly min: number;
  private readonly cap: number;
  private readonly room: number;
  private readonly land: number;
  private readonly maxStep: number;
  private readonly edge: Edge;
  private readonly track: Track;

  over: number = 0;
  v: number = 0;
  flinging: boolean = false;
  returning: boolean = false;
  dragging: boolean = false;

  private raw: number = 0;
  private finger: number = 0;
  private last: number = NO_TIME;
  private v0: number = 0;
  private clock: number = 0;
  private pos: number = 0;
  private end: number = 0;
  private past: boolean = false;
  private easeFrom: number = 0;
  private easeAt: number = NO_TIME;
  /** List 的回弹起点与起点时刻：cubicOut 固定时长收口。 */
  private listFrom: number = 0;
  private listAt: number = NO_TIME;

  constructor(kind: Kind, touchPpu: number, stdPpu: number, ppu: number,
    track: Track, edge: Edge = Edge.Follow, fling: Fling = Fling.Board) {
    this.track = track;
    this.kind = kind;
    this.hasForm = fling.platform;
    // 全局列表手感调优（仅 List，Quickplay 保持原参数）：
    //  · retention 0.83 → 0.945：0.83 时松手约 0.08s 的指尖速度就衰减完，一划只走一两行；
    //  · stop 1u → 16u：衰减尾部不走无意义的慢速爬行，干脆停住；
    //  · 超滚 7.1u → 23u（1272px 屏约 122px 上限的一半左右），回弹肉眼可见；
    //  · lead 7 → 20：惯性撞边时按速度给出的过冲更明显。
    this.retention = f(kind === Kind.List ? LIST_RETENTION
      : (kind === Kind.Quickplay ? Tok.motion_qpFlingRetention : Tok.motion_flingRetention));
    this.backMs = f(kind === Kind.List ? LIST_OVERSCROLL_BACK_MS
      : (kind === Kind.Quickplay ? Tok.motion_overscrollBackQp : 0));
    this.k = f(f(MS_PER_S / f(Tok.motion_flingTick)) * f(-Math.log(this.retention)));
    this.stop = Math.trunc(px(kind === Kind.Quickplay ? Tok.motion_qpFlingStop
      : (kind === Kind.List ? LIST_FLING_STOP : Tok.flingStop), touchPpu));
    this.min = Math.trunc(px(Tok.flingMin, touchPpu));
    this.cap = this.hasForm ? fling.cap : Math.trunc(px(Tok.flingCap, touchPpu));
    this.room = Math.trunc(px(kind === Kind.List ? LIST_OVERSCROLL_CAP : Tok.motion_overscrollCap, stdPpu));
    this.land = f(Tok.motion_overscrollLand * ppu);
    this.maxStep = Math.trunc(Tok.motion_flingMaxStep);
    this.edge = edge;
  }

  get moving(): boolean {
    return this.flinging || this.returning;
  }

  private lead(v: number): number {
    const k: number = this.kind === Kind.List ? LIST_OVERSCROLL_LEAD : Tok.motion_overscrollLead;
    return f(Math.min(Math.abs(v) * k / MS_PER_S, this.room));
  }

  /** `keep(dt)`: retention ^ (dt / tick), in Float. */
  keep(dt: number): number {
    return f(Math.pow(this.retention, f(dt / f(Tok.motion_flingTick))));
  }

  travel(dt: number): number {
    const oneMinus = f(1 - this.keep(dt));
    return f(oneMinus / this.k);
  }

  private ends(): boolean {
    return this.kind !== Kind.Grid && this.track.canMove;
  }

  flingVelocity(fingerV: number): number {
    if (!this.hasForm && Math.abs(fingerV) < this.min) {
      return 0;
    }
    if (this.hasForm && Math.abs(fingerV) <= 1) {
      return 0;
    }
    return -clamp(fingerV, -this.cap, this.cap);
  }

  /** `grab(at)`: returns whether a running fling was still fast at `at`. */
  grab(at: number): boolean {
    const fast = this.flinging && (at < this.last
      ? Math.abs(this.v) >= f(this.min * this.keep(f(this.last - at)))
      : f(Math.abs(this.v) * this.keep(f(at - this.last))) >= this.min);
    this.halt();
    return fast;
  }

  halt(): void {
    if (this.returning) {
      this.over = 0;
    }
    this.returning = false;
    this.past = false;
    this.easeAt = NO_TIME;
    this.listAt = NO_TIME;
    this.listFrom = 0;
    this.dragging = false;
    this.flinging = false;
    this.v = 0;
  }

  begin(y: number): void {
    this.halt();
    this.raw = this.over;
    this.finger = y;
    this.dragging = true;
  }

  drag(y: number, fingerV: number = 0): void {
    if (this.past) {
      this.finger = y;
      return;
    }
    let rest = f(this.finger - y);
    this.finger = y;
    if (this.raw !== 0 && rest !== 0 && Math.sign(rest) !== Math.sign(this.raw)) {
      const take = f(Math.min(Math.abs(rest), Math.abs(this.raw)) * Math.sign(rest));
      this.raw = f(this.raw + take);
      rest = f(rest - take);
    }
    if (rest !== 0) {
      const used = this.track.by(rest);
      if (this.track.atEnd(rest > 0)) {
        this.raw = f(this.raw + f(rest - used));
      }
    }
    const r = this.ends() ? this.room : 0;
    if (this.edge === Edge.Lead && r > 0 && this.raw !== 0) {
      this.past = true;
      this.over = f(this.lead(fingerV) * Math.sign(this.raw));
      this.raw = this.over;
      this.returning = this.over !== 0;
      this.last = NO_TIME;
      return;
    }
    if (r > 0 && Math.abs(this.raw) > 0) {
      // 柔性橡皮筋：起手仍 1:1 跟手，越拉越沉，渐近贴近上限，不再一过头就硬顶住。
      const mag = Math.min(Math.abs(this.raw), r * 8);
      const damp = f(r * (1 - Math.exp(-f(mag / r))));
      this.over = f(this.raw < 0 ? -damp : damp);
    } else {
      this.over = clamp(this.raw, -r, r);
    }
  }

  endDrag(): void {
    if (!this.dragging) {
      return;
    }
    this.dragging = false;
    this.past = false;
    if (this.over !== 0 && !this.returning) {
      this.returning = true;
      this.last = NO_TIME;
      this.listAt = NO_TIME;
      this.listFrom = this.over;
    }
  }

  release(now: number, fingerV: number): void {
    if (this.past) {
      this.past = false;
      this.dragging = false;
      return;
    }
    this.halt();
    if (this.over !== 0) {
      this.returning = true;
      this.last = now;
      if (this.kind === Kind.List) {
        this.listFrom = this.over;
        this.listAt = now;
      }
      if (this.kind === Kind.Quickplay) {
        this.easeFrom = this.over;
        this.easeAt = now;
      }
      return;
    }
    const pv = this.flingVelocity(fingerV);
    if (!this.hasForm && Math.abs(pv) < this.stop) {
      return;
    }
    if (this.hasForm && pv === 0) {
      return;
    }
    this.v = pv;
    this.last = now;
    this.flinging = true;
  }

  private hit(delta: number): boolean {
    const used = this.track.by(delta);
    if (Math.abs(used) >= Math.abs(delta) || !this.track.atEnd(delta > 0)) {
      return false;
    }
    if (this.ends()) {
      this.over = f(this.lead(this.v) * Math.sign(delta));
      this.flinging = false;
      this.v = 0;
      this.returning = this.over !== 0;
      this.listAt = NO_TIME;
    } else {
      this.halt();
    }
    return true;
  }

  /** `step(now)`: advance the physics; returns true when motion is active. */
  step(now: number): boolean {
    if (this.returning && this.easeAt !== NO_TIME) {
      const e = f(f(now - this.easeAt) / Tok.motion_overscrollReleaseQp);
      this.over = e >= 1 ? 0 : f(this.easeFrom * f(1 - Curves.sine.at(Math.max(e, 0))));
      this.returning = this.over !== 0;
      if (!this.returning) {
        this.easeAt = NO_TIME;
      }
      return true;
    }
    // List 的触顶/触底与撞边回弹：cubicOut 固定 260ms 弹性落位，
  // 比指数衰减的长尾更干脆，也不会在最后几像素慢慢爬。
    if (this.returning && this.kind === Kind.List) {
      if (this.listAt === NO_TIME) {
        this.listFrom = this.over;
        this.listAt = now;
      }
      const t = clamp((now - this.listAt) / LIST_OVERSCROLL_BACK_MS, 0, 1);
      this.over = t >= 1 ? 0 : f(this.listFrom * f(1 - Curves.cubicOut.at(t)));
      this.returning = this.over !== 0;
      if (!this.returning) {
        this.listAt = NO_TIME;
        this.listFrom = 0;
      }
      return true;
    }
    if (this.returning) {
      let dt = this.last === NO_TIME ? 0 : Math.max(0, now - this.last);
      this.last = now;
      let d = this.over;
      while (dt > 0 && Math.abs(d) >= this.land) {
        d = f(d * Math.exp(-Math.min(dt, this.maxStep) / this.backMs));
        dt -= this.maxStep;
      }
      this.over = Math.abs(d) < this.land ? 0 : d;
      this.returning = this.over !== 0;
      return true;
    }
    if (!this.flinging) {
      return false;
    }
    const dt = this.last === NO_TIME ? 0 : clamp(now - this.last, 0, this.maxStep);
    this.last = now;
    if (dt === 0) {
      return true;
    }
    if (this.hit(f(this.v * this.travel(dt)))) {
      return true;
    }
    this.v = f(this.v * this.keep(dt));
    if (Math.abs(this.v) < this.stop) {
      this.halt();
    }
    return true;
  }
}

function clamp(v: number, lo: number, hi: number): number {
  return v < lo ? lo : (v > hi ? hi : v);
}
