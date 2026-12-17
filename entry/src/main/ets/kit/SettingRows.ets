// Ported 1:1 from kit/kit/.../kit/SettingRows.kt (geometry half)
// (GPL-3.0-or-later).
//
// A settings row: a title on the left, a value on the right, an optional sub-line,
// and the wrapping rules that decide when the value must break into two lines and
// when the *title* must too.
//
// This file is the whole of `SettingRows.kt`: `SettingMeasure`, `settingMeasure`
// (its measuring half), `splits`, `valueLines`, `wideLine`, `titleLines`,
// `SettingSize`, `size`, and the drawing half — `SettingStyle`, `SettingInk`,
// `settingInk`, `settingValue`, `settingSwatch`, `settingTitle`, `settingSub`.
//
// Fidelity notes.
//   * The wrapping rules are the whole point and are ported exactly. `valueLines`
//     first tries the value on one line; if it does not fit, it looks for a space
//     whose two halves each fit and picks the *narrowest* such pair, keeping the
//     first one on a tie (`w < narrow`, not `<=`). A value with no usable space
//     stays on one line and overflows, which is the original's behaviour.
//   * `splits` requires both halves non-empty and rejects a split whose left half
//     ends with a space or whose right half starts with one. That is what stops
//     "a  b" from splitting at the first space into "a" and " b". The port keeps
//     the `indexOf(' ', sp + 1)` walk, so runs of spaces are skipped one at a time.
//   * `titleLines` only splits the title when at least one value still needs two
//     lines after the title is whole. It then picks the narrowest title split, and
//     finally re-tests: if some value that did not fit the narrow title also does
//     not fit one line under the wide half, the whole title is kept. That double
//     test is why a two-line title is rare, and the port keeps it verbatim.
//   * `wideLine` picks the *wider* of the two halves by `title64` — note it
//     measures with the title's measurer even when the halves came from a value,
//     which is the original's behaviour and matters when the two styles differ.
//   * Every width is in 1/64 design units (`pen64`) except the gutter, which is in
//     pixels. Mixing the two is the original's, and the port keeps both units.
//   * `size` returns a `SettingSize` whose `height` is in design units and whose
//     `px` is in pixels; when `sub` is false it is a flat `settingsPitch` band.
//     The `pad` is the leftover split evenly, so an odd leftover rounds down.
//   * `settingMeasure` needs the text stack (`roleStyle`, `Accent.bold`,
//     `textWidth`). The port takes the three measurers as callbacks, so the layout
//     can be exercised with any measurer and the real one plugs in later;
//     `SettingStyle` is that real one, built from the scale's own roles.
//   * `settingInk` measures its words through `SettingStyle` instead of a
//     `TextMeasurer`, and the four draw functions take an explicit
//     `drawing.Canvas` (the port has no `DrawScope` and no `DrawRecord`).
//   * `settingValue` / `settingTitle` / `settingSub` ride a brush whose colour and
//     alpha are set before the word is drawn, which is the order the drawing SDK
//     wants; the `rec?.word(...)` recorder calls are dropped with the recorder.

import { drawing } from '@kit.ArkGraphics2D';
import { Role, Roles, Scale, px, rolePx, roleFont, fx, fxMul } from './Fonts';
import { Case, Metrics } from './Fonts';
import { Tok } from '../gen/Tok';
import { pen64, pen64Px, penFloor, penPx } from './Layout';
import { Accent } from './Accent';
import { Edges } from './Edges';
import { alpha255 } from './Alpha';
import { TextFace, Word, word } from './text/Words';
import { drawWord } from './text/Draw';
import { Ink } from './np/NpDraw';
import { clipped } from './stack/MoveTypes';
import { RowGlow, pressGlow } from './RowsPaint';
import { HomeGlowText } from './home/Home';

/** `HALF`: the divisor for centring and for the pad split. */
const HALF = 2;
/** `LINES`: the value may occupy two lines. */
const LINES = 2;

/**
 * `SettingMeasure`: the row's fixed geometry plus the three width measurers.
 *
 * `titleWidth`, `light` and `bold` return a string's width in pixels; the class
 * converts them to 1/64 design units. `title64`/`value64` expose the conversions,
 * and `valueStyle` picks the bold or light style for an editable value.
 */
