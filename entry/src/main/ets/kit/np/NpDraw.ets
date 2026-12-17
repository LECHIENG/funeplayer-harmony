// Ported 1:1 from kit/screens/.../nowplaying/NpPaint.kt (GPL-3.0-or-later).
//
// The drawing half of NpPaint.kt. NpPaint.ets holds the look functions — the
// per-frame numbers — and is differentially verified; this file turns those
// numbers into pixels, so it has to be read against the original rather than
// measured.
//
// Fidelity notes.
//   * Every coordinate the original passes as a Float is frounded here, and the
//     two `Math.round` calls that decide icon placement (the repeat-one offset)
//     round ties toward +Infinity as Kotlin's roundToInt does.
//   * `ringPress` is Glow.kt's halo: an offscreen-blurred ring mask drawn under
//     the ring. GlowMath is ported below in full, including the three-pass box
//     blur and the hole cut, because the halo's softness is part of the look.
//   * `npArt` scales a cover bitmap to `artSide` exactly as `drawImage` with a
//     destination size does — one pixel to one pixel, no filtering.
//   * `rec` (DrawRecord) is dropped: it only feeds the original's transition
//     recorder, and nothing on this side reads it back.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { Glyph, Glyphs } from '../../gen/Glyphs';
import { Tok } from '../../gen/Tok';
import { Role, Roles, px, roleFont, rolePx } from '../Fonts';
import type { Scale } from '../Fonts';
import { Edges } from '../Edges';
import { drawArc, drawGlyph, drawRing } from '../GlyphDraw';
import { alpha255 } from '../Alpha';
import { drawWord } from '../text/Draw';
import { Cover, TextFace, Word, word } from '../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../text/Bidi';
import type { ArtImage } from '../art/Art';
import { NpLayout, NpRect } from './NpLayout';
import { NP_PARTS, NpPart } from './NpSplit';
import {
  NpBackLook, NpCover, NpFrame, NpMarkLook, NpRingsLook, NpTimes,
  npFromRole, npNextRole, npTimeRole, npTimes, penPx, timeRight64,
} from './NpPaint';
import { NpShown } from './Track';
import { NowPlayingModel } from './NowPlayingModel';
import { hilog } from '@kit.PerformanceAnalysisKit';

const HALF = 2;
const HALF_TURN = 180.0;

function f(v: number): number {
  return Math.fround(v);
}

// ------------------------------------------------------------------- inks

/** `Scheme` (Text.kt:36): the two colour schemes a page can be in. */
export enum Scheme {
  Dark,
  Black,
}

/**
 * `Ink` from Text.kt, as the colours the page draws with.
 *
 * The original exposes them as `Color` objects; here they are ARGB ints, which
 * is what `Brush.setColor` takes. `BG` is the original's `bg` getter: it resolves
 * through `scheme`, and nothing in the port sets `scheme`, so it stays the Dark
 * grey. Until 2026-12-13 this class carried only four of the original's eleven
 * members (`white` / `tile` / `bg` / `black`) and `BG` was a plain field.
 */
export class Ink {
  /** `scheme` (Text.kt:39): `by mutableStateOf(Scheme.Dark)`. */
  static scheme: Scheme = Scheme.Dark;
  static readonly WHITE: number = 0xFFFFFFFF;
  /** `gray` (Text.kt:41): the Dark background. */
  private static readonly GRAY: number = Tok.color_bg;
  /** `bg` (Text.kt:42): the Black scheme paints the background black. */
  static get BG(): number {
    return Ink.scheme === Scheme.Black ? Ink.BLACK : Ink.GRAY;
  }
  static readonly ELEVATED: number = Tok.color_bgElevated;
  static readonly TILE: number = Tok.color_tile;
  static readonly TILE_PRESSED: number = Tok.color_tilePressed;
  static readonly BORDER: number = Tok.color_border;
  static readonly HEADER: number = Tok.color_pageHeader;
  static readonly PIVOT_INACTIVE: number = Tok.color_pivotInactive;
  static readonly BLACK: number = Tok.color_black;
}

/** A brush and a pen in the page's ink, with their alphas set per draw. */
export class Inks {
  readonly brush: drawing.Brush;
  readonly pen: drawing.Pen;

  constructor(color: number = Ink.WHITE) {
    this.brush = new drawing.Brush();
    this.brush.setColor(color);
    this.brush.setAntiAlias(true);
    this.pen = new drawing.Pen();
    this.pen.setColor(color);
    this.pen.setAntiAlias(true);
  }

  /** Re-inks both, as the accent colour switches. */
  setColor(color: number): void {
    this.brush.setColor(color);
    this.pen.setColor(color);
  }
}

// ------------------------------------------------------------- text ink

/** `NpInk`: the words of one track, laid out for the roles they draw in. */
export class NpInk {
  readonly shown: NpShown;
  readonly artist: Word;
  readonly album: Word;
  readonly title: Word;
  readonly next: Word[];
  readonly from: Word;

  constructor(shown: NpShown, artist: Word, album: Word, title: Word, next: Word[], from: Word) {
    this.shown = shown;
    this.artist = artist;
    this.album = album;
    this.title = title;
    this.next = next;
    this.from = from;
  }
}

/** `NpTimeInk`: the two time words and the bar state they belong to. */
export class NpTimeInk {
  readonly t: NpTimes;
  readonly left: Word;
  readonly right: Word | null;

  constructor(t: NpTimes, left: Word, right: Word | null) {
    this.t = t;
    this.left = left;
    this.right = right;
  }
}

/**
 * `NpMeasure`: builds the words a track shows, in the roles it shows them.
 *
 * `roleStyle` in the original is `Fonts.style(role, rolePx, density,
 * role.tracking * ppu, scale.minStem)`, which resolves the weight through the
 * stem rule and the size through `textPx`. The port's `roleFont` applies the
 * same stem rule, so a role's face and size here are the ones the original
 * resolves.
 */
export class NpMeasure {
  readonly g: NpLayout;
  private readonly covers = new Map<number, Cover>();

  constructor(g: NpLayout) {
    this.g = g;
  }

