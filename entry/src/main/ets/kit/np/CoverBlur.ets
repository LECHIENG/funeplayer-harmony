// Ported 1:1 from kit/screens/.../nowplaying/CoverBlur.kt (GPL-3.0-or-later).
//
// The cover blur behind Now Playing. Every step is integer arithmetic over an
// ARGB field, so the port is exact by construction as long as each operation
// keeps Kotlin's semantics:
//
//   * Kotlin's `/` on Int truncates toward zero. JavaScript's `/` does not, so
//     every division here goes through `Math.trunc`. Where the dividend cannot
//     be negative the port says so in a comment and still truncates, because the
//     reference is the ground truth rather than the algebra.
//   * `shl`/`shr`/`ushr` are 32-bit, so they map to `<<`/`>>`/`>>>` directly.
//   * `Long` products such as `h.toLong() * bw / bh` are computed in double
//     precision here, which is exact for the pixel sizes involved (a 100-megapixel
//     image's products stay far below 2^53).
//
// The one place Kotlin's `Long` matters is `axis`'s fixed-point position, which
// is already written as a `coerceIn` to a Long range; the port keeps the same
// bounds.

import { Tok } from '../../gen/Tok';
import { Scale } from '../Fonts';

const RED = 16;
const GREEN = 8;
const BYTE = 0xFF;
const RGB = 3;
const W256 = 256;
const W_HALF = 128;
const W_MASK = 255;
const ROUND = 32768;
const MIX = 16;
const PASSES = 3;
const SIGMAS = 4;
const TWO = 2;
const ALPHA = 24;
const HALF_BYTE = 127;
const ONE = 65536;

/** A blurred cover: its size and its packed ARGB pixels. */
export class Grid {
  readonly w: number;
  readonly h: number;
  readonly px: Int32Array;

  constructor(w: number, h: number, px: Int32Array) {
    this.w = w;
    this.h = h;
    this.px = px;
  }
}

export class CoverBlur {
  private constructor() {}

  /** The Gaussian sigma the cover is blurred at, in grid pixels. */
  static sigma(s: Scale): number {
    return Tok.backdrop_coverSigma * s.stdPpu * Tok.backdrop_coverGrid;
  }

  /**
   * The odd width closest to `q`, as `width`.
   *
   * `floor` truncates toward zero, and `(q - 1) / TWO` is non-negative because
   * `q` is a sigma in grid pixels and callers only pass values above 1.
   */
  static width(q: number): number {
    const lo = Math.max(1, Math.trunc(Math.floor((q - 1) / TWO)) * TWO + 1);
    const hi = lo + TWO;
    return q - lo <= hi - q ? lo : hi;
  }

  /** The box-blur radius that approximates a Gaussian of sigma `s`. */
  static radius(s: number): number {
    return Math.trunc(CoverBlur.width(Math.sqrt(SIGMAS * s * s + 1)) / TWO);
  }

  /** The centre crop of `w` x `h` that has `bw` x `bh`'s aspect ratio. */
  static crop(w: number, h: number, bw: number, bh: number): number[] {
    if (w * bh >= h * bw) {
      return [Math.trunc(h * bw / bh), h];
    }
    return [w, Math.trunc(w * bh / bw)];
  }

  /** Whether the crop is at least as large as the grid, so box averaging applies. */
  static fits(w: number, h: number, gw: number, gh: number): boolean {
    const c = CoverBlur.crop(w, h, gw, gh);
    return c[0] >= gw && c[1] >= gh;
  }

  /** The grid size a `bw` x `bh` backdrop samples the cover into. */
  static grid(bw: number, bh: number): number[] {
    const g = Math.trunc(Tok.backdrop_coverGrid * ONE);
    return [Math.trunc(bw * g / ONE), Math.trunc(bh * g / ONE)];
  }

  private static pack(r: number, g: number, b: number): number {
    return (r << RED) | (g << GREEN) | b;
  }

