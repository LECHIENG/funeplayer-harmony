// Ported 1:1 from kit/kit/.../kit/Thumb.kt (ThumbFade) and
// kit/kit/.../kit/touch/RowTrack.kt (RowSpec, RowTrack) (GPL-3.0-or-later).
//
// Fidelity notes. ThumbFade's `shown` lerps in Float, so both operands and the
// product are frounded; `Curves.pop.at` already returns a Float. RowTrack's
// `by()` accumulates a Float `pending` and rounds it with `Math.round` (ties
// toward +Inf), so the port frounds the same way.

import { px } from '../Fonts';
import { Tok } from '../../gen/Tok';
import { Curves } from '../motion/Curves';

const FX_BITS = 16;
const HALF_PX = 0.5;

function f(v: number): number {
  return Math.fround(v);
}

function lerp(a: number, b: number, t: number): number {
  return f(f(a) + f(f(f(b) - f(a)) * f(t)));
}

/** `ThumbFade`: the scrollbar's hold-then-fade alpha. */
export class ThumbFade {
  private hold: number = Math.trunc(Tok.scrollbar_hold);
  private fade: number = Math.trunc(Tok.scrollbar_fade);
  private from: number = 1;
  private t0: number = 0;
  private running: boolean = false;
  private seen: number = 0;
  private drawn: number = 0;
  private on: boolean = false;
  private held: boolean = false;

  private shown(now: number): number {
    if (!this.running) {
      return 1;
    }
    const e = now - this.t0;
    if (e >= this.fade) {
      return 1;
    }
    return lerp(this.from, 1, Curves.pop.at(f(e / this.fade)));
  }

  private get holdEnd(): number {
    return this.seen + this.hold;
  }

  reset(): void {
    this.from = 1;
    this.t0 = 0;
    this.running = false;
    this.seen = 0;
    this.drawn = 0;
    this.on = false;
    this.held = false;
  }

  show(now: number): void {
    this.running = false;
    this.seen = now;
    this.held = false;
  }

  track(on: boolean, moving: boolean, now: number): void {
    if (on && !this.on) {
      this.show(now);
    } else if (moving) {
      if (now >= this.holdEnd) {
        this.from = this.at(now);
        this.t0 = now;
        this.running = true;
      }
      this.seen = now;
    }
    this.on = on;
    this.held = on && moving;
    this.drawn = now;
  }

  release(now: number): boolean {
    if (!this.held) {
      return false;
    }
    this.held = false;
    this.seen = now;
    return true;
  }

  at(now: number): number {
    const end = this.holdEnd;
    if (this.held || now < end) {
      return this.shown(now);
    }
    const e = now - end;
    if (e >= this.fade) {
      return 0;
    }
    return lerp(this.shown(end), 0, Curves.pop.at(f(e / this.fade)));
  }

  fading(now: number): boolean {
    if (!this.on) {
      return false;
    }
    const end = this.holdEnd;
    return (this.held || now < end) ? (this.running && this.drawn < this.t0 + this.fade)
      : this.drawn < end + this.fade;
  }

  wakeAt(now: number): number {
    return (this.on && !this.held && now < this.holdEnd) ? this.holdEnd : -1;
  }
}

/** `px64` from Scale.kt, on the fixed-point values RowTrack keeps. */
export function px64(u: number, ppu: number): number {
  return Math.trunc((Math.trunc((u * ppu) / 65536) + 32768) / 65536);
}

/** `fxOfPx` from Scale.kt. */
export function fxOfPx(px: number, ppu: number): number {
  const scaled = Math.round(f(px) * 65536);
  return Math.trunc((scaled * 65536) / ppu);
}

export function fxInt(v: number): number {
  return v * 65536;
}

function rowTop(r: number, pitch64: number, ppu64: number, top64: number): number {
  return top64 === 0 ? px64(r * pitch64, ppu64) : px64(top64 + r * pitch64, ppu64) - px64(top64, ppu64);
}

/** `RowSpec` from RowTrack.kt. */
export class RowSpec {
  readonly pitch: number;
  readonly view: number;
  readonly above: number;
  readonly pitch64: number;
  readonly ppu64: number;
  readonly collapse: boolean;
  readonly top64: number;

  constructor(pitch: number, view: number, above: number = 0, pitch64: number = fxInt(pitch),
    ppu64: number = fxInt(1), collapse: boolean = false, top64: number = 0) {
    this.pitch = pitch;
    this.view = view;
    this.above = above;
    this.pitch64 = pitch64;
    this.ppu64 = ppu64;
    this.collapse = collapse;
    this.top64 = top64;
  }

  get whole(): boolean {
    return this.ppu64 === fxInt(1) && this.pitch64 === fxInt(this.pitch) && this.top64 === 0;
  }

