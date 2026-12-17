// Ported 1:1 from kit/kit/.../kit/motion/Motion.kt (GPL-3.0-or-later).
//
// Fidelity notes. Kotlin's Float is 32-bit and ArkTS numbers are doubles, so
// every Float boundary is reproduced with Math.fround, exactly as Curves.ets
// does:
//   * a `Float` parameter or field  -> fround on the way in
//   * a `Float` return               -> fround on the way out
//   * `Float` arithmetic in between  -> fround after each operation, since
//     Kotlin evaluates each `+`, `*`, `/` on Floats and rounds to Float
// `roundToInt` on a Float is round-half-up toward +Infinity, which is
// Math.floor(v + 0.5) for the values here; `Math.round` in JS is floor(v+0.5)
// too, so they agree except at the 0.49999999999999994 boundary that
// Curves.ets handles separately.

import type { Curve } from './Curves';
import { Curves } from './Curves';
import { Tok } from '../../gen/Tok';

const PRESS_STEPS = 16.0;
const LOG_STEPS = 10.0;
const MS_PER_S = 1000.0;

function f(v: number): number {
  return Math.fround(v);
}

/** Kotlin's `Float.roundToInt()`: ties round toward +Infinity. */
function roundToInt(v: number): number {
  return Math.round(v);
}

/** Kotlin's `(t * by).toInt()`: truncation toward zero. */
function toInt(v: number): number {
  return v < 0 ? Math.ceil(v) : Math.floor(v);
}

function coerceIn(v: number, lo: number, hi: number): number {
  return v < lo ? lo : (v > hi ? hi : v);
}

/**
 * A monotonically increasing counter, as Motion.kt's module-level `motionSeq`.
 * `Overlay.moved()` and `OverlayGate` both read it.
 */
class Seq {
  static value: number = 0;

  static next(): number {
    Seq.value++;
    return Seq.value;
  }
}

export function motionSeq(): number {
  return Seq.value;
}

export function lerp(a: number, b: number, t: number): number {
  return f(f(a) + f(f(f(b) - f(a)) * f(t)));
}

export class Leg {
  readonly from: number;
  readonly to: number;
  readonly delay: number;
  readonly dur: number;
  readonly curve: Curve;

  constructor(from: number, to: number, delay: number, dur: number, curve: Curve = Curves.linear) {
    this.from = f(from);
    this.to = f(to);
    this.delay = f(delay);
    this.dur = f(dur);
    this.curve = curve;
  }

  get end(): number {
    return f(this.delay + this.dur);
  }

  at(e: number): number {
    if (this.dur <= 0) {
      return f(e) >= this.delay ? this.to : this.from;
    }
    if (f(e) <= this.delay) {
      return this.from;
    }
    if (f(e) >= this.end) {
      return this.to;
    }
    return lerp(this.from, this.to, this.curve.at(f(f(f(e) - this.delay) / this.dur)));
  }
}

export class Sheet {
  readonly scrim: number;
  readonly dy: number;
  readonly alpha: number;

  constructor(scrim: number, dy: number, alpha: number) {
    this.scrim = scrim;
    this.dy = dy;
    this.alpha = alpha;
  }
}

export class SheetLook {
  rise: number;
  alpha: number;
  scrim: number;

  constructor(rise: number, alpha: number, scrim: number) {
    this.rise = f(rise);
    this.alpha = f(alpha);
    this.scrim = f(scrim);
  }
}

export class JumpLook {
  dyU: number;
  alpha: number;
  page: number;

  constructor(dyU: number, alpha: number, page: number) {
    this.dyU = f(dyU);
    this.alpha = f(alpha);
    this.page = f(page);
  }
}

export class PanelLook {
  dyU: number;
  alpha: number;

  constructor(dyU: number, alpha: number) {
    this.dyU = f(dyU);
    this.alpha = f(alpha);
  }
}

function prog(e: number, d: number): number {
  if (f(d) <= 0) {
    return 1.0;
  }
  return coerceIn(f(f(e) / f(d)), 0.0, 1.0);
}

export function sheetIn(e: number): SheetLook {
  return new SheetLook(
    Curves.easeOut.at(prog(e, Tok.motion_sheet)),
    Curves.easeOut.at(prog(e, Tok.motion_sheetFade)),
    Curves.easeOut.at(prog(e, Tok.motion_sheetScrimIn)),
  );
}