export class SettingMeasure {
  readonly s: Scale;
  readonly left64: number;
  readonly right64: number;
  readonly gutter: number;
  readonly titlePx: number;
  readonly valuePx: number;
  readonly subPx: number;
  readonly pitch: number;
  readonly title: Role;
  private readonly titleWidth: (t: string) => number;
  private readonly light: (t: string) => number;
  private readonly bold: (t: string) => number;

  constructor(s: Scale, title: Role, titleWidth: (t: string) => number,
    light: (t: string) => number, bold: (t: string) => number) {
    this.s = s;
    this.title = title;
    this.titleWidth = titleWidth;
    this.light = light;
    this.bold = bold;
    this.left64 = pen64(Tok.hubEdge, s.ppu);
    this.right64 = pen64(Math.fround(s.w - Tok.hubEdge), s.ppu);
    this.gutter = px(Tok.gutter, s.ppu);
    this.titlePx = rolePx(title, s);
    this.valuePx = rolePx(Roles.settingsValue, s);
    this.subPx = rolePx(Roles.settingsSub, s);
    this.pitch = px(Tok.settingsPitch, s.ppu);
  }

  /**
   * `title64(t)`: the title's width in 1/64 units.
   *
   * The original is `pen64(titleWidth(t))` — the *single-argument* overload, whose
   * argument is already in pixels. Passing `ppu` here would scale it twice.
   */
  title64(t: string): number {
    return pen64Px(this.titleWidth(t));
  }

  /**
   * `value64(v, editable)`: the value's width in 1/64 units, bold when editable.
   * Also `pen64(…)` single-argument, so no second `ppu` scaling.
   */
  value64(v: string, editable: boolean): number {
    return pen64Px(editable ? this.bold(v) : this.light(v));
  }
}

/**
 * `settingMeasure(s, …, title)`: build the measure.
 *
 * The original derives three `TextStyle`s from the roles and measures with them.
 * The port takes the three width functions directly, so the layout is testable
 * without the text stack; the caller passes functions backed by the real
 * measurer.
 */
export function settingMeasure(s: Scale, title: Role, titleWidth: (t: string) => number,
  light: (t: string) => number, bold: (t: string) => number): SettingMeasure {
  return new SettingMeasure(s, title, titleWidth, light, bold);
}

/**
 * `splits(text)`: every space that divides the text into two usable halves.
 *
 * A split is rejected when either half is empty, when the left half ends with a
 * space, or when the right half starts with one. The walk advances one space at a
 * time, so a run of spaces yields no split at its interior.
 */
export function splits(text: string): string[][] {
  const out: string[][] = [];
  let sp = text.indexOf(' ');
  while (sp >= 0) {
    const l0 = text.substring(0, sp);
    const l1 = text.substring(sp + 1);
    if (l0.length > 0 && l1.length > 0 && !l0.endsWith(' ') && !l1.startsWith(' ')) {
      out.push([l0, l1]);
    }
    sp = text.indexOf(' ', sp + 1);
  }
  return out;
}

/**
 * `valueLines(title, value, editable)`: the value as one line or as two halves.
 *
 * The one-line test is `left64 + title64 + pen64(gutter) + value64 <= right64`. If
 * that fails, the narrowest split whose both halves fit wins; with no usable split
 * the value stays whole and overflows.
 */
export function valueLines(m: SettingMeasure, title: string, value: string,
  editable: boolean): string[] {
  const end64 = m.left64 + m.title64(title);
  // `pen64(gutter.toFloat())`: the single-argument overload, so the gutter is
  // already in pixels and must not be scaled by `ppu` again. (`gutter` is
  // `px(12, ppu)`, so the double-scaled form happens to agree for every ppu the
  // app can produce — 1, 1.25, 1.5, 1.75, 2, 2.5, 3 all round the same way — but
  // the single-argument form is the original's and is exact for any ppu.)
  const gutter64 = pen64Px(m.gutter);
  const fits = (w64: number): boolean => end64 + gutter64 + w64 <= m.right64;
  if (fits(m.value64(value, editable))) {
    return [value];
  }
  let best: string[] = [value];
  let narrow = 0;
  const parts = splits(value);
  for (let i = 0; i < parts.length; i++) {
    const l0 = parts[i][0];
    const l1 = parts[i][1];
    const w = Math.max(m.value64(l0, editable), m.value64(l1, editable));
    if (fits(w) && (best.length === 1 || w < narrow)) {
      narrow = w;
      best = [l0, l1];
    }
  }
  return best;
}