  topOf(r: number): number {
    return rowTop(r, this.pitch64, this.ppu64, this.top64);
  }
}

/** `RowTrack` from RowTrack.kt, narrowed to what LyricsModel drives. */
export class RowTrack {
  pitch: number;
  view: number;
  above: number;
  pitch64: number;
  ppu64: number;
  whole: boolean;
  collapse: boolean;
  top64: number;
  count: number = 0;
  q: number;
  private pending: number = 0;
  private counted: boolean = false;

  constructor(pitch: number, view: number, q: number = 0, above: number = 0,
    pitch64: number = fxInt(pitch), ppu64: number = fxInt(1), whole: boolean = false,
    collapse: boolean = false, top64: number = 0) {
    this.pitch = pitch;
    this.view = view;
    this.q = q;
    this.above = above;
    this.pitch64 = pitch64;
    this.ppu64 = ppu64;
    this.whole = whole && top64 === 0;
    this.collapse = collapse;
    this.top64 = top64;
  }

  topOf(r: number): number {
    return rowTop(r, this.pitch64, this.ppu64, this.top64);
  }

  rowAt(px: number): number {
    let r = Math.trunc(fxOfPx(f(px), this.ppu64) / this.pitch64);
    while (r > 0 && this.topOf(r) > px) {
      r--;
    }
    while (this.topOf(r + 1) <= px) {
      r++;
    }
    return r;
  }

  get max(): number {
    return Math.max(0, this.topOf(this.count) - this.view);
  }

  get first(): number {
    return this.rowAt(this.q);
  }

  get sub(): number {
    return this.q - this.topOf(this.first);
  }

  /** `boxTop`: the top of the box in px, from the fixed-point origin. */
  get boxTop(): number {
    return px64(this.top64, this.ppu64);
  }

  /** `drawFirst`: the first row whose band is drawn (above rows may overhang). */
  get drawFirst(): number {
    return this.rowAt(Math.max(0, this.q - this.above));
  }

  /** `drawSub`: how far the first drawn row is above `q`, in px. */
  get drawSub(): number {
    return this.q - this.above - this.topOf(this.drawFirst);
  }

  /** `lift`: how much the list collapses at the top, in px. */
  get lift(): number {
    return this.collapse ? Math.min(this.q, this.above) : 0;
  }

  /** `tapRow(y)`: the row a press at canvas `y` landed on. */
  tapRow(y: number): number {
    return this.rowAt(Math.floor(y) + this.q);
  }

  /** `toRow(i)`: scroll so row `i` is at the top. */
  toRow(i: number): void {
    this.q = Math.min(Math.max(this.topOf(i), 0), this.max);
  }

  /** `at(px)`: scroll to an offset. */
  at(pxOff: number): void {
    this.q = Math.min(Math.max(pxOff, 0), this.max);
  }

  by(delta: number): number {
    if ((delta > 0 && this.q >= this.max) || (delta < 0 && this.q <= 0)) {
      return 0;
    }
    this.pending = f(this.pending - f(delta));
    if (Math.abs(this.pending) > HALF_PX) {
      const to = Math.min(Math.max(this.q - Math.round(this.pending), 0), this.max);
      this.pending = f(this.pending - f(this.q - to));
      this.q = to;
    }
    if (Math.abs(this.pending) <= HALF_PX) {
      return delta;
    }
    const used = f(f(delta) + this.pending);
    this.pending = 0;
    return used;
  }

  countTo(n: number, anchor: number): void {
    const s = this.sub;
    this.count = n;
    if (!this.counted && n === 0) {
      return;
    }
    this.counted = true;
    this.q = Math.min(Math.max(this.topOf(anchor) + s, 0), this.max);
  }

  resizeSpec(spec: RowSpec): void {
    this.pitch = spec.pitch;
    this.view = spec.view;
    this.above = spec.above;
    this.pitch64 = spec.pitch64;
    this.ppu64 = spec.ppu64;
    this.whole = spec.whole;
    this.collapse = spec.collapse;
    this.top64 = spec.top64;
    if (this.counted) {
      this.q = Math.min(Math.max(this.q, 0), this.max);
    }
  }

  /**
   * `rescale(lastPpu, ppu, spec)`: keep the first row and its sub-offset while
   * the scale changes, so a window resize does not jump the list.
   */
  rescaleSpec(lastPpu: number, ppu: number, spec: RowSpec): void {
    const f = this.first;
    const s = this.sub;
    this.pitch = spec.pitch;
    this.above = spec.above;
    this.pitch64 = spec.pitch64;
    this.ppu64 = spec.ppu64;
    this.whole = spec.whole;
    this.collapse = spec.collapse;
    this.top64 = spec.top64;
    this.q = this.topOf(f) + px(s / lastPpu, ppu);
  }
}