function share(t: number, by: number): number {
  return f(toInt(f(f(t) * f(by))));
}

export function sheetOut(e: number, from: SheetLook): SheetLook {
  return new SheetLook(
    f(from.rise * f(1.0 - prog(e, share(Tok.motion_sheetClose, from.rise)))),
    f(from.alpha * f(1.0 - Curves.smoothStep.at(prog(e, share(Tok.motion_sheetCloseFade, from.alpha))))),
    f(from.scrim * f(1.0 - Curves.easeOut.at(prog(e, share(Tok.motion_sheetScrimOut, from.scrim))))),
  );
}

export function sheetInMs(): number {
  return toInt(Math.max(Tok.motion_sheet, Tok.motion_sheetFade, Tok.motion_sheetScrimIn));
}

export function sheetOutMs(from: SheetLook): number {
  return toInt(Math.max(
    share(Tok.motion_sheetClose, from.rise),
    share(Tok.motion_sheetCloseFade, from.alpha),
    share(Tok.motion_sheetScrimOut, from.scrim),
  ));
}

export function panelInMs(): number {
  return toInt(Math.max(
    f(Tok.motion_panelInDelay + Tok.motion_panelIn),
    f(Tok.motion_panelFadeDelay + Tok.motion_panelFade),
  ));
}

export function panelOutMs(): number {
  return toInt(f(Tok.motion_panelOutFade - Tok.motion_panelOutFadeLead));
}

export function panelIn(e: number): PanelLook {
  return new PanelLook(
    lerp(Tok.motion_panelRise, 0.0, Curves.linear.at(prog(e - toInt(Tok.motion_panelInDelay), Tok.motion_panelIn))),
    Curves.easeOut.at(prog(e - toInt(Tok.motion_panelFadeDelay), Tok.motion_panelFade)),
  );
}

export function panelOut(e: number, from: PanelLook): PanelLook {
  return new PanelLook(
    f(from.dyU + f(f(Tok.motion_panelOutSpeed * f(Math.max(0, e + toInt(Tok.motion_panelOutLead)))) / f(MS_PER_S))),
    f(from.alpha * f(1.0 - prog(e + toInt(Tok.motion_panelOutFadeLead), Tok.motion_panelOutFade))),
  );
}

export function jumpInMs(): number {
  return toInt(Math.max(
    Tok.motion_jumpPageOut,
    f(Tok.motion_jumpInDelay + Math.max(Tok.motion_jumpRiseIn, Tok.motion_jumpIn)),
  ));
}

export function jumpOutMs(): number {
  return toInt(Math.max(
    Tok.motion_jumpCloseIn,
    Tok.motion_jumpOut,
    f(Tok.motion_jumpPageInDelay + Tok.motion_jumpPageIn),
  ));
}

export function jumpIn(e: number): JumpLook {
  const r = e - toInt(Tok.motion_jumpInDelay);
  return new JumpLook(
    f(f(1.0 - Curves.easeOut.at(prog(r, Tok.motion_jumpRiseIn))) * f(Tok.jumpPitch)),
    Curves.easeOut.at(prog(r, Tok.motion_jumpIn)),
    f(1.0 - Curves.expOut6.at(prog(e, Tok.motion_jumpPageOut))),
  );
}

export function jumpOut(e: number, from: JumpLook): JumpLook {
  return new JumpLook(
    lerp(from.dyU, f(-Tok.motion_jumpCloseRise), Curves.easeOut.at(prog(e, Tok.motion_jumpCloseIn))),
    f(from.alpha * f(1.0 - Curves.cubicOut.at(prog(e, Tok.motion_jumpOut)))),
    lerp(from.page, 1.0, prog(e - toInt(Tok.motion_jumpPageInDelay), Tok.motion_jumpPageIn)),
  );
}

export class Modal {
  readonly scrim: number;
  readonly alpha: number;
  readonly scale: number;

  constructor(scrim: number, alpha: number, scale: number) {
    this.scrim = f(scrim);
    this.alpha = f(alpha);
    this.scale = f(scale);
  }
}

export enum OverKind { Sheet, Dlg, Jump, Volume, Adjust, Keyboard }

export interface OverHud {
  readonly hiding: boolean;

