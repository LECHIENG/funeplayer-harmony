// Ported 1:1 from kit/kit/.../kit/np/NpLayout.kt (GPL-3.0-or-later).
//
// Fidelity notes. Kotlin's Float is 32-bit, so `px(u, ppu)` multiplies in Float
// and only then rounds, `pen64` rounds a Float product, and every comparison in
// the hit tests is a Float comparison. ArkTS numbers are doubles, so each Float
// boundary below is reproduced with Math.fround before the rounding step.
//
// `roundToInt` / `Math.round` on a Float were probed against kotlinc: both round
// ties toward +Infinity and add 0.5 in double precision (0.49999997f -> 0), so
// plain `Math.round` on the frounded value matches.
//
// `fx` is BigDecimal HALF_UP scaling, which sends ties away from zero, so it is
// spelled out rather than reusing `Math.round`.

import { Tok } from '../../gen/Tok';
import { Board } from '../../gen/TokBoard';
import { Scale, Roles, Metrics } from '../Fonts';
import { Part } from '../motion/PageMove';

export const NP_RINGS = 3;
export const NP_BACK = 3;
export const NP_MARK = 4;
export const NP_PRESSES = 5;
export const NP_HEART = NP_RINGS - 1;

const HALF = 2.0;
const THIRD = 3.0;
const SIDES = 2;
const PEN = 64;
const FX = 65536;

function f(v: number): number {
  return Math.fround(v);
}

/**
 * Float-exact arithmetic.
 *
 * The token tables store the Kotlin `Float` literals as JS doubles, so a bare
 * `a + b` would add in double precision and round once. Kotlin adds two
 * Floats in 32-bit: each operand is already a Float, and the sum is rounded to
 * a Float. `add`/`sub`/`mul`/`div` reproduce that by narrowing the operands
 * first, so `-3.9f + 68.7f` yields 64.799995f rather than 64.8f — the 1px
 * difference that flips `px()` at a .5 boundary.
 */
function add(a: number, b: number): number {
  return f(f(a) + f(b));
}

function sub(a: number, b: number): number {
  return f(f(a) - f(b));
}

function mul(a: number, b: number): number {
  return f(f(a) * f(b));
}

function div(a: number, b: number): number {
  return f(f(a) / f(b));
}

/** Kotlin's `fx(u)`: BigDecimal(u) * 65536 at scale 0, RoundingMode.HALF_UP. */
function fxOf(u: number): number {
  // u is a Float and 65536 is a power of two, so the product is exact in a
  // double; only the final rounding matters, and HALF_UP goes away from zero.
  const v = f(u) * FX;
  return v < 0 ? -Math.floor(-v + 0.5) : Math.floor(v + 0.5);
}

/** `px(u, ppu)`: the product is a Float, then roundToInt (ties toward +Inf). */
function pxF(u: number, ppu: number): number {
  return Math.round(f(f(u) * f(ppu)));
}

/** `textPx(size, ppu, minTextPx)`: max in Float, then roundToInt. */
function textPxF(size: number, ppu: number, minTextPx: number): number {
  return Math.round(Math.max(f(minTextPx), f(f(size) * f(ppu))));
}

/** `pen64(u, ppu)`: Math.round over a Float product. */
function pen64F(u: number, ppu: number): number {
  return Math.round(f(f(f(u) * f(ppu)) * PEN));
}

/** `ringHalo(d)` from kit/Glow.kt: Long arithmetic with truncating division. */
export function ringHalo(d: number): number {
  const glow = fxOf(Tok.vol_glowRing);
  const ring = fxOf(Tok.vol_ring);
  return Math.max(1, Math.trunc((glow * d + Math.trunc(ring / SIDES)) / ring));
}

export enum NpRingPlace { AboveBar, Units }

export enum NpWakeBand { Top, Text, Art, Times, Title, Next, Rings }

export class NpRect {
  readonly x0: number;
  readonly y0: number;
  readonly x1: number;
  readonly y1: number;

  constructor(x0: number, y0: number, x1: number, y1: number) {
    this.x0 = x0;
    this.y0 = y0;
    this.x1 = x1;
    this.y1 = y1;
  }

  get w(): number {
    return this.x1 - this.x0;
  }

  get h(): number {
    return this.y1 - this.y0;
  }
}

export class NpLayout {
  readonly p: number;
  readonly s: Scale;
  private readonly b: Board;

  readonly backSize: number;
  readonly backClip: NpRect;
  readonly backCx: number;
  readonly backCy: number;
  readonly backStroke: number;
  readonly backStrokeIdle: number;
  readonly backGlyph: number;

  readonly textX64: number;
  readonly textClip: NpRect;
  readonly artistY: number;
  readonly albumY: number;
  readonly fromY: number;

