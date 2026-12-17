import { Metrics } from '../../gen/Metrics';
import { Grapheme } from './Grapheme';

/**
 * One shaped cluster: the glyph HarfBuzz produces for a run of code points.
 *
 * A cluster normally covers one code point, but a ligature covers several and
 * advances by the ligature glyph's own width rather than by the sum of its
 * parts. `first` and `last` are the inclusive logical code-point indices.
 */
export class Cluster {
  readonly first: number;
  readonly last: number;
  /** The cluster's final `x_advance`, in font units. */
  readonly advance: number;
  /** Ink box `[xMin, yMin, xMax, yMax]` in font units, or null when empty. */
  readonly ink: number[] | null;
  /** What pair kerning keys on: the cluster's code point, or the ligature's. */
  readonly kernCp: number;
  /** The `x_offset` HarfBuzz draws the glyph at, in font units. */
  readonly xOffset: number;
  /** The glyph id the cluster rasterises, so a run can be drawn glyph by glyph. */
  readonly gid: number;

  constructor(first: number, last: number, advance: number, ink: number[] | null, kernCp: number, xOffset: number,
    gid: number = 0) {
    this.first = first;
    this.last = last;
    this.advance = advance;
    this.ink = ink;
    this.kernCp = kernCp;
    this.xOffset = xOffset;
    this.gid = gid;
  }

  /** A copy with kerning folded in, as `layout` produces. */
  kerned(advance: number, xOffset: number): Cluster {
    return new Cluster(this.first, this.last, advance, this.ink, this.kernCp, xOffset, this.gid);
  }
}

/**
 * One glyph a run draws, in visual order, with the data the saver's collision
 * engine needs: glyph id, pen x, the logical UTF-16 span it covers and its ink
 * box in pixels. Mirrors the (gid, pen, ink, char) tuple the Kotlin
 * `SaverText.compose` folds into each `G`.
 */
export class PlacedGlyph {
  readonly gid: number;
  /** Pen x in pixels from the run's left edge. */
  readonly x: number;
  /** First UTF-16 index (inclusive) of the cluster this glyph rasterises. */
  readonly first: number;
  /** Last UTF-16 index (exclusive) of the cluster this glyph rasterises. */
  readonly last: number;
  /** Ink box `[left, top, right, bottom]` in pixels, relative to the run origin, or null when empty. */
  readonly ink: number[] | null;

  constructor(gid: number, x: number, first: number, last: number, ink: number[] | null) {
    this.gid = gid;
    this.x = x;
    this.first = first;
    this.last = last;
    this.ink = ink;
  }
}

/**
 * A font face the text engine can measure and ink.
 *
 * Android's `Paint` resolves a `Typeface` and a `textSize`; every measurement
 * below is expressed as `fontUnits * size / upem`. `GlyphRun` is the equivalent
 * here: a font file index plus a pixel size, with the two capabilities Words.kt
 * takes from Paint — a run advance and an ink box — computed from the hmtx,
 * ink and kerning tables in `Metrics`.
 */
export class GlyphRun {
  readonly file: number;
  readonly size: number;
  readonly upem: number;
  /** letterSpacing in em, i.e. Android's `Paint.letterSpacing`. */
  readonly track: number;

  constructor(file: number, size: number, track: number) {
    this.file = file;
    this.size = size;
    this.upem = Metrics.UPEM[file];
    this.track = track;
  }

  /** A copy with letterSpacing cleared, as `flatOf` makes in Words.kt. */
  flat(): GlyphRun {
    return new GlyphRun(this.file, this.size, 0);
  }

  /** A copy at another size, as `hanPaint` makes in Words.kt. */
  sized(size: number): GlyphRun {
    return new GlyphRun(this.file, size, this.track);
  }

  /** A copy at another size with letterSpacing rescaled, as `hanPaint` does. */
  resized(size: number): GlyphRun {
    return new GlyphRun(this.file, size, this.track * this.size / size);
  }

  private units(): number {
    return this.size / this.upem;
  }

  /** The advance of `cp` alone, in pixels. */
  advOf(cp: number): number {
    return Metrics.advance(this.file, cp) * this.units();
  }

