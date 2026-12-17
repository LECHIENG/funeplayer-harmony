// Ported 1:1 from kit/kit/.../kit/Glow.kt (GPL-3.0-or-later).
//
// Only the `Glow` state machine is ported: `down` / `clear` / `off` /
// `setLevel` / `fade` / `idleUp` / `follow` / `moving` / `live` / `due` /
// `level`. The raster half (`GlowMath`, `GlowPair`, `mask`, `prepare`, `build`,
// `tune`, `GlowText`, `GlowMask`) needs a Bitmap pipeline and belongs to the
// drawing layer; `sigTexts` / `sigClip` / `sigPpu` / `mask` / `builds` are kept
// as inert fields so `clear()`'s reset of them is preserved.
//
// Float boundaries are reproduced with Math.fround: `rise` divides in Float,
// `level`'s fade lerp is Float, and `Curves.cubicOut.at` already returns a Float.

import { Tok } from '../gen/Tok';
import { Curves } from './motion/Curves';
import { lerp } from './motion/Motion';

const FADE_TAIL = 2;

function f(v: number): number {
  return Math.fround(v);
}

/** Kotlin's `Long` truncation of a Float: toward zero. */
function toLong(v: number): number {
  return v < 0 ? Math.ceil(v) : Math.floor(v);
}

export class Glow {
  dilate: number;
  blur: number;
  alpha: number;
  key: number | null = null;
  at: number = 0;
  private lv: number = -1.0;
  private fadeAt: number = -1;
  private until: number = -1;
  private ended: boolean = false;
  private sigTexts: object | null = null;
  private sigClip: Edges | null = null;
  private sigPpu: number = 0.0;
  private mask: object | null = null;
  builds: number = 0;

  constructor(dilate: number = Tok.pressGlowDilate, blur: number = Tok.pressGlow,
    alpha: number = Tok.pressGlowAlpha) {
    this.dilate = dilate;
    this.blur = blur;
    this.alpha = alpha;
  }

  down(key: number, now: number): void {
    this.clear();
    this.key = key;
    this.at = now;
  }

  clear(): void {
    this.key = null;
    this.sigTexts = null;
    this.mask = null;
    this.lv = -1.0;
    this.fadeAt = -1;
    this.until = -1;
    this.ended = false;
  }

  off(): boolean {
    const was = this.key !== null;
    this.clear();
    return was;
  }

  setLevel(l: number): void {
    this.lv = f(l);
  }

  fade(now: number): void {
    if (this.key !== null && this.fadeAt < 0 && this.until < 0) {
      this.fadeAt = now;
    }
  }

  idleUp(now: number): void {
    if (this.key !== null && this.fadeAt < 0 && this.until < 0) {
      this.until = now + toLong(Tok.motion_touchReturnDelay);
    }
  }

  get fading(): boolean {
    return this.fadeAt >= 0;
  }

  follow(key: number, lit: number, held: boolean): Glow | null {
    if (!held && f(lit) === 0) {
      if (this.key === key) {
        this.clear();
      }
      return null;
    }
    if (this.key !== key) {
      this.down(key, 0);
    }
    this.lv = f(lit);
    return this;
  }

  private back(): number {
    return toLong(Tok.motion_press);
  }

  private endedAt(now: number): boolean {
    return (this.fadeAt >= 0 && now >= this.fadeAt + this.back())
      || (this.until >= 0 && now >= this.until);
  }

  moving(now: number): boolean {
    if (this.key === null) {
      return false;
    }
    const rising = now - this.at < toLong(Tok.motion_pressGlow);
    if (this.fadeAt >= 0) {
      return now < this.fadeAt + this.back()
        || (!this.endedAt(now) && now < this.fadeAt + FADE_TAIL * this.back());
    }
    if (this.until >= 0) {
      return rising || (now >= this.until && !this.endedAt(now) && now < this.until + this.back());
    }
    return rising;
  }

  live(now: number): boolean {
    return this.moving(now) || (this.key !== null && this.until > now);
  }

  due(now: number): number | null {
    if (this.key === null || this.until <= now) {
      return null;
    }
    return this.until;
  }

  private rise(w: number): number {
    const t = f(f(f(w - this.at)) / Math.max(1, Math.trunc(Tok.motion_pressGlow)));
    return Curves.cubicOut.at(Math.min(Math.max(t, 0), 1));
  }

  level(now: number): number {
    this.ended = this.endedAt(now);
    if (this.key === null || this.ended) {
      return 0.0;
    }
    if (this.lv >= 0) {
      return this.lv;
    }
    if (this.fadeAt >= 0) {
      const t = f(f(f(now - this.fadeAt)) / this.back());
      return lerp(this.rise(this.fadeAt), 0.0, Math.min(Math.max(t, 0), 1));
    }
    return this.rise(now);
  }
}

/**
 * `GlowPair` (Glow.kt:100): the ring on the row being pressed and the ring on the
 * row that was pressed before it.
 *
 * Two slots, not one, because a fast move from row A to row B has to fade A out
 * while B fades in; a single slot would snap. `arm` swaps the slots when the new
 * row differs from the live one, and reuses `back` when it already holds that
 * row, so a press that jitters between two rows cannot lose a ring.
 */
export class GlowPair {
  glow: Glow;
  back: Glow;

  constructor(glow: Glow = new Glow(), back: Glow = new Glow()) {
    this.glow = glow;
    this.back = back;
  }

  /** `arm(row)`: start the ring on `row`, retiring the previous one. */
  arm(row: number, now: number): void {
    if (this.back.key === row) {
      this.back.clear();
    }
    const k = this.glow.key;
    if (k !== null && k !== row) {
      const g = this.glow;
      this.glow = this.back;
      this.back = g;
    }
    this.glow.down(row, now);
  }

  /** `off()`: clear both slots; true if either was lit. */
  off(): boolean {
    const a = this.glow.off();
    const b = this.back.off();
    return a || b;
  }
}