  private cover(file: number): Cover {
    let c = this.covers.get(file);
    if (c === undefined) {
      c = Cover.ofFile(file);
      this.covers.set(file, c);
    }
    return c;
  }

  word(t: string, r: Role): Word {
    const s = this.g.s;
    const size = rolePx(r, s, this.g.p);
    const file = roleFont(r, s, this.g.p);
    const regular = file;
    const style = new TextFace(file, size, f(r.tracking * this.g.p) / size);
    // Words.kt falls back to the regular weight where the styled face lacks a
    // character. The port's roles all resolve to one Selawik weight at a time,
    // so the styled face is the regular face and no fallback applies — but the
    // cover is still passed, so a role that does diverge keeps working.
    return word(t, r.cased, style, new TextFace(regular, size, style.track), this.cover(file),
      s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  }

  ink(n: NpShown, variant: boolean): NpInk {
    const nr = npNextRole(this.g, variant);
    const next: Word[] = [];
    for (let i = 0; i < this.g.nextLines; i++) {
      next.push(this.word(n.nextLine(i), nr));
    }
    return new NpInk(
      n,
      this.word(n.artist, Roles.npViewArtist),
      this.word(n.album, Roles.npViewAlbum),
      this.word(n.title, Roles.npViewTitle),
      next,
      this.word(n.from, npFromRole(this.g)),
    );
  }

  time(t: NpTimes): NpTimeInk {
    const r = npTimeRole(this.g);
    return new NpTimeInk(t, this.word(t.left, r), t.right === null ? null : this.word(t.right, r));
  }
}

/** `NpInks`: the ink cache, keyed on the shown track and the variant. */
export class NpInks {
  private readonly measure: NpMeasure;
  private readonly m: NowPlayingModel;
  private key: NpShown | null = null;
  private keyVariant: boolean = false;
  private held: NpInk | null = null;
  private times: NpTimes | null = null;
  private timeInk: NpTimeInk | null = null;

  constructor(measure: NpMeasure, m: NowPlayingModel) {
    this.measure = measure;
    this.m = m;
  }

  ink(now: number): NpInk {
    const n = this.m.shownAt(now);
    const h = this.held;
    if (h !== null && this.key !== null && this.key.equals(n) && this.keyVariant === this.m.variant) {
      return h;
    }
    const made = this.measure.ink(n, this.m.variant);
    this.key = n;
    this.keyVariant = this.m.variant;
    this.held = made;
    return made;
  }

  /**
   * The original is `held ?: ink(now)`, which is safe only because its model
   * already carries the track when the page is first painted. Here the page is
   * also painted *during* a move, before `sync` has run, so the first `ink`
   * measures an empty `NpShown` - and `held ?:` then pins that empty word for
   * the life of the page. Routing through `ink` keeps the key comparison in
   * play: it re-measures on a track change, not on every frame.
   */
  shownInk(now: number): NpInk {
    return this.ink(now);
  }

  /** Same reason as `shownInk`: the original's `timeInk ?:` freezes the clock. */
  shownTime(now: number, nanos: number): NpTimeInk {
    return this.time(now, nanos);
  }

  time(now: number, nanos: number): NpTimeInk {
    const t = npTimes(this.measure.g, this.m, now, nanos);
    const h = this.timeInk;
    if (h !== null && this.times !== null && sameTimes(this.times, t)) {
      return h;
    }
    const made = this.measure.time(t);
    this.times = t;
    this.timeInk = made;
    return made;
  }
}

/** `NpTimes` is a data class; the cache compares it field by field. */
function sameTimes(a: NpTimes, b: NpTimes): boolean {
  return a.left === b.left && a.right === b.right && a.fill === b.fill && a.shown === b.shown;
}

// ------------------------------------------------------------ glow maths

const PASSES = 3;
const SIDES = 2;
const SQUARE = 4;
const FULL = 255;
/** Glow.kt:34-37: the tile mask's spare core and how many of them are kept. */
const CORE_PAD = 3;
const TILE_MASKS = 8;

/**
 * `GlowMath` from Glow.kt: a separable box blur over an alpha field.
 *
 * `pass` is a running-sum box blur; `glow` pads the field by `grow`, runs
 * `PASSES` horizontal/vertical pairs and cuts a circular hole. The halo's
 * falloff is exactly this, so the arithmetic is reproduced rather than
 * approximated by a system blur — a `MaskFilter` would give a different radius
 * curve.
 */
export class GlowMath {
  private constructor() {}

  static dilate(src: Int32Array, w: number, h: number, r: number): Int32Array {
    if (w <= 0 || h <= 0 || r <= 0) {
      return src.slice();
    }
    const b = new Int32Array(w * h);
    for (let y = 0; y < h; y++) {
      GlowMath.maxLine(src, b, y * w, w, 1, r);
    }
    const out = new Int32Array(w * h);
    for (let x = 0; x < w; x++) {
      GlowMath.maxLine(b, out, x, h, w, r);
    }
    return out;
  }

  /**
   * The running maximum over `[i - r, i + r]`, clamped to the line, for one line
   * of the field.
   *
   * The original walks the whole window for every pixel; a monotonic deque gives
   * the same maximum in one pass. On the device a home row's press glow is a
   * 533×275 field at r=9, which cost 318 ms as the nested loop — the frame the
   * press starts on.
   */
  private static maxLine(src: Int32Array, to: Int32Array, o: number, len: number, step: number,
    r: number): void {
    const dq = new Int32Array(len);
    const dv = new Int32Array(len);
    let head = 0;
    let tail = 0;
    let next = 0;
    let nextAt = o;
    for (let i = 0; i < len; i++) {
      const hi = i + r < len - 1 ? i + r : len - 1;
      while (next <= hi) {
        const v = src[nextAt];
        while (tail > head && dv[tail - 1] <= v) {
          tail--;
        }
        dq[tail] = next;
        dv[tail] = v;
        tail++;
        next++;
        nextAt += step;
      }
      const lo = i - r;
      while (dq[head] < lo) {
        head++;
      }
      to[o + i * step] = dv[head];
    }
  }