  /**
   * The order HarfBuzz applies GSUB and GPOS in, as `[cp, logicalIndex]` pairs.
   *
   * For a left-to-right run this is simply the code points in order. For a
   * right-to-left run HarfBuzz reverses the buffer by *grapheme cluster*, not
   * by code point, so a combining mark stays behind the base it attaches to:
   * `か゚` still presents `か` then `゚` even though the logical order is
   * reversed. Verified against HarfBuzz for every mark in the bundled fonts.
   */
  private visualOf(cps: number[], rtl: boolean): number[][] {
    const n = cps.length;
    if (!rtl) {
      const out: number[][] = [];
      for (let i = 0; i < n; i++) {
        out.push([cps[i], i]);
      }
      return out;
    }
    // Group into grapheme clusters, then reverse the groups but not their
    // contents.
    let text = '';
    for (let i = 0; i < n; i++) {
      text += String.fromCodePoint(cps[i]);
    }
    const bounds = new Grapheme(text).all();
    const out: number[][] = [];
    for (let b = bounds.length - 2; b >= 0; b--) {
      let lo = 0;
      for (let q = 0; q < bounds[b]; q++) {
        lo += charCount(text, q);
      }
      let hi = lo;
      for (let q = bounds[b]; q < bounds[b + 1]; q++) {
        hi += charCount(text, q);
      }
      for (let i = lo; i < hi; i++) {
        out.push([cps[i], i]);
      }
    }
    return out;
  }

  /**
   * The code points of `visual` alone, as `Metrics.ligature` expects them.
   */
  private codesOf(visual: number[][]): number[] {
    const out: number[] = [];
    for (let i = 0; i < visual.length; i++) {
      out.push(visual[i][0]);
    }
    return out;
  }

  /**
   * Splits `cps` into shaped clusters, in logical order.
   *
   * Android shapes text with HarfBuzz, which merges some sequences into one
   * glyph: `f` `i` becomes a single fi glyph and advances by that glyph's width,
   * not the sum of the two.
   *
   * `rtl` selects right-to-left shaping. Ligature rules are matched against the
   * visual order, so `fifi` in an RTL run merges its middle pair and leaves `i`
   * and `f` on the outside — not the outer pairs, as reading it logically would
   * give. The scan therefore walks visual order and records where each cluster
   * lies logically.
   */
  clustersOf(cps: number[], rtl: boolean = false): Cluster[] {
    const out = this.scan(cps, rtl);
    out.sort((a: Cluster, b: Cluster): number => a.first - b.first);
    return out;
  }

  /**
   * The shaped clusters of `cps`, in the visual order HarfBuzz lays them out.
   *
   * `clustersOf` sorts the same records by logical index; this keeps the scan
   * order, which is what `layout` needs — reversing a logically sorted list is
   * not the same thing, because an RTL run reverses by grapheme cluster and a
   * mark therefore stays behind its base.
   */
  private scan(cps: number[], rtl: boolean): Cluster[] {
    const n = cps.length;
    const visual = this.visualOf(cps, rtl);
    const codes = this.codesOf(visual);
    const out: Cluster[] = [];
    let pos = 0;
    while (pos < n) {
      const lig = Metrics.ligature(this.file, codes, pos);
      const len = lig !== null ? lig[0] : 1;
      // A ligature's logical span is the hull of its parts' logical indices.
      let lo = n;
      let hi = -1;
      for (let k = pos; k < pos + len; k++) {
        const at = visual[k][1];
        if (at < lo) {
          lo = at;
        }
        if (at > hi) {
          hi = at;
        }
      }
      if (lig !== null) {
        const empty = lig[2] >= lig[4] || lig[3] >= lig[5];
        const ink = empty ? null : [lig[2], lig[3], lig[4], lig[5]];
        out.push(new Cluster(lo, hi, lig[1], ink, lig[6], 0, lig[7]));
      } else {
        const cp = visual[pos][0];
        out.push(new Cluster(lo, hi, Metrics.advance(this.file, cp), Metrics.ink(this.file, cp), cp, 0,
          Metrics.gid(this.file, cp)));
      }
      pos += len;
    }
    return out;
  }

  /**
   * Lays `cps` out in visual order, with pair kerning already folded in.
   *
   * HarfBuzz measures from the left edge by summing advances, so a pair's
   * adjustment lands on the glyphs it names. `Metrics.kern` reports it split the
   * way HarfBuzz does: GPOS PairPos puts the whole value on the first glyph of
   * the pair, while a legacy `kern` table's value is halved across the two and
   * the second glyph's share is also applied as an `x_offset` — which moves its
   * ink box without moving where the next glyph starts. That is why `affair`
   * shows `ff` at 608 (630 - 22) and the `a` after it at its full 559.
   */
  private layout(cps: number[], rtl: boolean): Cluster[] {
    const scanned = this.scan(cps, rtl);
    const m = scanned.length;
    const out: Cluster[] = [];
    for (let i = 0; i < m; i++) {
      const c = scanned[i];
      let adv = c.advance;
      let off = 0;
      if (i + 1 < m) {
        adv += Metrics.kern(this.file, c.kernCp, scanned[i + 1].kernCp)[0];
      }
      if (i > 0) {
        const k = Metrics.kern(this.file, scanned[i - 1].kernCp, c.kernCp);
        adv += k[1];
        off = k[2];
      }
      out.push(c.kerned(adv, off));
    }
    return out;
  }