  readonly artSide: number;
  readonly artX: number;
  readonly artY: number;
  readonly btGlyph: number;

  readonly bar: NpRect;
  readonly seekBand: NpRect;

  readonly timeBase: number;
  readonly timeX64: number;
  readonly timeRight64: number;
  readonly timeWideRight64: number;
  readonly timePair64: number;
  readonly art64: number;

  readonly titleY: number;
  readonly nextTracks: number;
  readonly nextX64: number;
  readonly ringYU: number;
  private readonly navLines: number;
  readonly nextLines: number;

  readonly titleTopU: number;
  readonly titleBottomU: number;

  readonly ringD: number;
  readonly ringCy: number;
  readonly ringStroke: number;
  readonly ringStrokeFocused: number;
  readonly repeatOne: number;

  readonly markX: number;
  readonly markY: number;
  private readonly markXU: number;
  private readonly markYU: number;

  readonly statusClip: number;

  readonly ringRect: NpRect;

  /** Keyed by `NpWakeBand`, as `Map<NpWakeBand, NpRect>` in Kotlin. */
  readonly wakeBands: Map<number, NpRect>;

  constructor(s: Scale, place: NpRingPlace = NpRingPlace.AboveBar) {
    this.s = s;
    this.b = s.board;
    this.p = f(s.stdPpu);
    const b = this.b;
    const p = this.p;

    this.backSize = pxF(Tok.npBackRing, p);
    this.backClip = new NpRect(0, 0,
      pxF(add(Tok.npBackRingX, Tok.npBackRing), p) + ringHalo(this.backSize),
      pxF(add(Tok.npBackRingY, Tok.npBackRing), p) + ringHalo(this.backSize));
    this.backCx = pxF(add(Tok.npBackRingX, div(Tok.npBackRing, HALF)), p);
    this.backCy = pxF(add(Tok.npBackRingY, div(Tok.npBackRing, HALF)), p);
    this.backStroke = pxF(Tok.npBackRingStroke, p);
    this.backStrokeIdle = pxF(Tok.ringStrokeIdle, p);
    this.backGlyph = pxF(Tok.npBackGlyph, p);

    this.textX64 = pen64F(Tok.npTextX, p);
    this.textClip = new NpRect(pxF(Tok.npTextX, p), 0, pxF(Tok.npTextRight, p), s.heightPx);
    this.artistY = pxF(b.npArtistY, p);
    this.albumY = pxF(b.npAlbumY, p);
    this.fromY = pxF(b.npFromBaseline, p);

    this.artSide = pxF(b.npArt, p);
    this.artX = pxF(Tok.npArtX, p);
    this.artY = pxF(b.npArtTop, p);
    this.btGlyph = pxF(Tok.npBtGlyph, p);

    const barY0 = this.artY + this.artSide + pxF(Tok.npBarGap, p);
    this.bar = new NpRect(this.artX, barY0, this.artX + this.artSide,
      barY0 + pxF(Tok.npBarHeight, p));

    this.seekBand = new NpRect(pxF(Tok.npSeekBandX0, p), pxF(b.npProgressY, p),
      pxF(b.npSeekBandX1, p), pxF(b.npSeekBandBottom, p));

    this.timeBase = pxF(add(b.npProgressY, Tok.npTimeBaseline), p);
    this.timeX64 = pen64F(Tok.npArtX, p);
    this.timeRight64 = pen64F(add(Tok.npArtX, b.npArt), p);
    this.timeWideRight64 = pen64F(sub(s.w, Tok.edge), p);
    this.timePair64 = pen64F(Tok.npTimePairGap, p);
    this.art64 = pen64F(b.npArt, p);

    this.titleY = pxF(b.npTitleY, p);
    this.nextTracks = Math.trunc(b.npNextCount);
    this.nextX64 = pen64F(add(Tok.npTextX, Tok.npNextIndent), p);
    // ringYU must be set before nextLines, which counts nextBaseU against it.
    this.ringYU = !s.navOn
      ? f(b.npRingY)
      : (place === NpRingPlace.AboveBar
        ? sub(add(b.npRingY, s.stdContentBottom), s.stdH)
        : f(b.npRingNavY));
    this.navLines = Math.trunc(s.navOn ? b.npNextNavCount : b.npNextCount);
    this.nextLines = (s.navOn && place === NpRingPlace.AboveBar)
      ? this.countAboveRing(this.navLines)
      : this.navLines;

    this.titleTopU = sub(b.npTitleY, mul(Tok.capHeight, Roles.npViewTitle.size));
    this.titleBottomU = this.nextBaseU(Math.max(this.nextLines - 1, 0));

    this.ringD = pxF(Tok.npRing, p);
    this.ringCy = pxF(this.ringYU, p);
    this.ringStroke = pxF(Tok.npRingStroke, p);
    this.ringStrokeFocused = pxF(Tok.ringStrokeFocused, p);
    this.repeatOne = pxF(Tok.npRepeatOne, p);

    this.markX = this.artX + this.artSide + pxF(Tok.tileLGutter, p) + Math.trunc(this.ringD / 2);
    this.markY = this.artY + this.artSide - Math.trunc((this.ringD + 1) / 2);
    this.markXU = add(add(add(Tok.npArtX, b.npArt), Tok.tileLGutter), div(Tok.npRing, HALF));
    this.markYU = sub(add(b.npArtTop, b.npArt), div(Tok.npRing, HALF));

    this.statusClip = pxF(add(Tok.npStatusTop, Tok.npStatusHeight), p);

    const rd = pxF(Tok.npBackRing, p);
    const rr = pxF(div(Tok.npBackRing, HALF), p);
    const rside = rd + rr - Math.trunc(rd / 2);
    const rx0 = pxF(add(Tok.npBackRingX, div(Tok.npBackRing, HALF)), p) - rr;
    const ry0 = pxF(add(Tok.npBackRingY, div(Tok.npBackRing, HALF)), p) - rr;
    this.ringRect = new NpRect(rx0, ry0, rx0 + rside, ry0 + rside);

    const bw = s.widthPx;
    const bh = s.heightPx;
    let last = 0;
    const e: number[] = [0];
    const next = (v: number): void => {
      last = Math.min(Math.max(v, last), bh);
      e.push(last);
    };
    next(pxF(add(Tok.npBackRingY, Tok.npBackRing), p));
    next(this.artY);
    next(this.bar.y1);
    next(pxF(div(add(add(b.npProgressY, Tok.npTimeBaseline), this.titleTopU), HALF), p));
    next(pxF(add(b.npTitleY, div(Tok.npNextDrop, THIRD)), p));
    next(pxF(sub(sub(this.ringYU, div(Tok.npRing, HALF)), Tok.npRingStroke), p));
    next(bh);
    const bands = new Map<number, NpRect>();
    for (let i = 0; i < 7; i++) {
      bands.set(i, new NpRect(0, e[i], bw, e[i + 1]));
    }
    this.wakeBands = bands;
  }

