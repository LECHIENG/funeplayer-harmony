// Text rasterisation for the drawing layer (GPL-3.0-or-later).
//
// Words.kt draws a word with `drawText(r.layout, ...)`, which hands the whole
// fragment to Android's text stack and lets it shape and place every glyph. On
// HarmonyOS the equivalent is `drawing.Canvas.drawTextBlob`, and that would be
// wrong here: the engine already shaped the run — ligatures, RTL reversal,
// kerning, letterSpacing — and verified every pen position against HarfBuzz.
// Handing the fragment to a system shaper would lay it out a second time, and
// any disagreement between the two would show up as text that measures one way
// and draws another.
//
// So this file rasterises glyph by glyph at the positions `GlyphRun.placed`
// reports. `Font.createPathForGlyph` supplies each glyph's outline in font
// units, and the engine scales it by size/upem — the same factor the metrics
// use — which keeps drawing and measuring on one layout.
//
// Why outlines rather than `drawGlyphs`: the outline path goes through the same
// path renderer as the icons, so a run and an icon share anti-aliasing and
// fill rules. `drawGlyphs` would rasterise through the font's own glyph cache,
// which hints and snaps differently from a path fill.

import { drawing } from '@kit.ArkGraphics2D';
import { GlyphRun } from './GlyphRun';
import { Word } from './Words';
import { Bidi, DIRECTION_DEFAULT_LEFT_TO_RIGHT } from './Bidi';

/**
 * The typefaces of the bundled fonts, and the glyph outlines cached from them.
 *
 * A `Font` is built per (file, size) because `createPathForGlyph` returns an
 * outline already scaled to the font's size; asking for the same glyph at
 * another size needs another `Font`. Sizes repeat heavily — a page has a
 * handful of roles — so both are cached.
 */
export class GlyphFaces {
  private static readonly typefaces: (drawing.Typeface | null)[] = [];
  private static readonly fonts = new Map<string, drawing.Font>();
  private static readonly paths = new Map<string, drawing.Path>();
  /** Keys whose glyph the font does not have, so the miss is not repeated. */
  private static readonly missing = new Set<string>();
  /** Probe: how many outlines have been built since the last reset. */
  private static made: number = 0;
  /** Probe: how many `drawPath` calls the frame issued, and for how many words. */
  private static drawn: number = 0;
  private static words: number = 0;

  /** Probe: the outlines built so far — a page's first draw pays for all of them. */
  static built(): number {
    return GlyphFaces.made;
  }

  /** Probe: glyph paths drawn this frame — the canvas commands a frame costs. */
  static glyphDraws(): number {
    return GlyphFaces.drawn;
  }

  /** Probe: words drawn this frame. */
  static wordDraws(): number {
    return GlyphFaces.words;
  }

  static countWord(): void {
    GlyphFaces.words = GlyphFaces.words + 1;
  }

  static countGlyph(): void {
    GlyphFaces.drawn = GlyphFaces.drawn + 1;
  }

  /** Probe: milliseconds the frame spent inside `drawWord`'s `drawPath`. */
  private static drawMs: number = 0;
  /** Probe: where a cold frame's glyph work goes — font lookup vs outline. */
  private static fontMs: number = 0;
  private static outlineMs: number = 0;

  static fontBuildMs(): number {
    return GlyphFaces.fontMs;
  }

  static outlineBuildMs(): number {
    return GlyphFaces.outlineMs;
  }

  static drawnMs(): number {
    return GlyphFaces.drawMs;
  }

  static noteMs(ms: number): void {
    GlyphFaces.drawMs = GlyphFaces.drawMs + ms;
  }

  static resetBuilt(): void {
    GlyphFaces.made = 0;
    GlyphFaces.drawn = 0;
    GlyphFaces.words = 0;
    GlyphFaces.drawMs = 0;
    GlyphFaces.fontMs = 0;
    GlyphFaces.outlineMs = 0;
  }

  /** The bundled font file index -> its path under `resources/rawfile`. */
  private static readonly FILES: string[] = [
    'fonts/selawkl.ttf', 'fonts/selawk.ttf', 'fonts/selawkb.ttf', 'fonts/selawksl.ttf',
    'fonts/notosanshans_demilight.otf', 'fonts/nanumgothic_bold.ttf', 'fonts/notoserifjp.otf',
  ];