  /**
   * The visual-order layout of `text[start, end)`, for the drawing layer.
   *
   * Same clusters `advance` and `inkOf` measure, with the pen position each one
   * starts at already accumulated — kerning, `x_offset` and letterSpacing
   * included — so a run can be rasterised glyph by glyph exactly where the
   * engine says it sits, rather than wherever a system shaper would put it.
   *
   * Each entry is `[gid, x]` with `x` in pixels from the run's left edge.
   */
  placed(text: string, start: number, end: number, rtl: boolean): number[][] {
    const cps = codePointsOf(text, start, end);
    if (cps.length === 0) {
      return [];
    }
    const k = this.units();
    const extra = this.track * this.size;
    const v = this.layout(cps, rtl);
    const m = v.length;
    const out: number[][] = [];
    let pen = 0;
    for (let i = 0; i < m; i++) {
      const c = v[i];
      out.push([c.gid, pen + c.xOffset * k]);
      pen += c.advance * k;
      if (i < m - 1) {
        pen += extra;
      }
    }
    return out;
  }

  /**
   * The visual-order glyphs of `text[start, end)` with ink boxes and logical
   * UTF-16 spans, as `placed` but carrying the per-glyph geometry the saver
   * needs to cut copies at character boundaries and test glyph-level overlap.
   */
  placedGlyphs(text: string, start: number, end: number, rtl: boolean): PlacedGlyph[] {
    const cps = codePointsOf(text, start, end);
    if (cps.length === 0) {
      return [];
    }
    const k = this.units();
    const extra = this.track * this.size;
    const v = this.layout(cps, rtl);
    const m = v.length;
    const out: PlacedGlyph[] = [];
    let pen = 0;
    for (let i = 0; i < m; i++) {
      const c = v[i];
      const at = pen + c.xOffset * k;
      let ink: number[] | null = null;
      if (c.ink !== null) {
        ink = [at + c.ink[0] * k, -c.ink[3] * k, at + c.ink[2] * k, -c.ink[1] * k];
      }
      const first = start + utf16Len(cps, c.first);
      const last = start + utf16Len(cps, c.last + 1);
      out.push(new PlacedGlyph(c.gid, at, first, last, ink));
      pen += c.advance * k;
      if (i < m - 1) {
        pen += extra;
      }
    }
    return out;
  }

  /**
   * The advance of `text[start, end)` in pixels, matching Android's
   * `getRunAdvance(t, start, end, start, end, rtl, end)`.
   *
   * Clusters are walked in visual order so kerning pairs resolve the same way
   * they do when the string is drawn. `track` adds letterSpacing after every
   * cluster but the last, which is how Android applies it.
   */
  advance(text: string, start: number, end: number, rtl: boolean): number {
    const cps = codePointsOf(text, start, end);
    if (cps.length === 0) {
      return 0;
    }
    const k = this.units();
    const extra = this.track * this.size;
    const v = this.layout(cps, rtl);
    const m = v.length;
    let w = 0;
    for (let i = 0; i < m; i++) {
      w += v[i].advance * k;
      if (i < m - 1) {
        w += extra;
      }
    }
    return w;
  }

  /** The advance of a whole string. */
  measure(text: string): number {
    return this.advance(text, 0, text.length, false);
  }

  /**
   * The ink box of one code point, in pixels relative to the pen origin on the
   * baseline: [left, top, right, bottom], or null when the glyph draws nothing.
   * Mirrors `inkOf(p, c)` in Words.kt, which returns an empty RectF there.
   */
  inkOfCp(cp: number): number[] | null {
    const b = Metrics.ink(this.file, cp);
    if (b === null) {
      return null;
    }
    const k = this.units();
    return [b[0] * k, -b[3] * k, b[2] * k, -b[1] * k];
  }