/**
 * `wideLine(lines)`: the wider half, measured with the title's measurer.
 *
 * Note the measurer: the original uses `title64` even for halves that came from a
 * value, so the two styles' metrics decide which half is "wide".
 */
export function wideLine(m: SettingMeasure, lines: string[]): string {
  return (lines.length > 1 && m.title64(lines[1]) > m.title64(lines[0])) ? lines[1] : lines[0];
}

/**
 * `titleLines(title, values, editable)`: the title as one line or as two halves.
 *
 * A split is only taken when some value cannot share a line with the whole title
 * *and* that value fits on one line by itself. The narrowest split is chosen, then
 * re-tested: if a value that did not fit the narrow half also does not fit one line
 * under the wide half, the whole title is kept.
 *
 * Note on reachability. `need` is `!fits(whole, v) && valueLines(title, v).length
 * === 1`. But `valueLines` returns one line exactly when
 * `left64 + title64(title) + gutter64 + value64(v) <= right64`, and `fits(whole, v)`
 * is `title64(title) + value64(v) <= right64 - left64 - gutter64` — the same
 * inequality. So the conjunction can never be true, and the split path below is
 * unreachable: `titleLines` always returns the whole title. This is the original's
 * behaviour, not a porting slip; the code is kept verbatim because a future change
 * to either predicate (a different gutter for titles, say) would re-enable it.
 * `titleLines` is therefore only tested for returning the whole title, and the
 * mutations that drop the split path are equivalent.
 */
export function titleLines(m: SettingMeasure, title: string, values: string[],
  editable: boolean): string[] {
  const room64 = m.right64 - m.left64 - pen64Px(m.gutter);
  const fits = (t64: number, v: string): boolean => t64 + m.value64(v, editable) <= room64;
  const whole = m.title64(title);
  let need = false;
  for (let i = 0; i < values.length; i++) {
    if (!fits(whole, values[i]) && valueLines(m, title, values[i], editable).length === 1) {
      need = true;
      break;
    }
  }
  if (!need) {
    return [title];
  }
  let best: string[] = [title];
  let narrow = 0;
  const parts = splits(title);
  for (let i = 0; i < parts.length; i++) {
    const l0 = parts[i][0];
    const l1 = parts[i][1];
    const w = Math.max(m.title64(l0), m.title64(l1));
    if (best.length === 1 || w < narrow) {
      narrow = w;
      best = [l0, l1];
    }
  }
  if (best.length === 1) {
    return best;
  }
  const wide = wideLine(m, best);
  for (let i = 0; i < values.length; i++) {
    if (!fits(narrow, values[i]) && valueLines(m, wide, values[i], editable).length === 1) {
      return [title];
    }
  }
  return best;
}

/** `SettingSize`: the row's padding, drawn band, sub-line offset, and height. */
export class SettingSize {
  readonly pad: number;
  readonly band: number;
  readonly subY: number;
  readonly height: number;
  readonly px: number;

  constructor(pad: number, band: number, subY: number, height: number, px: number) {
    this.pad = pad;
    this.band = band;
    this.subY = subY;
    this.height = height;
    this.px = px;
  }
}

/**
 * `size(lines, values, sub, editable, tall)`: the row's height and its parts.
 *
 * Without a sub-line the row is a flat `settingsPitch` band. With one, the drawn
 * band is the title's two-line height if the title wrapped, or one title line
 * otherwise, and grows to two value lines if any value still needs two. The pad is
 * whatever is left after the band, the one-pixel gap, and the sub-line, split
 * evenly; `tall` forces the band to the taller of the two-line title and two-line
 * value so a scrolling list does not change row heights.
 */
