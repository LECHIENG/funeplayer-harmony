// Ported 1:1 from kit/kit/.../kit/proj/Proj.kt and Tilt.kt (GPL-3.0-or-later).
//
// Fidelity notes.
//   * `M3` is nine Floats in the original and nine doubles here, so every
//     product and every sum is wrapped in `f()` (Math.fround). The matrix
//     product has nine terms per cell; the order of accumulation is the
//     original's, left to right, because float addition is not associative.
//   * `rad(deg)` is `(deg * PI / 180f).toFloat()`: the multiply happens in
//     Double (`PI` is a Double in Kotlin) and only the quotient is narrowed.
//   * `sin`/`cos` on a Float argument return a Float in Kotlin, so the port
//     narrows the double result of `Math.sin` with `f()`. This is the one place
//     where a 1-ulp disagreement with the JVM is possible; the harness measures
//     it and the verifier allows two ulps there, exactly as `busyDotAt` does.
//   * `floor(widthPx * s)` is `kotlin.math.floor(Float): Float`.
//   * `px(Tok.motion_perspective, stdPpu).toFloat()` is Int -> Float, exact.
//   * `Tok` constants are Float in Kotlin and doubles here, so every read is
//     wrapped in `f()`.
//   * `Matrix` and `Modifier.project` are Compose; `compose()` is dropped and
//     `M3.map` stays, because `menuPeek` only needs the mapping.

import { Tok } from '../../gen/Tok';
import { px } from '../Fonts';

function f(v: number): number {
  return Math.fround(v);
}

const HALF_TURN = 180.0;
const EPS = 1e-30;

/** `M3`: the 3x3 projective matrix the original composes for a sheet tilt. */
export class M3 {
  readonly a: number;
  readonly b: number;
  readonly c: number;
  readonly d: number;
  readonly e: number;
  readonly f: number;
  readonly g: number;
  readonly h: number;
  readonly i: number;

  constructor(a: number, b: number, c: number, d: number, e: number, ff: number, g: number,
    h: number, i: number) {
    this.a = f(a);
    this.b = f(b);
    this.c = f(c);
    this.d = f(d);
    this.e = f(e);
    this.f = f(ff);
    this.g = f(g);
    this.h = f(h);
    this.i = f(i);
  }

  /** `times(o)`: row-by-column, accumulating left to right in Float. */
  times(o: M3): M3 {
    return new M3(
      f(f(f(f(this.a * o.a) + f(this.b * o.d)) + f(this.c * o.g))),
      f(f(f(f(this.a * o.b) + f(this.b * o.e)) + f(this.c * o.h))),
      f(f(f(f(this.a * o.c) + f(this.b * o.f)) + f(this.c * o.i))),
      f(f(f(f(this.d * o.a) + f(this.e * o.d)) + f(this.f * o.g))),
      f(f(f(f(this.d * o.b) + f(this.e * o.e)) + f(this.f * o.h))),
      f(f(f(f(this.d * o.c) + f(this.e * o.f)) + f(this.f * o.i))),
      f(f(f(f(this.g * o.a) + f(this.h * o.d)) + f(this.i * o.g))),
      f(f(f(f(this.g * o.b) + f(this.h * o.e)) + f(this.i * o.h))),
      f(f(f(f(this.g * o.c) + f(this.h * o.f)) + f(this.i * o.i))),
    );
  }

  /** `map(x, y)`: the projective image of a point. */
  mapX(x: number, y: number): number {
    const xx = f(x);
    const yy = f(y);
    const w = f(f(f(this.g * xx) + f(this.h * yy)) + this.i);
    return f(f(f(f(this.a * xx) + f(this.b * yy)) + this.c) / w);
  }

  mapY(x: number, y: number): number {
    const xx = f(x);
    const yy = f(y);
    const w = f(f(f(this.g * xx) + f(this.h * yy)) + this.i);
    return f(f(f(f(this.d * xx) + f(this.e * yy)) + this.f) / w);
  }