  opening(now: number): boolean;

  closing(now: number): boolean;

  visible(now: number): boolean;

  wakeAt(now: number): number | null;

  hide(now: number): void;

  dismiss(): void;
}

export class Overlay {
  readonly kind: OverKind;
  private readonly hud: OverHud | null;
  private readonly commit: () => void;

  private start_: number = 0;
  private closed: boolean = false;
  private risen_: number = -1;
  private riseEnd_: number = -1;
  private backMs: number = -1;
  private backFrom: number = 1.0;
  private backO: number = 1.0;
  private sheetFrom: SheetLook = new SheetLook(1.0, 1.0, 1.0);
  private jumpFrom: JumpLook = new JumpLook(0.0, 1.0, 0.0);
  private panelFrom: PanelLook = new PanelLook(0.0, 1.0);
  lead: number = 0;
  back: (() => boolean) | null = null;
  landed: (() => void) | null = null;
  private stopFn: (() => void) | null = null;
  private revision_: number = 0;
  private movedSeq_: number = 0;

  constructor(kind: OverKind, hud: OverHud | null = null, commit: () => void = (): void => {
  }) {
    this.kind = kind;
    this.hud = hud;
    this.commit = commit;
  }

  get start(): number {
    return this.start_;
  }

  /**
   * `hud`: the original's field is `internal`, and PageStack reads it to tell a
   * sheet (which has no hud and lands on its own) from an overlay that reports
   * its own progress. A getter keeps it read-only from outside.
   */
  get hudOf(): OverHud | null {
    return this.hud;
  }

  get closing(): boolean {
    const h = this.hud;
    return h !== null ? h.hiding : this.closed;
  }

  get risen(): number {
    return this.risen_;
  }

  get riseEnd(): number {
    return this.riseEnd_;
  }

  get revision(): number {
    return this.revision_;
  }

  get movedSeq(): number {
    return this.movedSeq_;
  }

  setStop(fn: (() => void) | null): void {
    this.stopFn = fn;
  }

  moved(): void {
    this.movedSeq_ = Seq.next();
  }

  open(now: number): void {
    this.start_ = now;
    this.closed = false;
    this.backMs = -1;
    this.risen_ = -1;
    this.riseEnd_ = -1;
    this.revision_++;
    this.moved();
  }

  rise(now: number): void {
    if (this.risen_ < 0 && !this.closing && !this.moving(now)) {
      this.risen_ = Math.max(now, this.start_ + this.dur());
    }
  }

  dur(): number {
    const h = this.hud;
    if (h !== null) {
      return 0;
    }
    if (this.kind === OverKind.Sheet) {
      return this.closing ? sheetOutMs(this.sheetFrom) : sheetInMs();
    }
    if (this.closing && this.backMs >= 0) {
      return this.backMs;
    }
    if (this.kind === OverKind.Dlg) {
      return toInt(this.closing ? Tok.motion_dialogHide : Tok.motion_dialog);
    }
    if (this.kind === OverKind.Keyboard) {
      return this.closing ? panelOutMs() : panelInMs();
    }
    return toInt(this.lead) + (this.closing ? jumpOutMs() : jumpInMs());
  }

  private progress(e: number, d: number): number {
    if (d <= 0) {
      return 1.0;
    }
    return coerceIn(f(f(e) / f(d)), 0.0, 1.0);
  }