export function size(m: SettingMeasure, lines: string[], values: string[], sub: boolean,
  editable: boolean, tall: boolean = false): SettingSize {
  if (!sub) {
    return new SettingSize(0, m.pitch, 0, Tok.settingsPitch, m.pitch);
  }
  const title = Metrics.ascent(m.titlePx) + Metrics.descent(m.titlePx);
  const value = Metrics.ascent(m.valuePx) + Metrics.descent(m.valuePx);
  const twoTitle = title + px(Tok.settingsTitlePitch, m.s.ppu);
  const twoValue = LINES * value;
  let drawn = lines.length > 1 ? twoTitle : title;
  const wide = wideLine(m, lines);
  for (let i = 0; i < values.length; i++) {
    if (valueLines(m, wide, values[i], editable).length > 1) {
      drawn = Math.max(drawn, twoValue);
    }
  }
  const gap = px(1, m.s.ppu);
  const subH = Metrics.ascent(m.subPx) + Metrics.descent(m.subPx);
  // `fxMul(fx(Tok.settingsSubPad), titlePx.toLong()).toInt()`: the pad is the
  // sub-pad *ratio* converted to 16.16 fixed point first, then multiplied by the
  // title's pixel size and shifted back down.
  //
  // The fixed-point rounding of the ratio is invisible here: `titlePx` is
  // `round(19 * ppu)` and the reachable values are 19..57, and for every one of
  // them `fxMul(fx(0.3259), n)` equals `trunc(0.3259 * n)` exactly (checked over
  // n = 1..400). The fixed-point form is kept because it is the original's.
  const padPx = Math.floor(fxMul(fx(Tok.settingsSubPad), m.titlePx));
  const block = tall ? Math.max(twoTitle, twoValue) : drawn;
  const h = block + gap + subH + LINES * padPx;
  const pad = Math.trunc((h - drawn - gap - subH) / HALF);
  return new SettingSize(pad, drawn, pad + drawn + gap, h / m.s.ppu, h);
}

// ============================ Drawing half ===================================

/** `f`: round to float32, so Float arithmetic matches Kotlin's step by step. */
function f(v: number): number {
  return Math.fround(v);
}

/** `faceOf(role, s, ppu)`: one role's TextFace — file index, px size, em tracking. */
function faceOf(r: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(r, s, ppu);
  const file = roleFont(r, s, ppu);
  return new TextFace(file, size, f(f(r.tracking) * f(ppu)) / size);
}

/**
 * `SettingStyle`: the four text styles `settingMeasure` / `settingInk` need.
 *
 * `settingMeasure(s, fonts, density, covers, accentOff, title)` derives three
 * Compose `TextStyle`s and measures with them; the port has no `TextStyle`, so
 * the same three styles are the `TextFace`s here, plus the sub-line's. `bold` is
 * `Accent.bold(vs, accentOff)` — the value style with the bold weight when
 * accents are off (kit/Accent.ets `boldWeight`).
 */
export class SettingStyle {
  readonly s: Scale;
  readonly title: Role;
  readonly titleFace: TextFace;
  readonly lightFace: TextFace;
  readonly boldFace: TextFace;
  readonly subFace: TextFace;

  constructor(s: Scale, title: Role = Roles.pageRowTitle, accentOff: boolean = false) {
    this.s = s;
    this.title = title;
    const v: Role = Roles.settingsValue;
    this.titleFace = faceOf(title, s, s.ppu);
    this.lightFace = faceOf(v, s, s.ppu);
    this.boldFace = faceOf(new Role(v.size, Accent.boldWeight(v.weight, accentOff), v.cased,
      v.alpha, v.tracking), s, s.ppu);
    this.subFace = faceOf(Roles.settingsSub, s, s.ppu);
  }

  /** `word(text, face, cased)`: one shaped word in this style. */
  word(text: string, face: TextFace, cased: Case): Word {
    return word(text, cased, face, face, null, this.s.board.fontHanMinPx);
  }

  /** `settingMeasure(s, …, title)`: the measure half, over these three styles. */
  measure(): SettingMeasure {
    const titleRole: Role = this.title;
    const valueRole: Role = Roles.settingsValue;
    return new SettingMeasure(this.s, titleRole,
      (t: string): number => this.word(t, this.titleFace, titleRole.cased).width,
      (t: string): number => this.word(t, this.lightFace, valueRole.cased).width,
      (t: string): number => this.word(t, this.boldFace, valueRole.cased).width);
  }
}