  /**
   * The ink box of `text[start, end)`, in pixels relative to the pen origin.
   *
   * Android's `getTextPath` lays the clusters out and `computeBounds` unions
   * their outlines, so this unions each cluster's box at its own pen position.
   * Returns null when nothing in the run draws ink.
   */
  inkOf(text: string, start: number, end: number, rtl: boolean): number[] | null {
    const cps = codePointsOf(text, start, end);
    if (cps.length === 0) {
      return null;
    }
    const k = this.units();
    const extra = this.track * this.size;
    const v = this.layout(cps, rtl);
    const m = v.length;
    let pen = 0;
    let left = 0;
    let top = 0;
    let right = 0;
    let bottom = 0;
    let any = false;
    for (let i = 0; i < m; i++) {
      const c = v[i];
      const b = c.ink;
      if (b !== null) {
        // HarfBuzz draws the glyph at pen + x_offset, so the ink box moves with
        // it while the pen itself does not.
        const at = pen + c.xOffset * k;
        const l = at + b[0] * k;
        const t = -b[3] * k;
        const r = at + b[2] * k;
        const bo = -b[1] * k;
        if (!any) {
          left = l;
          top = t;
          right = r;
          bottom = bo;
          any = true;
        } else {
          if (l < left) {
            left = l;
          }
          if (t < top) {
            top = t;
          }
          if (r > right) {
            right = r;
          }
          if (bo > bottom) {
            bottom = bo;
          }
        }
      }
      pen += c.advance * k;
      if (i < m - 1) {
        pen += extra;
      }
    }
    return any ? [left, top, right, bottom] : null;
  }

  /**
   * The pen offset of `at` within `text[start, end)`, in pixels.
   *
   * `getRunAdvance(t, s, e, s, e, rtl, at)` measures up to a character index:
   * with `rtl` false it is the distance from the run's left edge to the
   * boundary that index names, with `rtl` true the distance from its right
   * edge. Both are needed by `glyphInks`.
   *
   * `at` is a UTF-16 index into `text`, and a ligature spans several of them.
   * HarfBuzz resolves ligatures before measuring, so a boundary that falls
   * inside a ligature resolves to that ligature's near edge: from the left for
   * LTR and from the right for RTL, which is the far edge of the same cluster.
   */
  advanceTo(text: string, start: number, end: number, rtl: boolean, at: number): number {
    const cps = codePointsOf(text, start, end);
    if (cps.length === 0) {
      return 0;
    }
    const k = this.units();
    const extra = this.track * this.size;
    const logical = this.clustersOf(cps, rtl);
    const v = this.layout(cps, rtl);
    const m = v.length;
    // Clusters whose first character lies at or after `at` sit beyond the
    // boundary. A ligature that straddles `at` counts as lying before it,
    // because HarfBuzz resolves the sequence before measuring.
    let n = 0;
    for (let q = 0; q < m; q++) {
      if (start + utf16Len(cps, logical[q].first) >= at) {
        break;
      }
      n = q + 1;
    }
    if (n >= m) {
      // Nothing lies past the boundary, so the whole run is measured.
      return this.advance(text, start, end, rtl);
    }
    // LTR reports the pen of logical cluster `n`, counted from the left edge.
    // RTL reports the distance from the right edge to the left edge of logical
    // cluster `n - 1`, which is the width of every cluster to its right.
    const from = rtl ? m - n : 0;
    const to = rtl ? m - 1 : n - 1;
    let w = 0;
    for (let q = from; q <= to; q++) {
      w += v[q].advance * k;
      // letterSpacing follows every cluster but the run's last.
      if (q < m - 1) {
        w += extra;
      }
    }
    return w;
  }
}

/** UTF-16 code units taken by the first `count` code points of `cps`. */
function utf16Len(cps: number[], count: number): number {
  let n = 0;
  for (let i = 0; i < count; i++) {
    n += cps[i] > 0xFFFF ? 2 : 1;
  }
  return n;
}

/** UTF-16 code units in the code point starting at `i`. */
export function charCount(t: string, i: number): number {
  const c = t.charCodeAt(i);
  return c >= 0xD800 && c <= 0xDBFF && i + 1 < t.length ? 2 : 1;
}

/** The code points of `t[start, end)`, in logical order. */
export function codePointsOf(t: string, start: number, end: number): number[] {
  const out: number[] = [];
  let i = start;
  while (i < end) {
    const n = charCount(t, i);
    if (n === 2) {
      const hi = t.charCodeAt(i);
      const lo = t.charCodeAt(i + 1);
      out.push((hi - 0xD800) * 0x400 + (lo - 0xDC00) + 0x10000);
    } else {
      out.push(t.charCodeAt(i));
    }
    i += n;
  }
  return out;
}