  static translate(x: number, y: number): M3 {
    return new M3(1.0, 0.0, x, 0.0, 1.0, y, 0.0, 0.0, 1.0);
  }

  static scale(s: number): M3 {
    return new M3(s, 0.0, 0.0, 0.0, s, 0.0, 0.0, 0.0, 1.0);
  }
}

/** `rad(deg)`: degrees to radians, the multiply in Double, the result narrowed. */
export function rad(deg: number): number {
  return f((f(deg) * Math.PI) / HALF_TURN);
}

/** `turn(deg, hinge, eye, d)`: a page turning about `hinge` seen from `eye`. */
export function turn(deg: number, hinge: number, eye: number, d: number): M3 {
  const h = f(hinge);
  const e = f(eye);
  const dd = f(d);
  const sn = f(Math.sin(rad(deg)));
  const cs = f(Math.cos(rad(deg)));
  const s = f(sn / dd);
  const k = f(f(h * s) + cs);
  return new M3(
    k, 0.0, f(h * f(1.0 - k)),
    f(e * s), 1.0, f(f(-e) * f(h * s)),
    s, 0.0, f(1.0 - f(h * s)),
  );
}

/** `M3.inverse()`: the adjugate over the determinant, or the zero matrix. */
export function inverse(m: M3): M3 {
  const ca = f(f(m.e * m.i) - f(m.f * m.h));
  const cb = f(f(m.c * m.h) - f(m.b * m.i));
  const cc = f(f(m.b * m.f) - f(m.c * m.e));
  const cd = f(f(m.f * m.g) - f(m.d * m.i));
  const ce = f(f(m.a * m.i) - f(m.c * m.g));
  const cf = f(f(m.c * m.d) - f(m.a * m.f));
  const cg = f(f(m.d * m.h) - f(m.e * m.g));
  const ch = f(f(m.b * m.g) - f(m.a * m.h));
  const ci = f(f(m.a * m.e) - f(m.b * m.d));
  const det = f(f(f(m.a * ca) + f(m.b * cd)) + f(m.c * cg));
  if (Math.abs(det) < EPS) {
    return new M3(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0);
  }
  return new M3(f(ca / det), f(cb / det), f(cc / det), f(cd / det), f(ce / det), f(cf / det),
    f(cg / det), f(ch / det), f(ci / det));
}

/** `camTurn(deg, hinge, eye, d, cx)`: the camera's turn, inverted. */
export function camTurn(deg: number, hinge: number, eye: number, d: number, cx: number): M3 {
  const h = f(hinge);
  const e = f(eye);
  const dd = f(d);
  const x = f(cx);
  const c = f(Math.cos(rad(deg)));
  const s = f(Math.sin(rad(deg)));
  const es = f(f(e * s) / dd);
  const sd = f(s / dd);
  return inverse(new M3(
    f(1.0 - f(f(h * s) / dd)), 0.0, f(f(f(h * c) - h) + f(f(h * x) * sd)),
    -es, f(c + f(f(x - h) * sd)), f(es * h),
    f(f(-s) / dd), 0.0, f(c + f(f(x * s) / dd)),
  ));
}

/** `facing(deg, hinge, d, cx)`: is the turned page still facing the eye? */
export function facing(deg: number, hinge: number, d: number, cx: number): boolean {
  const h = f(hinge);
  const dd = f(d);
  const x = f(cx);
  return f(f(Math.cos(rad(deg))) + f(f(f(x - h) * f(Math.sin(rad(deg)))) / dd)) > 0.0;
}

/**
 * `t6(p, stdPpu, widthPx)`: the menu's transform at quickplay progress `p`.
 *
 * `translate(x, y) * scale(s) * turn(angle, hinge, 0, d)`, multiplied in that
 * order, which is what the original's operator chaining does.
 */