  close(now: number): void {
    const h = this.hud;
    if (h !== null) {
      if (h.hiding) {
        return;
      }
      this.commit();
      h.hide(now);
      return;
    }
    if (this.closing) {
      return;
    }
    const stop = this.stopFn;
    if (stop !== null) {
      stop();
    }
    this.backMs = -1;
    const e = now - this.start_;
    const d = this.dur();
    if (this.kind === OverKind.Sheet) {
      this.sheetFrom = e <= 0 ? new SheetLook(0.0, 0.0, 0.0) : (e < d ? sheetIn(e) : new SheetLook(1.0, 1.0, 1.0));
    }
    if (this.kind === OverKind.Jump) {
      this.jumpFrom = e < d ? jumpIn(e - this.lead) : new JumpLook(0.0, 1.0, 0.0);
    }
    if (this.kind === OverKind.Keyboard) {
      this.panelFrom = e < d ? panelIn(e) : new PanelLook(0.0, 1.0);
    }
    if (this.kind === OverKind.Jump && e > 0) {
      this.closed = true;
      this.start_ = now;
      this.revision_++;
      this.moved();
      return;
    }
    if (e <= 0) {
      this.backMs = 0;
      this.backFrom = 0.0;
      this.backO = 0.0;
    } else if (e < d) {
      const t = this.progress(e, d);
      if (this.kind === OverKind.Dlg) {
        const hide = toInt(Tok.motion_dialogHide);
        this.backO = Curves.pop.at(t);
        this.backFrom = lerp(Tok.motion_dialogScale, 1.0, Curves.bezierPop.at(t));
        if (this.backO >= 1.0) {
          this.backMs = hide;
        } else if (this.backO <= 0.0) {
          this.backMs = 0;
        } else {
          this.backMs = hide - Math.min(hide, roundToInt(f(f(f(-hide) / LOG_STEPS) * f(Math.log2(this.backO)))));
        }
      }
    }
    this.closed = true;
    this.start_ = now;
    this.revision_++;
    this.moved();
  }

  wakeAt(now: number): number | null {
    const h = this.hud;
    return h !== null ? h.wakeAt(now) : null;
  }

  done(now: number): boolean {
    const h = this.hud;
    if (h !== null) {
      return !h.visible(now);
    }
    return this.closing && now - this.start_ >= this.dur();
  }

  drop(): void {
    const h = this.hud;
    if (h === null) {
      return;
    }
    this.commit();
    h.dismiss();
  }

  land(now: number): boolean {
    if (this.hud !== null) {
      return false;
    }
    if (this.closing) {
      return true;
    }
    if (this.riseEnd_ < 0) {
      this.riseEnd_ = this.start_ + this.dur();
    }
    this.start_ = now - this.dur();
    this.revision_++;
    return false;
  }

  moving(now: number): boolean {
    const h = this.hud;
    if (h !== null) {
      return h.opening(now) || h.closing(now);
    }
    return now - this.start_ < this.dur();
  }

  sheetLook(now: number): SheetLook {
    return this.closing ? sheetOut(now - this.start_, this.sheetFrom) : sheetIn(now - this.start_);
  }

  sheet(now: number): Sheet {
    const l = this.sheetLook(now);
    return new Sheet(f(l.scrim * f(Tok.motion_sheetScrim)), f(1.0 - l.rise), l.alpha);
  }

  dialog(now: number): Modal {
    const back = this.closing && this.backMs >= 0;
    const t = this.progress(now - this.start_, back ? toInt(Tok.motion_dialogHide) : this.dur());
    const pop = Curves.pop.at(t);
    const o = !this.closing ? pop : (back ? f(this.backO * f(1.0 - pop)) : f(1.0 - pop));
    const s = !this.closing ? lerp(Tok.motion_dialogScale, 1.0, Curves.bezierPop.at(t)) : (back ? this.backFrom : 1.0);
    return new Modal(f(f(Tok.motion_dialogScrim) * o), o, s);
  }

  jumpLook(now: number): JumpLook {
    if (!this.closing) {
      return jumpIn(now - this.start_ - this.lead);
    }
    if (this.backMs >= 0) {
      return new JumpLook(0.0, 0.0, 1.0);
    }
    return jumpOut(now - this.start_ - this.lead, this.jumpFrom);
  }

  jump(now: number): number {
    return this.jumpLook(now).alpha;
  }

  panelLook(now: number): PanelLook {
    return this.closing ? panelOut(now - this.start_, this.panelFrom) : panelIn(now - this.start_);
  }
}

export class Pivot {
  readonly stripDx: number;
  readonly stripAlpha: number;
  readonly rowsDx: number;
  readonly rowsAlpha: number;
  readonly rowsIn: boolean;

  constructor(stripDx: number, stripAlpha: number, rowsDx: number, rowsAlpha: number, rowsIn: boolean) {
    this.stripDx = f(stripDx);
    this.stripAlpha = f(stripAlpha);
    this.rowsDx = f(rowsDx);
    this.rowsAlpha = f(rowsAlpha);
    this.rowsIn = rowsIn;
  }
}