  /** `(0 until n).count { nextBaseU(it) < ringYU - Tok.npRing / HALF }`. */
  private countAboveRing(n: number): number {
    const limit = sub(this.ringYU, div(Tok.npRing, HALF));
    let c = 0;
    for (let i = 0; i < n; i++) {
      if (this.nextBaseU(i) < limit) {
        c++;
      }
    }
    return c;
  }

  nextBaseU(i: number): number {
    return add(add(this.b.npTitleY, Tok.npNextDrop), mul(f(i), Tok.npNextLinePitch));
  }

  nextBase(i: number): number {
    return pxF(this.nextBaseU(i), this.p);
  }

  ringCxU(i: number): number {
    switch (i) {
      case 0:
        return f(Tok.npRingCx0);
      case 1:
        return f(Tok.npRingCx1);
      default:
        return f(Tok.npRingCx2);
    }
  }

  ringCx(i: number): number {
    return pxF(this.ringCxU(i), this.p);
  }

  backHit(x: number, y: number): boolean {
    return f(x) < add(Tok.npBackRingX, Tok.npBackRing)
      && f(y) < add(Tok.npBackRingY, Tok.npBackRing);
  }

  ringHit(x: number, y: number, rings: number, bottomBand: boolean = true): number {
    const c0 = this.ringCxU(0);
    const c1 = this.ringCxU(1);
    const c2 = this.ringCxU(NP_HEART);
    const lo = sub(c0, div(sub(c1, c0), HALF));
    const hi = add(c2, div(sub(c2, c1), HALF));
    const top = this.titleBottomU;
    const band = sub(mul(HALF, this.ringYU), top);
    const bottom = bottomBand
      ? Math.min(band, sub(this.s.stdH, Tok.gesture_bottom))
      : band;
    if (f(x) < lo || f(x) >= hi || f(y) < f(top) || f(y) >= bottom) {
      return -1;
    }
    const i = f(x) < div(add(c0, c1), HALF)
      ? 0
      : (f(x) < div(add(c1, c2), HALF) ? 1 : NP_HEART);
    return i < rings ? i : -1;
  }

  markHit(x: number, y: number): boolean {
    const half = div(Tok.npMarkHit, HALF);
    return f(x) >= Math.max(sub(this.markXU, half), add(Tok.npArtX, this.b.npArt))
      && f(x) < Math.min(add(this.markXU, half), f(this.s.w))
      && f(y) >= sub(this.markYU, half)
      && f(y) < add(this.markYU, half);
  }