  private static typeface(file: number): drawing.Typeface | null {
    if (file < 0 || file >= GlyphFaces.FILES.length) {
      return null;
    }
    let t = GlyphFaces.typefaces[file];
    if (t === undefined) {
      t = drawing.Typeface.makeFromRawFile($rawfile(GlyphFaces.FILES[file]));
      GlyphFaces.typefaces[file] = t;
    }
    return t;
  }

  private static font(file: number, size: number): drawing.Font | null {
    const key = `${file}|${size}`;
    let f = GlyphFaces.fonts.get(key);
    if (f === undefined) {
      const t = GlyphFaces.typeface(file);
      if (t === null) {
        return null;
      }
      f = new drawing.Font();
      f.setTypeface(t);
      f.setSize(size);
      // The engine lays runs out unhinted and un-snapped, so the outline must
      // be the plain scaled outline too.
      f.enableSubpixel(true);
      f.enableLinearMetrics(true);
      f.setHinting(drawing.FontHinting.NONE);
      GlyphFaces.fonts.set(key, f);
    }
    return f;
  }

  /**
   * The outline of `gid` at `size` pixels, or null when the font has no such
   * glyph. The path is in device pixels, so it is drawn at its pen position
   * without further scaling.
   */
  static path(file: number, size: number, gid: number): drawing.Path | null {
    const key = `${file}|${size}|${gid}`;
    let p = GlyphFaces.paths.get(key);
    if (p === undefined) {
      if (GlyphFaces.missing.has(key)) {
        return null;
      }
      const f0 = Date.now();
      const f = GlyphFaces.font(file, size);
      if (f === null) {
        return null;
      }
      GlyphFaces.fontMs = GlyphFaces.fontMs + (Date.now() - f0);
      const g0 = Date.now();
      p = f.createPathForGlyph(gid);
      GlyphFaces.outlineMs = GlyphFaces.outlineMs + (Date.now() - g0);
      if (p === null || p.isEmpty()) {
        // Cache the miss as null so a missing glyph is not looked up every frame.
        GlyphFaces.missing.add(key);
        return null;
      }
      GlyphFaces.made = GlyphFaces.made + 1;
      GlyphFaces.paths.set(key, p);
    }
    return p;
  }

  /** One path per word: every glyph outline placed at its pen offset. */
  private static readonly combinedPaths = new WeakMap<Word, drawing.Path | null>();

  /**
   * The word's outline as a single path in the word's own space, built once.
   *
   * A word is shaped when it is measured, so its glyphs and pen positions are
   * fixed: rebuilding that geometry per frame only re-runs the shaper and pays
   * a `save`/`translate`/`drawPath`/`restore` per glyph. Combining the outlines
   * keeps the same path renderer and fill rule, so the picture is unchanged.
   */
  static combined(w: Word): drawing.Path | null {
    const cached = GlyphFaces.combinedPaths.get(w);
    if (cached !== undefined) {
      return cached;
    }
    const glyphs = wordGlyphs(w);
    const out = new drawing.Path();
    const m = new drawing.Matrix();
    let any: boolean = false;
    for (let i = 0; i < glyphs.length; i++) {
      const g = glyphs[i];
      const p = GlyphFaces.path(g.file, g.size, g.gid);
      if (p === null) {
        continue;
      }
      m.setTranslation(g.x, 0);
      out.addPath(p, m);
      any = true;
    }
    const made: drawing.Path | null = any ? out : null;
    GlyphFaces.combinedPaths.set(w, made);
    return made;
  }
}

/** One glyph to draw: its font file, pixel size, glyph id and pen offset. */
class GlyphAt {
  readonly file: number;
  readonly size: number;
  readonly gid: number;
  readonly x: number;

  constructor(file: number, size: number, gid: number, x: number) {
    this.file = file;
    this.size = size;
    this.gid = gid;
    this.x = x;
  }
}

/** A range of the text with the direction it is laid out in. */
class Piece {
  readonly start: number;
  readonly end: number;
  readonly rtl: boolean;

  constructor(start: number, end: number, rtl: boolean) {
    this.start = start;
    this.end = end;
    this.rtl = rtl;
  }
}