export function pivotAt(e: number, dir: number): Pivot {
  const d = f(dir);
  const out = f(Tok.motion_pivotOut);
  if (f(e) < out) {
    return new Pivot(
      0.0,
      1.0,
      f(f(f(-d) * f(Tok.motion_pivotPaneSpeed) * f(e)) / f(MS_PER_S)),
      f(1.0 - f(f(e) / out)),
      false,
    );
  }
  const k = f(f(e) - out);
  const s = f(1.0 - Curves.easeOut.at(coerceIn(f(k / f(Tok.motion_pivotRows)), 0.0, 1.0)));
  return new Pivot(
    0.0,
    1.0,
    f(f(d) * f(Tok.motion_pivotRowInShift) * s),
    coerceIn(f(k / f(Tok.motion_pivotRowFade)), 0.0, 1.0),
    true,
  );
}

export class PivotMotion {
  private at: number = -1;
  private back: number = -1;
  private dir: number = 1;
  private from: number = 0.0;
  private stamp: number = 0;
  private ready: boolean = false;
  private offset_: number = 0.0;
  private dragging_: boolean = false;

  get offset(): number {
    return this.offset_;
  }

  get dragging(): boolean {
    return this.dragging_;
  }

  begin(now: number, dir: number, from: number = 0.0): void {
    this.at = now;
    this.back = -1;
    this.dir = dir;
    this.from = f(from);
    this.offset_ = 0.0;
    this.dragging_ = false;
    this.ready = false;
  }

  drag(dx: number): void {
    this.dragging_ = true;
    this.at = -1;
    this.back = -1;
    this.offset_ = f(dx);
  }

  release(now: number): void {
    if (!this.dragging_) {
      return;
    }
    this.dragging_ = false;
    this.ready = false;
    this.from = this.offset_;
    this.offset_ = 0.0;
    this.back = now;
  }

  end(): void {
    this.at = -1;
    this.back = -1;
    this.offset_ = 0.0;
    this.from = 0.0;
    this.dragging_ = false;
    this.ready = false;
  }

  prepare(stamp: number): void {
    this.ready = true;
    this.stamp = stamp;
  }

  prepared(stamp: number): boolean {
    return this.ready && this.stamp === stamp;
  }

  active(now: number): boolean {
    if (this.dragging_) {
      return true;
    }
    if (this.back >= 0) {
      return now - this.back < Tok.motion_pivotStrip;
    }
    return this.at >= 0 && now - this.at < f(Tok.motion_pivotOut + Math.max(Tok.motion_pivotRows, Tok.motion_pivotRowFade));
  }

  switching(now: number): boolean {
    return this.at >= 0 && this.active(now);
  }

  entering(now: number): boolean {
    return this.at >= 0 && this.active(now) && now - this.at >= Tok.motion_pivotOut;
  }

  alpha(now: number): number {
    if (this.dragging_ || this.at < 0) {
      return 1.0;
    }
    const e = now - this.at;
    const out = f(Tok.motion_pivotOut);
    if (f(e) < out) {
      return f(1.0 - f(f(e) / out));
    }
    const k = f(f(e) - out);
    return f(k) >= f(Tok.motion_pivotRowFade) ? 1.0 : f(k / f(Tok.motion_pivotRowFade));
  }

  dx(now: number, ppu: number): number {
    if (this.dragging_) {
      return roundToInt(f(this.offset_ * f(ppu)));
    }
    if (this.back >= 0) {
      const d = f(Tok.motion_pivotStrip);
      const e = coerceIn(now - this.back, 0, toInt(d));
      return roundToInt(f(f(this.from * f(1.0 - Curves.expOut6.at(f(f(e) / d)))) * f(ppu)));
    }
    if (this.at < 0) {
      return 0;
    }
    const e = Math.max(0, now - this.at);
    if (f(e) < f(Tok.motion_pivotOut)) {
      return roundToInt(f(f(this.from - f(f(f(f(this.dir) * f(Tok.motion_pivotPaneSpeed)) * f(e)) / f(MS_PER_S))) * f(ppu)));
    }
    const k = coerceIn(f(f(e) - f(Tok.motion_pivotOut)), 0.0, f(Tok.motion_pivotRows));
    return roundToInt(f(f(f(this.dir) * f(f(Tok.motion_pivotRowInShift) * f(1.0 - Curves.easeOut.at(f(k / f(Tok.motion_pivotRows)))))) * f(ppu)));
  }