  titleHit(x: number, y: number): boolean {
    return f(x) >= f(Tok.npTextX) && f(x) < sub(this.s.w, Tok.edge)
      && f(y) >= f(this.titleTopU) && f(y) < f(this.titleBottomU);
  }

  artHit(x: number, y: number): boolean {
    return f(x) >= f(Tok.npArtX) && f(x) < add(Tok.npArtX, this.b.npArt)
      && f(y) >= f(this.b.npArtTop) && f(y) < add(this.b.npArtTop, this.b.npArt);
  }

  seekHit(x: number, y: number): boolean {
    return f(x) >= f(Tok.npSeekBandX0) && f(x) < f(this.b.npSeekBandX1)
      && f(y) >= f(this.b.npProgressY) && f(y) < f(this.b.npSeekBandBottom);
  }

  seekAt(x: number, durationMs: number): number {
    const lo = f(Tok.npArtX);
    const span = add(Tok.npArtX, this.b.npArt);
    const c = Math.min(Math.max(f(x), lo), span);
    return Math.trunc(mul(f(durationMs), div(sub(c, lo), this.b.npArt)));
  }

  /** Keyed by `Part`, as `Map<Part, NpRect>` in Kotlin. */
  partRects(variant: boolean, lyrics: boolean): Map<number, NpRect> {
    const b = this.b;
    const p = this.p;
    const w = this.s.widthPx;
    const h = this.s.heightPx;
    const half = 2;
    const ap = textPxF(Roles.npViewArtist.size, p, b.minTextPx);
    const lp = textPxF(Roles.npViewAlbum.size, p, b.minTextPx);
    let top = this.artistY - Metrics.ascent(ap);
    if (variant) {
      top = Math.min(top, this.fromY - Metrics.ascent(textPxF(Roles.sectionLabel.size, p, b.minTextPx)));
    }
    const mid = Math.trunc((this.artistY + Metrics.descent(ap) + this.albumY - Metrics.ascent(lp) + 1) / half);
    let last = 0;
    const next = (v: number): number => {
      last = Math.min(Math.max(v, last), h);
      return last;
    };
    const eTop = next(top);
    const eMid = next(mid);
    const eArt = next(this.artY);
    const eBar0 = next(this.bar.y0);
    const eBar1 = next(this.bar.y1);
    const eTime = next(pxF(div(add(add(b.npProgressY, Tok.npTimeBaseline), this.titleTopU), HALF), p));
    const eTitle = next(pxF(add(b.npTitleY, div(Tok.npNextDrop, THIRD)), p));
    const eRing = next(pxF(sub(sub(this.ringYU, div(Tok.npRing, HALF)), Tok.npRingStroke), p));
    const eEnd = next(h);
    const tx = this.artX + Math.trunc(this.artSide / half);
    const rx = pxF(div(add(Tok.npRingCx0, Tok.npRingCx1), HALF), p);
    const st = pxF(Tok.npStatusTop, p);
    const sh = pxF(Tok.npStatusHeight, p);
    const tp = textPxF(Tok.npStatusText, p, b.minTextPx);
    const sb = st + Math.trunc((sh - Metrics.ascent(tp) - Metrics.descent(tp)) / half) + Metrics.ascent(tp);
    const none = new NpRect(0, 0, 0, 0);
    const out = new Map<number, NpRect>();
    out.set(Part.NpStatus, new NpRect(0, 0, w,
      Math.min(Math.max(st + sh, sb + Metrics.descent(tp)), eTop)));
    out.set(Part.NpArtist, none);
    out.set(Part.NpAlbum, none);
    out.set(Part.NpIn, none);
    out.set(Part.NpBar, none);
    out.set(Part.NpTimeL, none);
    out.set(Part.NpTimeR, none);
    out.set(Part.NpTitle, none);
    out.set(Part.NpNext, none);
    out.set(Part.NpShuffle, new NpRect(0, eRing, rx, eEnd));
    out.set(Part.NpRings, new NpRect(rx, eRing, w, eEnd));
    if (lyrics) {
      out.set(Part.NpTitle, new NpRect(0, eTop, w, eRing));
      return out;
    }
    out.set(Part.NpArtist, new NpRect(0, eTop, w, eMid));
    out.set(Part.NpAlbum, new NpRect(0, eMid, w, eArt));
    out.set(Part.NpIn, new NpRect(0, eArt, w, eBar0));
    out.set(Part.NpBar, new NpRect(0, eBar0, w, eBar1));
    out.set(Part.NpTimeL, new NpRect(0, eBar1, tx, eTime));
    out.set(Part.NpTimeR, new NpRect(tx, eBar1, w, eTime));
    out.set(Part.NpTitle, new NpRect(0, eTime, w, eTitle));
    out.set(Part.NpNext, new NpRect(0, eTitle, w, eRing));
    return out;
  }
}