  private static pass(src: Int32Array, to: Int32Array, r: number, len: number, lines: number,
    step: number, line: number): void {
    const n = SIDES * r + 1;
    // Hoisted out of the inner loop: the rounding term is a constant, and the
    // truncation below is the same integer division the original does with
    // `Math.floor` on non-negative operands — without the call per pixel.
    const half = Math.floor(n / SIDES);
    for (let l = 0; l < lines; l++) {
      const o = l * line;
      let sum = 0;
      const first = Math.min(r, len);
      for (let i = 0; i < first; i++) {
        sum += src[o + i * step];
      }
      for (let i = 0; i < len; i++) {
        const add = i + r;
        if (add < len) {
          sum += src[o + add * step];
        }
        const sub = i - r - 1;
        if (sub >= 0) {
          sum -= src[o + sub * step];
        }
        // Kotlin's integer division truncates toward zero, which is what
        // `| 0` gives here because both operands are non-negative.
        to[o + i * step] = ((sum + half) / n) | 0;
      }
    }
  }

  static glow(src: Int32Array, w: number, h: number, grow: number, reach: number, hole: number = 0): Int32Array {
    const gw = w + SIDES * grow;
    const gh = h + SIDES * grow;
    const a = new Int32Array(Math.max(0, gw) * Math.max(0, gh));
    if (w <= 0 || grow <= 0) {
      return a;
    }
    for (let y = 0; y < h; y++) {
      a.set(src.subarray(y * w, (y + 1) * w), (y + grow) * gw + grow);
    }
    const b = new Int32Array(a.length);
    for (let k = 0; k < PASSES; k++) {
      const r = reach > 0 ? Math.floor((reach + PASSES - 1 - k) / PASSES) : Math.max(1, Math.floor(grow / PASSES));
      if (r <= 0) {
        continue;
      }
      GlowMath.pass(a, b, r, gw, gh, 1, gw);
      GlowMath.pass(b, a, r, gh, gw, gw, 1);
    }
    if (hole > 0) {
      const cut = SQUARE * hole * hole;
      for (let y = 0; y < gh; y++) {
        for (let x = 0; x < gw; x++) {
          const dx = SIDES * x + 1 - gw;
          const dy = SIDES * y + 1 - gh;
          if (dx * dx + dy * dy < cut) {
            a[y * gw + x] = 0;
          }
        }
      }
    }
    return a;
  }
}

/** `ringHalo(d)`: how far the press halo spreads around a ring of diameter `d`. */
export function ringHalo(d: number): number {
  const num = Math.floor(Tok.vol_glowRing * d + Math.floor(Tok.vol_ring / SIDES));
  return Math.max(1, Math.floor(num / Tok.vol_ring));
}

/**
 * A halo mask: an alpha field packed into a `PixelMap`, and where its top-left
 * corner sits relative to the centre it was built for.
 *
 * `scale` is how many device pixels one mask pixel covers. A glow is soft, so
 * its field is built at `TILE_MASK_SCALE` (a quarter) and blown back up when it
 * is drawn: the field is where the time goes (a JS dilate + box blur over every
 * pixel), and a quarter-linear field is a sixteenth of the pixels.
 */
export class GlowMask {
  readonly image: image.PixelMap;
  readonly x: number;
  readonly y: number;
  readonly scale: number;

  constructor(pm: image.PixelMap, x: number, y: number, scale: number = 1) {
    this.image = pm;
    this.x = x;
    this.y = y;
    this.scale = scale;
  }
}

/** Device pixels per mask pixel for a tile glow's field. */
const TILE_MASK_SCALE: number = 4;

/**
 * `GlowCache.halo`: the press halo of a ring, built once per ring geometry.
 *
 * The source is a rasterised ring, so the mask has to be rendered offscreen.
 * `drawing.Surface` gives a canvas of the right size; the ring is drawn on it
 * and its alpha read back, which is what `raster` does in Glow.kt.
 */
export class GlowCache {
  private static readonly halos = new Map<string, GlowMask>();
  private static readonly tiles = new Map<string, GlowMask>();
  private static readonly glyphs = new Map<string, GlowMask>();
  private static readonly tileKeys: string[] = [];

  private constructor() {}

  static halo(d: number, stroke: number, grow: number, spread: number = 0): GlowMask | null {
    const key = `halo:${d}:${stroke}:${grow}:${spread}`;
    const hit = GlowCache.halos.get(key);
    if (hit !== undefined) {
      return hit;
    }
    const n = d + SIDES * spread;
    if (n <= 0 || grow <= 0) {
      return null;
    }
    const c = n / SIDES;
    const src = GlowCache.raster(n, n, (canvas, pen) => {
      drawRing(canvas, pen, c, c, n, stroke + SIDES * spread, 1.0);
    });
    if (src === null) {
      return null;
    }
    const out = GlowMath.glow(src, n, n, grow, 0, Math.floor(d / SIDES));
    const w = n + SIDES * grow;
    const mask = GlowCache.image(out, w, w);
    if (mask === null) {
      return null;
    }
    const made = new GlowMask(mask, -Math.floor(w / 2), -Math.floor(w / 2));
    GlowCache.halos.set(key, made);
    return made;
  }

  /**
   * The alpha of `w` x `h` after drawing with `draw`, or null when an offscreen
   * target is not available.
   *
   * `drawing.Canvas(pixelmap)` is the offscreen surface here: a blank PixelMap
   * of the right size is the drawing target, and its alpha channel is read back
   * as the coverage Glow.kt's `raster` returns.
   */
  private static raster(w: number, h: number,
    draw: (canvas: drawing.Canvas, pen: drawing.Pen) => void): Int32Array | null {
    const opts: image.InitializationOptions = {
      alphaType: image.AlphaType.PREMUL,
      editable: true,
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: { width: w, height: h },
    };
    const target = image.createPixelMapSync(opts);
    if (target === null) {
      return null;
    }
    const canvas = new drawing.Canvas(target);
    canvas.clear(0x00000000);
    const pen = new drawing.Pen();
    pen.setColor(Ink.WHITE);
    pen.setAntiAlias(true);
    draw(canvas, pen);
    const buf = new ArrayBuffer(w * h * 4);
    target.readPixelsToBufferSync(buf);
    const px = new Uint8Array(buf);
    const out = new Int32Array(w * h);
    for (let i = 0; i < w * h; i++) {
      // The ring is drawn in opaque white, so the alpha channel is the coverage
      // the mask wants.
      out[i] = px[i * 4 + 3];
    }
    return out;
  }