  /**
   * Box-averages the centre crop of `src` into an `ow` x `oh` grid.
   *
   * The x mapping `(x * ow / cw)` can repeat when the crop is wider than the
   * grid, so `cx` counts how many source columns land in each destination
   * column, and each output cell is the mean of the columns and rows it covers.
   * `k = cx[x] * n` is the sample count, which is why the running sums are
   * reset per destination row rather than per source row.
   */
  static area(src: Int32Array, w: number, h: number, ow: number, oh: number): Int32Array {
    const c = CoverBlur.crop(w, h, ow, oh);
    const cw = c[0];
    const ch = c[1];
    const x0 = Math.trunc((w - cw) / TWO);
    const y0 = Math.trunc((h - ch) / TWO);
    const cx = new Int32Array(ow);
    for (let x = 0; x < cw; x++) {
      cx[Math.trunc(x * ow / cw)]++;
    }
    const out = new Int32Array(ow * oh);
    const sum = new Int32Array(ow * RGB);
    let cur = -1;
    let n = 0;
    const flush = (): void => {
      for (let x = 0; x < ow; x++) {
        const k = cx[x] * n;
        const at = x * RGB;
        out[cur * ow + x] = CoverBlur.pack(Math.trunc((sum[at] + Math.trunc(k / TWO)) / k),
          Math.trunc((sum[at + 1] + Math.trunc(k / TWO)) / k),
          Math.trunc((sum[at + TWO] + Math.trunc(k / TWO)) / k));
      }
    };
    for (let y = y0; y < y0 + ch; y++) {
      const by = Math.trunc((y - y0) * oh / ch);
      if (by !== cur) {
        if (cur >= 0) {
          flush();
        }
        cur = by;
        n = 0;
        sum.fill(0);
      }
      n++;
      const row = y * w + x0;
      for (let x = 0; x < cw; x++) {
        const v = src[row + x];
        const d = Math.trunc(x * ow / cw) * RGB;
        sum[d] += (v >>> RED) & BYTE;
        sum[d + 1] += (v >>> GREEN) & BYTE;
        sum[d + TWO] += v & BYTE;
      }
    }
    if (cur >= 0) {
      flush();
    }
    return out;
  }

  /**
   * The fixed-point sample position for output index `i` of `dst` from `src`.
   *
   * Written as `[nearIndex, farIndex, weight]` into `out` at `at`. The position
   * is in 1/256ths and clamped to the source range, which is what keeps the
   * bilinear upscale from reading past the last row or column.
   */
  private static axis(src: number, dst: number, i: number, out: Int32Array, at: number): void {
    const raw = (TWO * i + 1) * src * W256 / (TWO * dst) - W_HALF;
    const pos = Math.min(Math.max(raw, 0), (src - 1) * W256);
    const a = Math.trunc(pos / W256);
    out[at] = a;
    out[at + 1] = Math.min(a + 1, src - 1);
    out[at + TWO] = pos & W_MASK;
  }

  /** One channel of a bilinear sample, as `(top * (256-wy) + bot * wy + ROUND) >> 16`. */
  private static mix(a: number, b: number, c: number, d: number, s: number, wx: number, wy: number): number {
    const top = ((a >>> s) & BYTE) * (W256 - wx) + ((b >>> s) & BYTE) * wx;
    const bot = ((c >>> s) & BYTE) * (W256 - wx) + ((d >>> s) & BYTE) * wx;
    return (top * (W256 - wy) + bot * wy + ROUND) >> MIX;
  }

  /**
   * Bilinearly resamples the `sw` x `sh` window at (`x0`, `y0`) into `ow` x `oh`.
   *
   * Used when the cover is too small for the grid to box-average — the backdrop
   * then upsamples instead, so a tiny cover still fills the page without
   * blocky nearest-neighbour cells.
   */
  static bilinear(src: Int32Array, stride: number, x0: number, y0: number, sw: number, sh: number,
    ow: number, oh: number): Int32Array {
    const xs = new Int32Array(ow * RGB);
    for (let x = 0; x < ow; x++) {
      CoverBlur.axis(sw, ow, x, xs, x * RGB);
    }
    const ys = new Int32Array(RGB);
    const out = new Int32Array(ow * oh);
    for (let y = 0; y < oh; y++) {
      CoverBlur.axis(sh, oh, y, ys, 0);
      const r0 = (y0 + ys[0]) * stride + x0;
      const r1 = (y0 + ys[1]) * stride + x0;
      const wy = ys[TWO];
      for (let x = 0; x < ow; x++) {
        const at = x * RGB;
        const wx = xs[at + TWO];
        const a = src[r0 + xs[at]];
        const b = src[r0 + xs[at + 1]];
        const c = src[r1 + xs[at]];
        const d = src[r1 + xs[at + 1]];
        out[y * ow + x] = CoverBlur.pack(CoverBlur.mix(a, b, c, d, RED, wx, wy),
          CoverBlur.mix(a, b, c, d, GREEN, wx, wy), CoverBlur.mix(a, b, c, d, 0, wx, wy));
      }
    }
    return out;
  }

