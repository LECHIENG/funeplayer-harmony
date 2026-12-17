// Ported 1:1 from kit/kit/.../kit/motion/Curves.kt (GPL-3.0-or-later).
//
// Fidelity notes. ArkTS numbers are doubles, Kotlin's are Float here, so every
// Float boundary is reproduced with Math.fround:
//   * the Kotlin Curve takes a Float t and returns a Float  -> fround in and out
//   * Tok.motion_*_x1/y1/x2/y2 are Float, and Kotlin calls .toDouble() on them
//     (0.1f.toDouble() is 0.10000000149011612, not 0.1)      -> fround before use
// The table itself is built in double and quantised with an exact round-half-up,
// matching Kotlin's Double.roundToLong() == java.lang.Math.round.

import { Tok } from '../../gen/Tok';

const SEG = 512;
const FX = 65536;
const HALF = 2.0;
const THREE = 3.0;
const BISECT = 48;
const EXP6 = 6.0;
const EXP15 = 15.0;
const POP = 10.0;
const POW17 = 1.7;
const POW15 = 1.5;
const BACK = 111515.0;
const ONE = 65536;

/**
 * Exact round-half-up (toward +Infinity), matching java.lang.Math.round(double).
 * Math.floor(v + 0.5) is NOT equivalent: for v = 0.49999999999999994 it returns 1.
 */
function roundToLong(v: number): number {
  const f = Math.floor(v);
  return (v - f) >= 0.5 ? f + 1 : f;
}

/** Kotlin's (a * b) shr 16 on Longs; operands stay below 2^32 so double is exact. */
function fxMul(a: number, b: number): number {
  return Math.floor((a * b) / 65536);
}

/** The Float boundary of Curve.at(t: Float): Float. */
function fround(t: number): number {
  return Math.fround(t);
}

function clamp01(t: number): number {
  return t < 0 ? 0 : (t > 1 ? 1 : t);
}

function bez(a: number, b: number, s: number): number {
  const m = 1 - s;
  return THREE * m * m * s * a + THREE * m * s * s * b + s * s * s;
}

function bezier(x1: number, y1: number, x2: number, y2: number, t: number): number {
  let lo = 0.0;
  let hi = 1.0;
  for (let k = 0; k < BISECT; k++) {
    const mid = (lo + hi) / HALF;
    if (bez(x1, x2, mid) < t) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return bez(y1, y2, (lo + hi) / HALF);
}

export interface Curve {
  at(t: number): number;
}

export class TableCurve implements Curve {
  private readonly v: number[];

  constructor(ends: boolean, pop: boolean, f: (t: number) => number) {
    const v: number[] = new Array<number>(SEG + 1);
    for (let i = 0; i <= SEG; i++) {
      const t = i / SEG;
      const y = (ends && (i === 0 || i === SEG)) ? t : f(t);
      v[i] = roundToLong(y * FX);
    }
    if (pop) {
      v[SEG] = FX;
    }
    this.v = v;
  }

  at(t: number): number {
    const p = clamp01(fround(t)) * SEG;
    const i = Math.floor(p);
    if (i >= SEG) {
      return fround(this.v[SEG] / FX);
    }
    const f = p - i;
    return fround((this.v[i] + (this.v[i + 1] - this.v[i]) * f) / FX);
  }

  fx(t: number): number {
    const p = (t < 0 ? 0 : (t > ONE ? ONE : t)) * SEG;
    const i = Math.floor(p / ONE);
    if (i >= SEG) {
      return this.v[SEG];
    }
    return this.v[i] + fxMul(this.v[i + 1] - this.v[i], Math.floor(p) % ONE);
  }

  /** The raw table, for the differential test. */
  raw(): number[] {
    return this.v;
  }
}

class Closed implements Curve {
  private readonly f: (t: number) => number;

  constructor(f: (t: number) => number) {
    this.f = f;
  }

  at(t: number): number {
    return fround(this.f(clamp01(fround(t))));
  }
}

function table(f: (t: number) => number): TableCurve {
  return new TableCurve(false, false, f);
}

export class Curves {
  private static readonly back: number = BACK / FX;
  private static readonly e1: number = Math.exp(1.0) - 1;

  static readonly linear: Curve = new Closed((t: number): number => t);

  static readonly expOut6: TableCurve = table((t: number): number =>
    1 - (Math.exp(EXP6 * (1 - t)) - 1) / (Math.exp(EXP6) - 1));

  static readonly expIn6: Curve = table((t: number): number =>
    (Math.exp(EXP6 * t) - 1) / (Math.exp(EXP6) - 1));

  static readonly expIn1: Curve = table((t: number): number =>
    (Math.exp(t) - 1) / Curves.e1);

  static readonly expOut1: Curve = table((t: number): number =>
    1 - (Math.exp(1 - t) - 1) / Curves.e1);

  static readonly expIn15: Curve = table((t: number): number =>
    (Math.exp(EXP15 * t) - 1) / (Math.exp(EXP15) - 1));

  static readonly decel: TableCurve = new TableCurve(true, false, (t: number): number =>
    bezier(fround(Tok.motion_decel_x1), fround(Tok.motion_decel_y1),
      fround(Tok.motion_decel_x2), fround(Tok.motion_decel_y2), t));

  static readonly strip: Curve = new TableCurve(true, false, (t: number): number =>
    bezier(fround(Tok.motion_strip_x1), fround(Tok.motion_strip_y1),
      fround(Tok.motion_strip_x2), fround(Tok.motion_strip_y2), t));

  static readonly sine: TableCurve = table((t: number): number =>
    Math.sin(t * Math.PI / HALF));

  static readonly pop: Curve = new TableCurve(false, true, (t: number): number =>
    1 - Math.exp(-POP * t * Math.log(HALF)));

  static readonly bezierPop: Curve = new Closed((t: number): number => {
    const m = t - 1;
    return m * m * ((Curves.back + 1) * m + Curves.back) + 1;
  });

  static readonly easeIn: Curve = new Closed((t: number): number => t * t);

  static readonly easeOut: Curve = new Closed((t: number): number => t * (HALF - t));

  static readonly powOut17: TableCurve = table((t: number): number =>
    t >= 1 ? 1.0 : 1 - Math.exp(POW17 * Math.log(1 - t)));

  static readonly cubicOut: Curve = new Closed((t: number): number => {
    const m = 1 - t;
    return 1 - m * m * m;
  });

  static readonly smoothStep: Curve = new Closed((t: number): number => t * t * (THREE - HALF * t));

  static readonly powOut15: Curve = table((t: number): number =>
    t >= 1 ? 1.0 : 1 - Math.exp(POW15 * Math.log(1 - t)));

  static readonly quartOut: Curve = new Closed((t: number): number => {
    const m = 1 - t;
    return 1 - m * m * m * m;
  });

  static readonly powIn15: Curve = new Closed((t: number): number => t * Math.sqrt(t));
}