  /**
   * Packs an alpha field into a white `PixelMap`, as Glow.kt's `image` does
   * (`(cov shl ALPHA_SHIFT) or RGB`, Glow.kt:302-305).
   *
   * The options are deliberately the ones Art.ets:502-507 uses for a cover. A
   * mask created with an explicit `alphaType` / `srcPixelFormat` read back
   * correctly but `Canvas.drawImage` painted nothing on the device (seen on the
   * jump grid's press glow, 2026-12-10).
   */
  private static image(cov: Int32Array, w: number, h: number): image.PixelMap | null {
    const buf = new ArrayBuffer(cov.length * 4);
    const px = new Uint8Array(buf);
    for (let i = 0; i < cov.length; i++) {
      const a = Math.min(FULL, Math.max(0, cov[i]));
      px[i * 4] = FULL;
      px[i * 4 + 1] = FULL;
      px[i * 4 + 2] = FULL;
      px[i * 4 + 3] = a;
    }
    const opts: image.InitializationOptions = {
      size: { width: w, height: h },
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      editable: true,
    };
    return image.createPixelMapSync(buf, opts);
  }

  /** Glow.kt:325-335: a tile glow rendered whole when the tile is small. */
  private static tileWhole(w: number, h: number, src: number, hole: number,
    d: number, g: number): Int32Array {
    const sw = w + SIDES * d;
    const sh = h + SIDES * d;
    const cov = new Int32Array(sw * sh);
    for (let y = d + src; y < d + h - src; y++) {
      for (let x = d + src; x < d + w - src; x++) {
        cov[y * sw + x] = FULL;
      }
    }
    const out = GlowMath.glow(GlowMath.dilate(cov, sw, sh, d), sw, sh, g, g);
    const ow = sw + SIDES * g;
    const r = d + g;
    for (let y = r + hole; y < r + h - hole; y++) {
      for (let x = r + hole; x < r + w - hole; x++) {
        out[y * ow + x] = 0;
      }
    }
    return out;
  }

  /** Glow.kt:337-345: stretch a small tile mask to a bigger tile. */
  private static expand(src: Int32Array, sw: number, sh: number, w: number, h: number): Int32Array {
    const grow = w - sw;
    const midW = Math.floor(sw / 2);
    const midH = Math.floor(sh / 2);
    const from = (v: number, n: number, g: number, mid: number): number =>
      v < mid ? v : (v < mid + g ? mid : v - g);
    const out = new Int32Array(w * h);
    for (let y = 0; y < h; y++) {
      const sy = from(y, sh, h - sh, midH);
      for (let x = 0; x < w; x++) {
        out[y * w + x] = src[sy * sw + from(x, sw, grow, midW)];
      }
    }
    return out;
  }

  /** `GlowCache.tile` (Glow.kt:347-357): the glow around one grid tile. */
  static tile(w: number, h: number, src: number, hole: number,
    d: number, g: number): GlowMask | null {
    const key = `tile:${w}:${h}:${src}:${hole}:${d}:${g}`;
    const hit = GlowCache.tiles.get(key);
    if (hit !== undefined) {
      return hit;
    }
    if (w <= 0 || h <= 0) {
      return null;
    }
    // A tile is half the board wide, so its field is ~350k pixels of JS dilate
    // and blur — the single most expensive thing a first press can do (250–500
    // ms on the emulator). It is a bloom: a quarter-linear field, scaled back up
    // by `drawPart`, is visually the same and a sixteenth of the work.
    const s = TILE_MASK_SCALE;
    const wq = Math.max(1, Math.round(w / s));
    const hq = Math.max(1, Math.round(h / s));
    const dq = Math.max(1, Math.round(d / s));
    const gq = Math.max(1, Math.round(g / s));
    const srcq = Math.max(0, Math.round(src / s));
    const holeq = Math.max(0, Math.round(hole / s));
    const r = d + g;
    const rq = dq + gq;
    const n = SIDES * Math.max(srcq + rq, holeq) + CORE_PAD;
    const cov = (wq < n || hq < n)
      ? GlowCache.tileWhole(wq, hq, srcq, holeq, dq, gq)
      : GlowCache.expand(GlowCache.tileWhole(n, n, srcq, holeq, dq, gq),
        n + SIDES * rq, n + SIDES * rq, wq + SIDES * rq, hq + SIDES * rq);
    if (GlowCache.tileKeys.length >= TILE_MASKS) {
      const old: string | undefined = GlowCache.tileKeys.shift();
      if (old !== undefined) {
        GlowCache.tiles.delete(old);
      }
    }
    GlowCache.tileKeys.push(key);
    const pm = GlowCache.image(cov, wq + SIDES * rq, hq + SIDES * rq);
    if (pm === null) {
      return null;
    }
    const made = new GlowMask(pm, -r, -r, s);
    GlowCache.tiles.set(key, made);
    return made;
  }