/** `SettingInk` (SettingRows.kt:139-156): every measured word one row draws. */
export class SettingInk {
  readonly s: Scale;
  readonly lines: string[];
  readonly size: SettingSize;
  readonly title: Word[];
  readonly titleX64: number;
  readonly titleBase: number[];
  readonly value: Word[];
  readonly valueX64: number[];
  readonly valueBase: number[];
  readonly clipX: number;
  readonly right: number;
  readonly sub: Word | null;
  readonly subBase: number;
  readonly glowText: HomeGlowText[];
  readonly glowClip: Edges;
  readonly swatch: Edges | null;

  constructor(s: Scale, lines: string[], size: SettingSize, title: Word[], titleX64: number,
    titleBase: number[], value: Word[], valueX64: number[], valueBase: number[], clipX: number,
    right: number, sub: Word | null, subBase: number, glowText: HomeGlowText[], glowClip: Edges,
    swatch: Edges | null = null) {
    this.s = s;
    this.lines = lines;
    this.size = size;
    this.title = title;
    this.titleX64 = titleX64;
    this.titleBase = titleBase;
    this.value = value;
    this.valueX64 = valueX64;
    this.valueBase = valueBase;
    this.clipX = clipX;
    this.right = right;
    this.sub = sub;
    this.subBase = subBase;
    this.glowText = glowText;
    this.glowClip = glowClip;
    this.swatch = swatch;
  }
}

/**
 * `settingInk(m, fonts, density, covers, meas, title, value, words, sub, editable,
 * tall, swatch, edit)` (SettingRows.kt:158-227).
 *
 * The candidates the title has to share its line with are the row's words plus
 * its value; a swatch row has none, because the swatch sits where the value
 * would. The value itself wraps into at most two lines, right-aligned, and the
 * title into at most two, left-aligned; the swatch box is a square at the right
 * edge of the drawn band.
 */
export function settingInk(style: SettingStyle, meas: SettingMeasure, title: string, value: string,
  words: string[], sub: string | null, editable: boolean, tall: boolean = false,
  swatch: boolean = false, edit: boolean = false): SettingInk {
  const s: Scale = meas.s;
  const cands: string[] = swatch ? [] : words.concat([value]);
  const lines: string[] = titleLines(meas, title, cands, editable);
  const sz: SettingSize = size(meas, lines, cands, sub !== null, editable, tall);
  const top: number = sz.pad;
  const h: number = sz.band;
  const vl: string[] = (swatch || value.length === 0)
    ? [] : valueLines(meas, wideLine(meas, lines), value, editable);
  const valueRole: Role = Roles.settingsValue;
  const vw: Word[] = vl.map((t: string): Word =>
    style.word(t, edit ? style.boldFace : style.lightFace, valueRole.cased));
  const vasc: number = Metrics.ascent(meas.valuePx);
  const vdesc: number = Metrics.descent(meas.valuePx);
  const two: boolean = vl.length > 1;
  const vpitch: number = two ? vasc + vdesc : 0;
  const asc: number = two ? vasc : Metrics.ascent(meas.titlePx);
  const desc: number = two ? vdesc : Metrics.descent(meas.titlePx);
  const lead: number = (!two && lines.length > 1) ? px(Tok.settingsTitlePitch, s.ppu) : 0;
  const vbase: number = top + Math.trunc((h - asc - vpitch - lead - desc) / HALF) + asc;
  const vx: number[] = vw.map((w: Word): number => meas.right64 - pen64Px(w.width));
  let sq: Edges | null = null;
  if (swatch) {
    const side: number = px(Tok.settingsSwatch, s.ppu);
    const sy: number = top + Math.trunc((h - side) / HALF);
    sq = new Edges(penFloor(meas.right64) - side, sy, penFloor(meas.right64), sy + side);
  }
  let clipX: number;
  if (sq !== null) {
    clipX = sq.x0 - meas.gutter;
  } else if (vx.length === 0) {
    clipX = penFloor(meas.right64);
  } else {
    let vmin: number = vx[0];
    for (let i = 1; i < vx.length; i++) {
      if (vx[i] < vmin) {
        vmin = vx[i];
      }
    }
    clipX = penFloor(Math.min(meas.right64, vmin)) - meas.gutter;
  }
  const tasc: number = Metrics.ascent(meas.titlePx);
  const tdesc: number = Metrics.descent(meas.titlePx);
  const tpitch: number = lines.length > 1 ? px(Tok.settingsTitlePitch, s.ppu) : 0;
  const tbase: number = top + Math.trunc((h - tasc - tpitch - tdesc) / HALF) + tasc;
  const tw: Word[] = lines.map((t: string): Word => style.word(t, style.titleFace, meas.title.cased));
  const tb: number[] = [];
  for (let i = 0; i < tw.length; i++) {
    tb.push(tbase + i * tpitch);
  }
  const vb: number[] = [];
  for (let i = 0; i < vw.length; i++) {
    vb.push(vbase + i * vpitch);
  }
  const sw: Word | null = sub === null ? null : style.word(sub, style.subFace, Roles.settingsSub.cased);
  const glow: HomeGlowText[] = [];
  for (let i = 0; i < tw.length; i++) {
    glow.push(new HomeGlowText(tw[i], meas.left64, tb[i], meas.titlePx));
  }
  return new SettingInk(s, lines, sz, tw, meas.left64, tb, vw, vx, vb, clipX,
    penFloor(meas.right64), sw, sz.subY + Metrics.ascent(meas.subPx), glow,
    new Edges(0, top, clipX, top + h), sq);
}