  /**
   * One box-blur pass along an axis, in place.
   *
   * `p` is the whole field, `off` the index of the line's first element, `n`
   * its length and `step` the distance between its elements. The window is
   * clamped at both ends, so the first and last `r` outputs average fewer real
   * samples — the same edge behaviour as the original, which is why a blurred
   * cover does not darken at its borders.
   */
  static boxPass(p: Int32Array, off: number, n: number, step: number, r: number, tmp: Int32Array): void {
    for (let i = 0; i < n; i++) {
      tmp[i] = p[off + i * step];
    }
    const w = TWO * r + 1;
    let s0 = 0;
    let s1 = 0;
    let s2 = 0;
    for (let i = -r; i <= r; i++) {
      const v = tmp[Math.min(Math.max(i, 0), n - 1)];
      s0 += (v >>> RED) & BYTE;
      s1 += (v >>> GREEN) & BYTE;
      s2 += v & BYTE;
    }
    for (let i = 0; i < n; i++) {
      p[off + i * step] = CoverBlur.pack(Math.trunc((s0 + Math.trunc(w / TWO)) / w),
        Math.trunc((s1 + Math.trunc(w / TWO)) / w), Math.trunc((s2 + Math.trunc(w / TWO)) / w));
      const a = tmp[Math.min(Math.max(i + r + 1, 0), n - 1)];
      const b = tmp[Math.min(Math.max(i - r, 0), n - 1)];
      s0 += ((a >>> RED) & BYTE) - ((b >>> RED) & BYTE);
      s1 += ((a >>> GREEN) & BYTE) - ((b >>> GREEN) & BYTE);
      s2 += (a & BYTE) - (b & BYTE);
    }
  }

  /** Three horizontal/vertical box passes, which approximate the Gaussian. */
  static blur(px: Int32Array, w: number, h: number, r: number): void {
    if (r <= 0) {
      return;
    }
    const tmp = new Int32Array(Math.max(w, h));
    for (let pass = 0; pass < PASSES; pass++) {
      for (let y = 0; y < h; y++) {
        CoverBlur.boxPass(px, y * w, w, 1, r, tmp);
      }
      for (let x = 0; x < w; x++) {
        CoverBlur.boxPass(px, x, h, w, r, tmp);
      }
    }
  }

  /**
   * The blurred cover grid for a `bw` x `bh` backdrop.
   *
   * Box-averages when the cover is large enough, bilinear-upscales when it is
   * not, then blurs at the sigma the scale asks for.
   */
  static cover(src: Int32Array, w: number, h: number, bw: number, bh: number, s: Scale): Grid | null {
    if (w <= 0 || h <= 0 || bw <= 0 || bh <= 0) {
      return null;
    }
    const g = CoverBlur.grid(bw, bh);
    const gw = g[0];
    const gh = g[1];
    if (gw < 1 || gh < 1) {
      return null;
    }
    let px: Int32Array;
    if (CoverBlur.fits(w, h, gw, gh)) {
      px = CoverBlur.area(src, w, h, gw, gh);
    } else {
      const c = CoverBlur.crop(w, h, bw, bh);
      if (c[0] <= 0 || c[1] <= 0) {
        return null;
      }
      px = CoverBlur.bilinear(src, w, Math.trunc((w - c[0]) / TWO), Math.trunc((h - c[1]) / TWO),
        c[0], c[1], gw, gh);
    }
    CoverBlur.blur(px, gw, gh, CoverBlur.radius(CoverBlur.sigma(s)));
    return new Grid(gw, gh, px);
  }

  /**
   * Composites a cover pixel over the tile colour, as `overTile`.
   *
   * The backdrop shows a cover blurred far enough that a transparent PNG's
   * holes would read as black, so every pixel is flattened onto the tile
   * colour before the blur.
   */
  static overTile(argb: number): number {
    const a = (argb >>> ALPHA) & BYTE;
    const bg = Tok.color_tile;
    const ch = (shift: number): number =>
      Math.trunc((((argb >>> shift) & BYTE) * a + ((bg >>> shift) & BYTE) * (BYTE - a) + HALF_BYTE) / BYTE);
    return CoverBlur.pack(ch(RED), ch(GREEN), ch(0));
  }
}
