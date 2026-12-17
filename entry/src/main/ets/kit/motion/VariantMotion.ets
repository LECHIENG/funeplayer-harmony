// Ported 1:1 from kit/kit/.../kit/motion/VariantMotion.kt (GPL-3.0-or-later).
//
// The now-playing page's two-step entrance and its reverse. Float boundaries
// are reproduced with Math.fround, as in Curves.ets and Motion.ets.

import { Tok } from '../../gen/Tok';
import { Curves } from './Curves';
import { lerp } from './Motion';

const LEGS = 2.0;

function f(v: number): number {
  return Math.fround(v);
}

/** Kotlin's `Float.toLong()`: truncation toward zero. */
function toLong(v: number): number {
  return v < 0 ? Math.ceil(v) : Math.floor(v);
}

export enum Dir { In, Out }

export class Frame {
  readonly from: boolean;
  readonly alpha: number;
  readonly scale: number;
  readonly ox: number;
  readonly oy: number;

  constructor(from: boolean, alpha: number, scale: number,
    ox: number = Tok.motion_nowPlayingOriginX, oy: number = Tok.motion_nowPlayingOriginY) {
    this.from = from;
    this.alpha = f(alpha);
    this.scale = f(scale);
    this.ox = f(ox);
    this.oy = f(oy);
  }
}

export class VariantMotion {
  static total(dir: Dir): number {
    const v = dir === Dir.In
      ? f(Tok.motion_nowPlayingFade + Tok.motion_nowPlayingIn)
      : f(LEGS * Tok.motion_variantFade);
    return toLong(v);
  }

  static frame(dir: Dir, e: number): Frame {
    const at = f(e < 0 ? 0 : (e > VariantMotion.total(dir) ? VariantMotion.total(dir) : e));
    if (dir === Dir.Out) {
      const d = f(Tok.motion_variantFade);
      if (at < d) {
        return new Frame(true, f(1.0 - Curves.decel.at(f(at / d))), 1.0);
      }
      return new Frame(false, Curves.decel.at(f(f(at - d) / d)), 1.0);
    }
    const out = f(Tok.motion_nowPlayingFade);
    if (at < out) {
      return new Frame(true, f(1.0 - Curves.pop.at(f(at / out))), 1.0);
    }
    const t = Curves.easeIn.at(f(f(at - out) / f(Tok.motion_nowPlayingIn)));
    return new Frame(false, t, lerp(Tok.motion_nowPlayingScale, 1.0, t));
  }
}