  thumbIn(now: number): boolean {
    return !this.active(now) || this.entering(now);
  }

  thumbAlpha(now: number): number {
    return this.active(now) ? this.alpha(now) : 1.0;
  }
}

export class Tw {
  private start_: number = 0.0;
  private dur_: number = 0.0;
  private from_: number = 0.0;
  private to_: number = 0.0;
  private curve: Curve = Curves.linear;

  get start(): number {
    return this.start_;
  }

  get dur(): number {
    return this.dur_;
  }

  get from(): number {
    return this.from_;
  }

  get to(): number {
    return this.to_;
  }

  set(v: number): void {
    this.from_ = f(v);
    this.to_ = f(v);
    this.dur_ = 0.0;
  }

  run(now: number, from: number, to: number, ms: number, c: Curve): void {
    // `now` stays a double: the port's clock is `Date.now()` (epoch ms), and
    // rounding that to float32 leaves a 131 s step, which would freeze every
    // tween. The original's clock is uptime ms, where `toFloat()` is harmless.
    this.start_ = now;
    this.dur_ = f(ms);
    this.from_ = f(from);
    this.to_ = f(to);
    this.curve = c;
  }

  at(now: number): number {
    const e = now - this.start_;
    if (this.dur_ <= 0 || e >= this.dur_) {
      return this.to_;
    }
    if (e <= 0) {
      return this.from_;
    }
    return lerp(this.from_, this.to_, this.curve.at(f(e / this.dur_)));
  }

  end(): number {
    return this.dur_ <= 0 ? 0.0 : this.start_ + this.dur_;
  }

  done(now: number): boolean {
    return this.dur_ <= 0 || now - this.start_ >= this.dur_;
  }
}

export class PressLook {
  readonly factor: number;
  readonly lit: number;
  readonly ring: number;
  readonly framed: boolean;

  constructor(factor: number, lit: number, ring: number, framed: boolean) {
    this.factor = f(factor);
    this.lit = f(lit);
    this.ring = f(ring);
    this.framed = framed;
  }
}

export class Press {
  private revision_: number = 0;
  private readonly t: Tw = new Tw();
  private readonly g: Tw = new Tw();
  private releaseAt: number | null = null;
  private cutAt: number | null = null;
  private shown: number = 0;
  private litShown: number = 0.0;
  private ringShown: number = 0.0;
  private framedShown: boolean = false;
  private ringCut: boolean = false;
  scaled: boolean = false;

  constructor() {
    this.t.set(1.0);
    this.g.set(0.0);
  }

  get revision(): number {
    return this.revision_;
  }

  get held(): boolean {
    return this.t.to !== 1.0 && this.releaseAt === null;
  }

  framed(now: number): boolean {
    const r = this.releaseAt;
    return this.t.to !== 1.0 && (r === null || now < r);
  }

  scale(now: number): number {
    const r = this.releaseAt;
    if (r === null || now < r) {
      return this.t.at(now);
    }
    const e = now - r;
    if (e >= Tok.motion_press) {
      return 1.0;
    }
    return lerp(this.t.at(r), 1.0, f(e / Tok.motion_press));
  }

  lit(now: number): number {
    const c = this.cutAt;
    if (c !== null && now >= c) {
      return 0.0;
    }
    return this.g.at(now);
  }

  ring(now: number): number {
    const c = this.cutAt;
    if (this.framed(now)) {
      return (c !== null && now >= c) ? 0.0 : 1.0;
    }
    if (this.t.to !== 1.0 || c !== null || this.ringCut || this.g.to !== 0.0 || this.g.from <= 0) {
      return 0.0;
    }
    return f(this.g.at(now) / this.g.from);
  }

  down(now: number): void {
    this.revision_++;
    const v = this.scale(now);
    const l = this.lit(now);
    this.releaseAt = null;
    this.cutAt = null;
    this.ringCut = false;
    this.t.run(now, v, Tok.motion_pressScale, Tok.motion_press, Curves.linear);
    this.g.run(now, l, 1.0, Tok.motion_pressGlow, Curves.cubicOut);
  }

  tap(now: number, acts: boolean = true): void {
    this.revision_++;
    if (this.t.to !== 1.0 && this.releaseAt === null) {
      const r = now + Tok.motion_touchReturnDelay;
      this.releaseAt = r;
      this.cutAt = acts ? now : r;
    }
  }