  /**
   * `GlowCache.glyph` (Glow.kt:359-367): the press halo of one icon.
   *
   * The source is the icon rasterised at `size` inside a box padded by `dilate`,
   * then dilated and blurred out by `grow` — no hole, unlike the ring halo.
   */
  static glyph(g: Glyph, size: number, dilate: number, grow: number): GlowMask | null {
    const key = `glow:${g.name}:${size}:${dilate}:${grow}`;
    const hit = GlowCache.glyphs.get(key);
    if (hit !== undefined) {
      return hit;
    }
    if (size <= 0) {
      return null;
    }
    const p = size + SIDES * dilate;
    const c = p / SIDES;
    const src = GlowCache.raster(p, p, (canvas, pen) => {
      const brush = new drawing.Brush();
      brush.setColor(Ink.WHITE);
      brush.setAntiAlias(true);
      drawGlyph(canvas, brush, pen, g, c, c, size, 1.0);
    });
    if (src === null) {
      return null;
    }
    const out = GlowMath.glow(GlowMath.dilate(src, p, p, dilate), p, p, grow, 0);
    const w = p + SIDES * grow;
    const mask = GlowCache.image(out, w, w);
    if (mask === null) {
      return null;
    }
    const made = new GlowMask(mask, -Math.floor(w / SIDES), -Math.floor(w / SIDES));
    GlowCache.glyphs.set(key, made);
    return made;
  }
}

/** Glow.kt:388: one tile's glow: the tile box, its inset and hole, and its level. */
export class TileGlowAt {
  readonly tile: Edges;
  readonly src: number;
  readonly hole: number;
  readonly level: number;