/**
 * The glyphs a word draws, at the pen positions the engine computed.
 *
 * A word is a list of fragments, each already carrying its font file, pixel
 * size, pen offset, baseline shift and direction. The only piece of layout the
 * engine does not hand over is how a fragment whose direction is content-based
 * (`own`) resolves: `word()` keeps such a fragment whole and lets the draw
 * layer apply bidi, exactly as Words.kt does with `TextDirection.ContentOrLtr`.
 */
export function wordGlyphs(w: Word): GlyphAt[] {
  const out: GlyphAt[] = [];
  for (let i = 0; i < w.runs.length; i++) {
    const r = w.runs[i];
    if (r.own) {
      // Content-based direction: resolve the fragment's own levels and walk its
      // runs in visual order, advancing the pen across them.
      const parts = ownPieces(w.text, r.start, r.end);
      let pen = r.x + r.dx;
      for (let q = 0; q < parts.length; q++) {
        const p = parts[q];
        const run = new GlyphRun(r.file, r.size, r.track);
        const placed = run.placed(w.text, p.start, p.end, p.rtl);
        for (let k = 0; k < placed.length; k++) {
          out.push(new GlyphAt(r.file, r.size, placed[k][0], pen + placed[k][1]));
        }
        pen += run.advance(w.text, p.start, p.end, p.rtl);
      }
      continue;
    }
    const run = new GlyphRun(r.file, r.size, r.track);
    const placed = run.placed(w.text, r.start, r.end, r.rtl);
    const base = r.x + r.dx;
    for (let k = 0; k < placed.length; k++) {
      out.push(new GlyphAt(r.file, r.size, placed[k][0], base + placed[k][1]));
    }
  }
  return out;
}

/**
 * The visual-order ranges of `text[start, end)` under content-based direction.
 *
 * Mirrors `visual()` in Words.ets, which is not exported: the levels come from
 * the same `Bidi` port and are reordered the same way.
 */
function ownPieces(text: string, start: number, end: number): Piece[] {
  const sub = text.substring(start, end);
  if (!Bidi.requiresBidi(sub)) {
    return [new Piece(start, end, false)];
  }
  const bidi = new Bidi(text, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  const pieces: Piece[] = [];
  const levels: number[] = [];
  let i = start;
  while (i < end) {
    const level = bidi.getLevelAt(i);
    let j = i + 1;
    while (j < end && bidi.getLevelAt(j) === level) {
      j++;
    }
    pieces.push(new Piece(i, j, (level & 1) === 1));
    levels.push(level);
    i = j;
  }
  const order = Bidi.reorderVisually(levels, 0, levels.length);
  const out: Piece[] = [];
  for (let k = 0; k < order.length; k++) {
    out.push(pieces[order[k]]);
  }
  return out;
}

/**
 * Draws `w` with its baseline at `baseline` and its left edge at `x`.
 *
 * Words.kt's `word()` draws each fragment at
 * `Offset(x + r.x + r.dx, baseline - r.layout.firstBaseline + r.dy)`; the
 * fragment's `dy` is the Han rise and `firstBaseline` is 0 for the single-line
 * layout the engine builds, so the baseline lands where the engine measured it.
 *
 * The glyph outlines are combined into one path per word and cached: a word's
 * shape never changes, so laying the glyphs out again on every frame would pay
 * the shaper and one `drawPath` per glyph for a picture that only moves. One
 * path per word also keeps the canvas command count proportional to words
 * rather than to glyphs, which matters for the display list the compositor
 * replays.
 *
 * The brush is attached for the whole word: `drawPath` paints with whatever
 * brush the canvas currently has attached, so a caller that only sets the
 * brush's colour and alpha would otherwise get the canvas default — which is
 * what made every word render near-black on the device until this was fixed.
 */
export function drawWord(canvas: drawing.Canvas, brush: drawing.Brush, w: Word, x: number, baseline: number): void {
  const p = GlyphFaces.combined(w);
  if (p === null) {
    return;
  }
  GlyphFaces.countWord();
  GlyphFaces.countGlyph();
  // 这里原来对每个词调用两次 Date.now() 做耗时统计；一帧上百个词就是几百次系统
  // 时钟调用，统计值也不是界面必需，直接去掉，只保留计数。
  canvas.save();
  canvas.attachBrush(brush);
  canvas.translate(x, baseline);
  canvas.drawPath(p);
  canvas.detachBrush();
  canvas.restore();
}