  keyUp(now: number): void {
    this.revision_++;
    if (!this.held) {
      return;
    }
    const v = this.scale(now);
    this.releaseAt = null;
    this.cutAt = now;
    if (v === 1.0) {
      this.t.set(1.0);
    } else {
      this.t.run(now, v, 1.0, Tok.motion_press, Curves.linear);
    }
  }

  cancel(now: number): void {
    this.revision_++;
    if (!this.held) {
      return;
    }
    const v = this.scale(now);
    const l = this.lit(now);
    this.releaseAt = null;
    this.cutAt = null;
    if (v === 1.0) {
      this.t.set(1.0);
    } else {
      this.t.run(now, v, 1.0, Tok.motion_press, Curves.linear);
    }
    if (l === 0.0) {
      this.g.set(0.0);
    } else {
      this.g.run(now, l, 0.0, Tok.motion_press, Curves.linear);
    }
  }

  untap(now: number): void {
    this.revision_++;
    if (this.releaseAt === null) {
      return;
    }
    this.releaseAt = null;
    this.cutAt = null;
    this.cancel(now);
  }

  reset(): void {
    this.revision_++;
    this.t.set(1.0);
    this.g.set(0.0);
    this.releaseAt = null;
    this.cutAt = null;
  }

  drop(): void {
    this.revision_++;
    if (this.held) {
      this.reset();
    }
  }

  hold(now: number): void {
    this.revision_++;
    const r = this.releaseAt;
    if (this.t.to !== 1.0 && (r === null || now < r)) {
      this.t.set(Tok.motion_pressScale);
      this.g.set(1.0);
    }
  }

  cutRing(now: number): void {
    this.revision_++;
    if (!this.framed(now)) {
      this.ringCut = true;
    }
  }

  private step(now: number): number {
    const span = f(1.0 - f(Tok.motion_pressScale));
    return coerceIn(roundToInt(f(f(f(1.0 - this.scale(now)) * PRESS_STEPS) / span)), 0, toInt(PRESS_STEPS));
  }

  private factorOf(step: number): number {
    return f(1.0 - f(f(f(1.0 - f(Tok.motion_pressScale)) * f(step)) / PRESS_STEPS));
  }

  draw(now: number): number {
    this.framedShown = this.framed(now);
    this.litShown = this.lit(now);
    this.ringShown = this.ring(now);
    this.shown = this.step(now);
    return this.factorOf(this.shown);
  }

  look(now: number): number {
    this.draw(now);
    return this.litShown;
  }

  at(now: number): PressLook {
    return new PressLook(this.factorOf(this.step(now)), this.lit(now), this.ring(now), this.framed(now));
  }

  rest(now: number): boolean {
    return !this.moving(now) && this.scale(now) === 1.0;
  }

  moving(now: number): boolean {
    if (!this.scaled) {
      return !this.g.done(now);
    }
    const r = this.releaseAt;
    return !this.t.done(now) || !this.g.done(now) ||
      (r !== null && now >= r && now < r + Tok.motion_press);
  }

  stale(now: number): boolean {
    return this.moving(now) || (this.scaled && this.step(now) !== this.shown) ||
      this.lit(now) !== this.litShown || this.framed(now) !== this.framedShown ||
      this.ring(now) !== this.ringShown;
  }

  end(): number {
    const r = this.releaseAt;
    return r !== null ? f(f(r) + f(Tok.motion_press)) : Math.max(this.t.end(), this.g.end());
  }

  due(now: number): number | null {
    const r = this.releaseAt;
    return (r !== null && r > now) ? r : null;
  }
}

export class OverlayGate {
  private at: number = -1;
  private shut: boolean = false;
  private seq: number = 0;

  down(o: Overlay, now: number, at: number = now): boolean {
    this.at = at;
    this.seq = Seq.value;
    this.shut = o.closing || o.moving(now);
    return !this.shut;
  }

  passes(o: Overlay, confirm: boolean): boolean {
    return !this.shut && this.live(o) && !(confirm && (o.risen < 0 || this.at <= o.risen || this.at <= o.riseEnd));
  }

  live(o: Overlay): boolean {
    return o.movedSeq <= this.seq;
  }
}