export function t6(p: number, stdPpu: number, widthPx: number): M3 {
  const pp = f(p);
  const sp = f(stdPpu);
  const s = f(1.0 + f(pp * f(f(Tok.motion_quickplayScale) - 1.0)));
  const hinge = f(Math.floor(f(f(widthPx) * s)));
  const d = f(px(f(Tok.motion_perspective), sp));
  const x = f(f(pp * f(Tok.motion_quickplayMenuX)) * sp);
  const y = f(f(pp * f(Tok.motion_quickplayMenuY)) * sp);
  return M3.translate(x, y)
    .times(M3.scale(s))
    .times(turn(f(pp * f(Tok.motion_quickplayAngle)), hinge, 0.0, d));
}

/** `qpProjection(p, stdPpu)`: the quickplay panel's peek transform. */
export function qpProjection(p: number, stdPpu: number): M3 {
  const pp = f(p);
  const sp = f(stdPpu);
  const k = f(Tok.qpPeekScale);
  const s = f(k + f(f(1.0 - k) * pp));
  return M3.translate(f(f(f(1.0 - pp) * f(Tok.qpPeekX)) * sp),
    f(f(f(1.0 - pp) * f(Tok.qpPeekY)) * sp)).times(M3.scale(s));
}

// ------------------------------------------------------------------- Tilt.kt

/** `TiltPose`: two angles and a depth, in radians and unitless. */
export class TiltPose {
  readonly rx: number;
  readonly ry: number;
  readonly depth: number;

  constructor(rx: number, ry: number, depth: number = 0.0) {
    this.rx = rx;
    this.ry = ry;
    this.depth = depth;
  }
}

/** `platePose(dx, dy, reach, maxDeg)`: the tilt for a pointer offset. */
export function platePose(dx: number, dy: number, reach: number, maxDeg: number): TiltPose {
  const r = (maxDeg * Math.PI) / HALF_TURN;
  const a = dy / reach;
  const b = dx / reach;
  return new TiltPose(r * (a < -1.0 ? -1.0 : (a > 1.0 ? 1.0 : a)),
    -r * (b < -1.0 ? -1.0 : (b > 1.0 ? 1.0 : b)));
}

const N = 3;

/** `mul(a, b)`: 3x3 row-major product in Double. */
function mul(a: number[], b: number[]): number[] {
  const out: number[] = [];
  for (let k = 0; k < N * N; k++) {
    let sum = 0.0;
    for (let j = 0; j < N; j++) {
      sum += a[Math.floor(k / N) * N + j] * b[j * N + (k % N)];
    }
    out.push(sum);
  }
  return out;
}

/** `tiltMatrix(pose, q, cx, cy, d)`. */
export function tiltMatrix(p: TiltPose, q: number, cx: number, cy: number, d: number): number[] {
  const ax = p.rx * q;
  const ay = p.ry * q;
  const dz = p.depth * q;
  const ca = Math.cos(ax);
  const sa = Math.sin(ax);
  const cb = Math.cos(ay);
  const sb = Math.sin(ay);
  const to = [1.0, 0.0, -cx, 0.0, 1.0, -cy, 0.0, 0.0, 1.0];
  const back = [1.0, 0.0, cx, 0.0, 1.0, cy, 0.0, 0.0, 1.0];
  const t = [d * cb, d * sa * sb, 0.0, 0.0, d * ca, 0.0, -sb, sa * cb, d + dz];
  return mul(back, mul(t, to));
}

/** `tiltPoint(m, x, y)`: the projected point, as `[x, y]`. */
export function tiltPoint(m: number[], x: number, y: number): number[] {
  const v: number[] = [];
  for (let i = 0; i < N; i++) {
    v.push(m[i * N] * x + m[i * N + 1] * y + m[i * N + N - 1]);
  }
  return [v[0] / v[N - 1], v[1] / v[N - 1]];
}