  constructor(tile: Edges, src: number, hole: number, level: number) {
    this.tile = tile;
    this.src = src;
    this.hole = hole;
    this.level = level;
  }
}

/** `tileGlowReach(s)`: how far a tile glow bleeds past its box — Glow.kt:390. */
export function tileGlowReach(s: Scale): number {
  return px(s.board.tileGlowDilate, s.stdPpu) + px(s.board.tileGlow, s.stdPpu);
}

/** `tileGlowOf` (Glow.kt:392-395): a box tile glows inside its inset ring. */
export function tileGlowOf(tile: Edges, box: boolean, level: number, s: Scale): TileGlowAt {
  if (!box) {
    return new TileGlowAt(tile, 0, 0, level);
  }
  return new TileGlowAt(tile,
    px(Tok.boxInset - Tok.boxLine / 2, s.stdPpu),
    px(Tok.boxInset + Tok.boxLine / 2, s.stdPpu), level);
}

/** `letterGlowOf` (Glow.kt:397): a letter tile glows inside its border. */
export function letterGlowOf(tile: Edges, border: number, level: number): TileGlowAt {
  return new TileGlowAt(tile, 0, border, level);
}

/**
 * `paintTileGlow` (Glow.kt:399-420): the glow mask around one tile, with every
 * neighbouring art tile cut out so the bloom never washes a cover.
 */
export function paintTileGlow(canvas: drawing.Canvas, g: TileGlowAt, holes: Edges[], s: Scale): void {
  const t = g.tile;
  const a = s.board.tileGlowAlpha * g.level;
  if (t.w <= 0 || t.h <= 0 || a <= 0) {
    return;
  }
  const r = tileGlowReach(s);
  const mask = GlowCache.tile(t.w, t.h, g.src, g.hole,
    px(s.board.tileGlowDilate, s.stdPpu), px(s.board.tileGlow, s.stdPpu));
  if (mask === null) {
    return;
  }
  const box = new Edges(t.x0 - r, t.y0 - r, t.x1 + r, t.y1 + r);
  const cut: Edges[] = [];
  for (let i = 0; i < holes.length; i++) {
    const e = holes[i].and(box);
    if (e.w > 0 && e.h > 0) {
      cut.push(e);
    }
  }
  // Glow.kt:407-419: split the box into horizontal bands at every hole edge, and
  // in each band draw only the x ranges no hole covers.
  const ys: number[] = [box.y0, box.y1];
  for (let i = 0; i < cut.length; i++) {
    ys.push(cut[i].y0);
    ys.push(cut[i].y1);
  }
  ys.sort((a1: number, b1: number) => a1 - b1);
  const at = [t.x0 + mask.x, t.y0 + mask.y];
  const alpha = Math.min(1.0, a);
  // One layer for the whole bloom, not one per slice: every slice shares the
  // level, and a `saveLayer` per band was the other half of the press's cost
  // (a tile with seven neighbours split into a dozen bands).
  const layer: common2D.Rect = {
    left: box.x0, top: box.y0, right: box.x1, bottom: box.y1,
  };
  const brush = new drawing.Brush();
  brush.setColor(Ink.WHITE);
  brush.setAlpha(alpha255(alpha));
  canvas.saveLayer(layer, brush);
  for (let i = 0; i + 1 < ys.length; i++) {
    const y0 = ys[i];
    const y1 = ys[i + 1];
    if (y1 <= y0) {
      continue;
    }
    let x = box.x0;
    const band: Edges[] = [];
    for (let q = 0; q < cut.length; q++) {
      if (cut[q].y0 <= y0 && cut[q].y1 >= y1) {
        band.push(cut[q]);
      }
    }
    band.sort((a1: Edges, b1: Edges) => a1.x0 - b1.x0);
    for (let q = 0; q < band.length; q++) {
      if (x < band[q].x0) {
        drawPart(canvas, mask, at[0], at[1], x, y0, band[q].x0, y1);
      }
      x = Math.max(x, band[q].x1);
    }
    if (x < box.x1) {
      drawPart(canvas, mask, at[0], at[1], x, y0, box.x1, y1);
    }
  }
  canvas.restore();
}

/** One clipped slice of a tile glow image, in the mask's own scale. */
function drawPart(canvas: drawing.Canvas, mask: GlowMask, x: number, y: number,
  x0: number, y0: number, x1: number, y1: number): void {
  const s = mask.scale;
  const box: common2D.Rect = {
    left: x0 / s, top: y0 / s, right: x1 / s, bottom: y1 / s,
  };
  canvas.save();
  if (s !== 1) {
    canvas.scale(s, s);
  }
  canvas.clipRect(box);
  canvas.drawImage(mask.image, x / s, y / s);
  canvas.restore();
}

/** Draws a halo mask centred on (cx, cy), as Glow.kt's `centered`. */
function drawCentered(canvas: drawing.Canvas, m: GlowMask, cx: number, cy: number, alpha: number): void {
  if (alpha > 0) {
    drawImageAlpha(canvas, m.image, cx + m.x, cy + m.y, Math.min(1.0, alpha));
  }
}

/**
 * Draws a bitmap at (x, y) with `alpha`.
 *
 * ArkGraphics2D's `drawImage` takes no paint, so an attached brush does not
 * fade the bitmap — the alpha rides on a layer instead, which is what
 * Compose's `drawImage(alpha=)` does to the image as a unit
 * (NpBackdrop.ets:256-263 layers for the same reason).
 */
let alphaBrushRef: drawing.Brush | null = null;
let alphaRectRef: common2D.Rect | null = null;
const drawDimCache: Map<image.PixelMap, number[]> = new Map<image.PixelMap, number[]>();

function imageDims(pm: image.PixelMap): number[] {
  let d = drawDimCache.get(pm);
  if (d === undefined) {
    const size = pm.getImageInfoSync().size;
    d = [size.width, size.height];
    if (drawDimCache.size > 128) {
      drawDimCache.clear();
    }
    drawDimCache.set(pm, d);
  }
  return d;
}

function drawImageAlpha(canvas: drawing.Canvas, pm: image.PixelMap, x: number, y: number, alpha: number,
  box?: common2D.Rect): void {
  if (alpha <= 0) {
    return;
  }
  // 不透明（封面、光晕停稳时）直接贴图，省掉一次 saveLayer 离屏合成。
  if (alpha >= 0.996 && box === undefined) {
    canvas.drawImage(pm, x, y);
    return;
  }
  let layer: common2D.Rect;
  if (box !== undefined) {
    layer = box;
  } else {
    const size = imageDims(pm);
    if (alphaRectRef === null) {
      alphaRectRef = { left: 0, top: 0, right: 0, bottom: 0 };
    }
    alphaRectRef.left = x;
    alphaRectRef.top = y;
    alphaRectRef.right = x + size[0];
    alphaRectRef.bottom = y + size[1];
    layer = alphaRectRef;
  }
  if (alphaBrushRef === null) {
    alphaBrushRef = new drawing.Brush();
    alphaBrushRef.setColor(Ink.WHITE);
  }
  alphaBrushRef.setAlpha(alpha255(Math.min(1.0, alpha)));
  canvas.saveLayer(layer, alphaBrushRef);
  canvas.drawImage(pm, x, y);
  canvas.restore();
}

/**
 * Glow.kt's `ringPress`: the press halo and the inner disc under a ring.
 *
 * The halo is an offscreen mask; the inner disc is an ordinary ring drawn at
 * `Tok.vol_discAlpha`. Both scale with `lit`, which is what makes a press fade
 * in and out.
 */
let tileBrushRef: drawing.Brush | null = null;

/**
 * `Ink.tile` for the cover gaps. The original fills a missing cover with
 * `drawRect(Ink.tile, ...)` — its own paint, not the page's white ink — so the
 * placeholder is `#202020` on a dark board, not white.
 */
function tileBrush(): drawing.Brush {
  if (tileBrushRef === null) {
    tileBrushRef = new drawing.Brush();
    tileBrushRef.setColor(Ink.TILE);
  }
  return tileBrushRef;
}

export function ringPress(canvas: drawing.Canvas, inks: Inks, d: number, stroke: number, cx: number, cy: number,
  lit: number, a: number = 1.0, halo: number = ringHalo(d), spread: number = 0, haloA: number = 1.0): void {
  if (lit <= 0 || d <= 0) {
    return;
  }
  const mask = GlowCache.halo(d, stroke, halo, spread);
  if (mask !== null) {
    drawCentered(canvas, mask, cx, cy, lit * haloA * a);
  }
  const inner = d - SIDES * stroke;
  if (inner > 0) {
    drawRing(canvas, inks.pen, cx, cy, inner, inner / SIDES, lit * Tok.vol_discAlpha * a);
  }
}

/**
 * Glow.kt's `glyphPress`: the press halo under one icon.
 *
 * `px(Tok.pressGlowDilate, ppu)` and `px(Tok.pressGlow, ppu)` are the mask's
 * dilate and blur, exactly as the ring's are for `ringPress`.
 */
export function glyphPress(canvas: drawing.Canvas, g: Glyph, size: number, cx: number, cy: number,
  lit: number, ppu: number, a: number = 1.0): void {
  if (lit <= 0 || size <= 0) {
    return;
  }
  const mask = GlowCache.glyph(g, size, px(Tok.pressGlowDilate, ppu), px(Tok.pressGlow, ppu));
  if (mask !== null) {
    drawCentered(canvas, mask, cx, cy, lit * Tok.pressGlowAlpha * a);
  }
}

// ------------------------------------------------------------- page parts

/** `glyphOf(name)`: the icon a ring shows for its state name. */
function glyphOf(name: string): Glyph {
  switch (name) {
    case NowPlayingModel.SHUFFLE:
      return Glyphs.shuffle;
    case NowPlayingModel.HEART:
      return Glyphs.heart;
    case NowPlayingModel.PLAY:
      return Glyphs.play;
    case NowPlayingModel.PAUSE:
      return Glyphs.pause;
    default:
      return Glyphs.repeat;
  }
}

/** Clips to a rectangle, runs `body`, and restores. */
function clipRect(canvas: drawing.Canvas, x0: number, y0: number, x1: number, y1: number,
  body: () => void): void {
  const r: common2D.Rect = { left: x0, top: y0, right: x1, bottom: y1 };
  canvas.save();
  canvas.clipRect(r, drawing.ClipOp.INTERSECT, true);
  body();
  canvas.restore();
}

/** `npBackRing`: the back ring and its chevron. */
export function npBackRing(canvas: drawing.Canvas, inks: Inks, g: NpLayout, l: NpBackLook,
  alpha: number, originClip: boolean = true): void {
  const a = f((l.hidden ? Tok.alpha_mid : Tok.alpha_full) * alpha);
  if (a <= 0) {
    return;
  }
  const d = g.backSize;
  const stroke = l.hidden ? g.backStrokeIdle : g.backStroke;
  const draw = (): void => {
    ringPress(canvas, inks, g.backSize, stroke, g.backCx, g.backCy, l.press, alpha);
    drawRing(canvas, inks.pen, g.backCx, g.backCy, d, stroke, a);
    drawGlyph(canvas, inks.brush, inks.pen, Glyphs.back, g.backCx, g.backCy, g.backGlyph, a);
  };
  if (originClip) {
    clipRect(canvas, 0, 0, g.backClip.x1, g.backClip.y1, draw);
  } else {
    draw();
  }
}

/** `npTop`: the "from" label, artist and album. */
export function npTop(canvas: drawing.Canvas, inks: Inks, g: NpLayout, ink: NpInk, variant: boolean,
  alpha: number, height: number): void {
  const c = g.textClip;
  const x = penPx(g.textX64);
  // The brush needs its colour set, not just its alpha: `drawWord` attaches
  // whatever the brush carries, and an unset colour paints the text in the
  // background's own colour, which reads as "the track has no title at all".
  inks.brush.setColor(Ink.WHITE);
  clipRect(canvas, c.x0, 0, c.x1, height, () => {
    if (variant) {
      const fr = npFromRole(g);
      inks.brush.setAlpha(alpha255(fr.alpha * alpha));
      drawWord(canvas, inks.brush, ink.from, x, g.fromY);
    }
    inks.brush.setAlpha(alpha255(Roles.npViewArtist.alpha * alpha));
    drawWord(canvas, inks.brush, ink.artist, x, g.artistY);
    inks.brush.setAlpha(alpha255(Roles.npViewAlbum.alpha * alpha));
    drawWord(canvas, inks.brush, ink.album, x, g.albumY);
  });
}

/**
 * `npArt`: the cover, or the bluetooth glyph when a phone variant has no art.
 *
 * `covers` is non-empty while the track slides: each entry is one cover at a
 * horizontal offset, and only the one flagged `shown` has a bitmap — the others
 * draw the tile placeholder, which is what makes the incoming cover appear to
 * slide in from the side.
 */
export function npArt(canvas: drawing.Canvas, inks: Inks, g: NpLayout, art: ArtImage | null,
  variant: boolean, alpha: number, fade: number, covers: NpCover[] = [],
  artOf: ((track: number | null) => ArtImage | null) | null = null): void {
  if (alpha <= 0) {
    return;
  }
  const side = g.artSide;
  if (variant && art === null) {
    drawGlyph(canvas, inks.brush, inks.pen, Glyphs.bluetooth, g.artX + side / HALF, g.artY + side / HALF,
      g.btGlyph, alpha);
    return;
  }
  if (covers.length > 0) {
    const full = Math.max(1, px(g.s.w, g.p));
    for (let i = 0; i < covers.length; i++) {
      const c = covers[i];
      // 拖动时邻页封面直接画真实封面（已按 artSide 预解码），不再先出灰块；
      // 还没解码完才回退到 tile 占位。
      let img: ArtImage | null = artOf !== null && c.track !== null ? artOf(c.track) : null;
      if (img === null && c.shown) {
        img = art;
      }
      const imgMap = img === null ? null : img.pixelMap();
      // 卡片跟手位移的同时做一点景深缩放和倾斜：离中心越远缩得越多，
      // 进中心时回到 1:1 大小，像卡片被推上来而不是硬切图层。
      const t = Math.min(1, Math.abs(c.dx) / full);
      const scl = 1 - 0.09 * t;
      const rot = (c.dx > 0 ? 4.0 : (c.dx < 0 ? -4.0 : 0.0)) * t;
      const half = side / HALF;
      canvas.save();
      canvas.translate(g.artX + half + c.dx, g.artY + half);
      if (rot !== 0.0) {
        canvas.rotate(rot, 0, 0);
      }
      if (scl !== 1.0) {
        canvas.scale(scl, scl);
      }
      if (img !== null && img.width === side && imgMap !== null) {
        drawImageAlpha(canvas, imgMap, -half, -half, alpha);
      } else {
        const tile = tileBrush();
        tile.setAlpha(alpha255(alpha));
        canvas.save();
        canvas.attachBrush(tile);
        canvas.drawRect(-half, -half, half, half);
        canvas.detachBrush();
        canvas.restore();
      }
      canvas.restore();
    }
    return;
  }
  const map = art === null ? null : art.pixelMap();
  if (art !== null && art.width === side && map !== null) {
    if (fade < 1) {
      const tile = tileBrush();
      tile.setAlpha(alpha255(alpha));
      canvas.save();
      canvas.attachBrush(tile);
      canvas.drawRect(g.artX, g.artY, g.artX + side, g.artY + side);
      canvas.detachBrush();
      canvas.restore();
    }
    if (fade > 0) {
      drawImageAlpha(canvas, map, g.artX, g.artY, alpha * fade);
    }
  } else {
    const tile = tileBrush();
    tile.setAlpha(alpha255(alpha));
    canvas.save();
    canvas.attachBrush(tile);
    canvas.drawRect(g.artX, g.artY, g.artX + side, g.artY + side);
    canvas.detachBrush();
    canvas.restore();
  }
}

/** `npMark`: the microphone mark on the cover's corner. */
export function npMark(canvas: drawing.Canvas, inks: Inks, g: NpLayout, l: NpMarkLook, alpha: number): void {
  if (!l.shown) {
    return;
  }
  const a = f(Tok.alpha_mid * alpha);
  if (a <= 0) {
    return;
  }
  const s = g.ringD;
  const stroke = g.ringStroke;
  drawRing(canvas, inks.pen, g.markX, g.markY, s, stroke, a, l.press);
  const mic = Math.trunc(s) / HALF;
  drawGlyph(canvas, inks.brush, inks.pen, Glyphs.micHead, g.markX, g.markY, mic, a, l.press);
  drawGlyph(canvas, inks.brush, inks.pen, Glyphs.micBase, g.markX, g.markY, mic, a, l.press);
}

/** `npTimeBand`: the progress bar and the elapsed / remaining times. */
export function npTimeBand(canvas: drawing.Canvas, inks: Inks, accent: drawing.Brush, g: NpLayout,
  t: NpTimeInk, durationMs: number, alpha: number): void {
  if (!t.t.shown) {
    return;
  }
  const b = g.bar;
  inks.brush.setAlpha(alpha255(f(Tok.npBarTrack * alpha)));
  canvas.save();
  canvas.attachBrush(inks.brush);
  canvas.drawRect(b.x0, b.y0, b.x1, b.y1);
  canvas.detachBrush();
  canvas.restore();
  if (t.t.fill > 0) {
    accent.setAlpha(alpha255(alpha));
    canvas.save();
    canvas.attachBrush(accent);
    canvas.drawRect(b.x0, b.y0, b.x0 + t.t.fill, b.y1);
    canvas.detachBrush();
    canvas.restore();
  }
  const r = npTimeRole(g);
  const ta = r.alpha * alpha;
  const x = penPx(g.timeX64);
  inks.brush.setAlpha(alpha255(ta));
  drawWord(canvas, inks.brush, t.left, x, g.timeBase);
  const right = t.right;
  if (right === null) {
    return;
  }
  const px = penPx(timeRight64(g, t.left.width, right.width, durationMs));
  drawWord(canvas, inks.brush, right, px, g.timeBase);
}

/** One-shot probe: what the title word actually measures, and where it lands. */
let npTitleProbed: boolean = false;

/** `npTitle`: the title and the next lines under it. */
export function npTitle(canvas: drawing.Canvas, inks: Inks, g: NpLayout, ink: NpInk, variant: boolean,
  alpha: number, height: number): void {
  const a = f(Roles.npViewTitle.alpha * alpha);
  const c = g.textClip;
  if (!npTitleProbed) {
    npTitleProbed = true;
    hilog.info(0x0F0E, 'FuneNp', 'title dbg: text=[%{public}s] w=%{public}d runs=%{public}d x=%{public}d y=%{public}d '
      + 'alpha=%{public}f clip=[%{public}d,%{public}d]', ink.title.text, ink.title.width, ink.title.runs.length,
      penPx(g.textX64), g.titleY, a, c.x0, c.x1);
  }
  // Same reason as npTop: colour, then alpha.
  inks.brush.setColor(Ink.WHITE);
  clipRect(canvas, c.x0, 0, c.x1, height, () => {
    const x = penPx(g.textX64);
    inks.brush.setAlpha(alpha255(a));
    drawWord(canvas, inks.brush, ink.title, x, g.titleY);
    const nr = npNextRole(g, variant);
    const na = nr.alpha * alpha;
    const nx = penPx(g.nextX64);
    inks.brush.setAlpha(alpha255(na));
    for (let i = 0; i < ink.next.length; i++) {
      drawWord(canvas, inks.brush, ink.next[i], nx, g.nextBase(i));
    }
  });
}

/** `npRings`: the three control rings along the bottom. */
export function npRings(canvas: drawing.Canvas, inks: Inks, g: NpLayout, l: NpRingsLook, alpha: number): void {
  const d = g.ringD;
  const cy = g.ringCy;
  for (let i = 0; i < l.rings.length; i++) {
    const r = l.rings[i];
    const cx = g.ringCx(i);
    const stroke = r.focused ? g.ringStrokeFocused : g.ringStroke;
    const ringA = f(r.idle * alpha);
    const ga = f((r.lit ? Tok.alpha_full : Tok.alpha_mid) * ringA);
    ringPress(canvas, inks, g.ringD, stroke, cx, cy, r.press, alpha);
    if (r.glyph === NowPlayingModel.REPEAT_ONE) {
      drawArc(canvas, inks.pen, cx, cy, d, stroke, Tok.ringArcStart, Tok.npRepeatOneSweep, ringA);
      const ang = Tok.npRepeatOneAt * Math.PI / HALF_TURN;
      const rr = f(Tok.npRepeatOneR * g.p);
      const ox = cx + Math.round(rr * Math.sin(ang));
      const oy = cy - Math.round(rr * Math.cos(ang));
      drawGlyph(canvas, inks.brush, inks.pen, Glyphs.one, ox, oy, g.repeatOne, ga);
    } else {
      drawRing(canvas, inks.pen, cx, cy, d, stroke, ringA);
    }
    const gs = Math.trunc(d) / HALF;
    drawGlyph(canvas, inks.brush, inks.pen, glyphOf(r.glyph), cx, cy, gs, ga);
  }
}

/** `npParts`: every part the mask names, in the order the original draws them. */
export function npParts(canvas: drawing.Canvas, inks: Inks, accent: drawing.Brush, g: NpLayout,
  fr: NpFrame, ink: NpInk, time: NpTimeInk, art: ArtImage | null, variant: boolean,
  parts: number = NP_PARTS, artOf: ((track: number | null) => ArtImage | null) | null = null): void {
  const height = g.s.heightPx;
  if ((parts & (1 << NpPart.Back)) !== 0) {
    npBackRing(canvas, inks, g, fr.back, 1.0);
  }
  if ((parts & (1 << NpPart.Top)) !== 0) {
    npTop(canvas, inks, g, ink, variant, 1.0, height);
  }
  if ((parts & (1 << NpPart.Art)) !== 0) {
    npArt(canvas, inks, g, art, variant, 1.0, fr.art, fr.text.covers, artOf);
  }
  if ((parts & (1 << NpPart.Mark)) !== 0) {
    npMark(canvas, inks, g, fr.mark, 1.0);
  }
  if ((parts & (1 << NpPart.Times)) !== 0) {
    npTimeBand(canvas, inks, accent, g, time, fr.text.shown.durationMs, 1.0);
  }
  if ((parts & (1 << NpPart.Title)) !== 0) {
    npTitle(canvas, inks, g, ink, variant, 1.0, height);
  }
  if ((parts & (1 << NpPart.Rings)) !== 0) {
    npRings(canvas, inks, g, fr.rings, 1.0);
  }
}

/** `npPage`: the whole page. */
export function npPage(canvas: drawing.Canvas, inks: Inks, accent: drawing.Brush, g: NpLayout,
  fr: NpFrame, ink: NpInk, time: NpTimeInk, art: ArtImage | null, variant: boolean): void {
  npParts(canvas, inks, accent, g, fr, ink, time, art, variant, NP_PARTS);
}