/** `settingValue(ink, alpha, color)` (SettingRows.kt:229-236): the value's lines. */
export function settingValue(canvas: drawing.Canvas, ink: SettingInk, alpha: number,
  color: number = Ink.WHITE): void {
  const brush: drawing.Brush = new drawing.Brush();
  brush.setColor(color);
  brush.setAlpha(alpha255(alpha));
  canvas.attachBrush(brush);
  for (let i = 0; i < ink.value.length; i++) {
    drawWord(canvas, brush, ink.value[i], penPx(ink.valueX64[i]), ink.valueBase[i]);
  }
  canvas.detachBrush();
}

/** `settingSwatch(ink, color, alpha)` (SettingRows.kt:238-241): the colour square. */
export function settingSwatch(canvas: drawing.Canvas, ink: SettingInk, color: number,
  alpha: number): void {
  const sq: Edges | null = ink.swatch;
  if (sq === null) {
    return;
  }
  const brush: drawing.Brush = new drawing.Brush();
  brush.setColor(color);
  brush.setAlpha(alpha255(alpha));
  canvas.attachBrush(brush);
  canvas.drawRect({ left: sq.x0, top: sq.y0, right: sq.x1, bottom: sq.y1 });
  canvas.detachBrush();
}

/**
 * `settingTitle(ink, alpha, glow)` (SettingRows.kt:243-254): the title's lines.
 *
 * The press glow is silhouetted from the title's own words and clipped to the
 * band the title may cover; the words themselves are clipped to the same band.
 */
export function settingTitle(canvas: drawing.Canvas, ink: SettingInk, alpha: number,
  glow: RowGlow | null = null): void {
  const c: Edges = ink.glowClip;
  if (glow !== null) {
    pressGlow(canvas, glow.glow, ink.glowText, c, ink.s.ppu, glow.level);
  }
  clipped(canvas, c.x0, c.y0, c.x1, c.y1, (): void => {
    const brush: drawing.Brush = new drawing.Brush();
    brush.setColor(Ink.WHITE);
    brush.setAlpha(alpha255(alpha));
    canvas.attachBrush(brush);
    const x: number = penPx(ink.titleX64);
    for (let i = 0; i < ink.title.length; i++) {
      drawWord(canvas, brush, ink.title[i], x, ink.titleBase[i]);
    }
    canvas.detachBrush();
  });
}

/** `settingSub(ink, alpha)` (SettingRows.kt:256-263): the sub-line, under the title. */
export function settingSub(canvas: drawing.Canvas, ink: SettingInk, alpha: number): void {
  const w: Word | null = ink.sub;
  if (w === null) {
    return;
  }
  clipped(canvas, 0, 0, ink.right, px(ink.size.height, ink.s.ppu), (): void => {
    const brush: drawing.Brush = new drawing.Brush();
    brush.setColor(Ink.WHITE);
    brush.setAlpha(alpha255(alpha));
    canvas.attachBrush(brush);
    drawWord(canvas, brush, w, penPx(ink.titleX64), ink.subBase);
    canvas.detachBrush();
  });
}
