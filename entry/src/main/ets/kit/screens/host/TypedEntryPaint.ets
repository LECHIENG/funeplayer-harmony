// Ported 1:1 from kit/screens/.../host/TypedEntryPaint.kt (GPL-3.0-or-later):
// the keyboard entry's panel — its ink, its field box and the text it shows.
//
// What is not ported: the `rec: DrawRecord?` parameter every function takes.
// The port's canvas helpers (`clipped` / `shifted` / `layered`) are the same
// three operations without the record, and `rec.box` / `rec.word` only feed the
// original's verify harness.
//
// Fidelity notes.
//   * `roleStyle(r, k, density, Ink.white)` becomes `faceOf`: the role's font
//     file at its `rolePx`, with the role's tracking scaled by `ppu` and handed
//     over as em, exactly as `ToastDraw.faceOf` does.
//   * `Ink.elevated` / `Ink.border` are the port's `Ink.ELEVATED` / `Ink.BORDER`
//     (added 2026-12-13; until then this file read `Tok.color_bgElevated` /
//     `Tok.color_border` directly — the same values).
//   * `Ink.bg` is the port's `Ink.BG`: the original resolves it through
//     `Ink.scheme`, and the port has `scheme` but nothing that sets it, so it
//     stays the Dark scheme's grey.
//   * `min(left.toFloat(), right - cw - w)` and `floor(x + w)` are the
//     original's Float arithmetic over a `Word.width` the port measures in
//     doubles; the values are whole-pixel widths, so the two agree.
//   * `ceil(ink.unit.width).toInt()` is `Math.ceil` of a whole width.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../../../gen/Tok';
import { Case, Metrics, Role, Roles, Scale, roleFont, rolePx, px } from '../../Fonts';
import { Edges } from '../../Edges';
import { Rows } from '../../Rows';
import { alpha255 } from '../../Alpha';
import { Ink } from '../../np/NpDraw';
import { drawWord } from '../../text/Draw';
import { Cover, TextFace, Word, word } from '../../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../../text/Bidi';
import { clipped, layered, shifted } from '../../stack/MoveTypes';
import { PanelLook } from '../../motion/Motion';
import { TypedAsk } from './TypedEntry';

/** `f`: round to float32, so tracking math matches the kit's Float口径. */
function f(v: number): number {
  return Math.fround(v);
}

/** `EntryInk` (TypedEntryPaint.kt:37). */
export class EntryInk {
  readonly text: Word;
  readonly hint: Word;
  readonly unit: Word;
  readonly textPx: number;

  constructor(text: Word, hint: Word, unit: Word, textPx: number) {
    this.text = text;
    this.hint = hint;
    this.unit = unit;
    this.textPx = textPx;
  }
}

/** `entryRole()` (TypedEntryPaint.kt:39): the list's primary role, mixed case. */
function entryRole(): Role {
  const it = Roles.listPrimary;
  return new Role(it.size, it.weight, Case.Mixed, it.alpha, it.tracking);
}

/** One role's `TextFace`, resolved the way `ToastDraw.faceOf` resolves it. */
function faceOf(r: Role, s: Scale): TextFace {
  const size = rolePx(r, s);
  const file = roleFont(r, s);
  return new TextFace(file, size, f(f(r.tracking) * f(s.ppu)) / size);
}

/** The cover of one font file, resolved once. */
const covers: Map<number, Cover> = new Map<number, Cover>();

function coverOf(file: number): Cover {
  let c = covers.get(file);
  if (c === undefined) {
    c = Cover.ofFile(file);
    covers.set(file, c);
  }
  return c;
}

function wordOf(t: string, r: Role, k: Scale): Word {
  const face = faceOf(r, k);
  return word(t, r.cased, face, face, coverOf(face.file), k.board.fontHanMinPx,
    DIRECTION_DEFAULT_LEFT_TO_RIGHT);
}

/** `entryInk(m, ask, text, k, …)` (TypedEntryPaint.kt:41-47). */
export function entryInk(ask: TypedAsk, text: string, k: Scale): EntryInk {
  const tr = entryRole();
  const unit: Word = (ask.text || ask.unit.length === 0) ? Word.none : wordOf(ask.unit, Roles.listCount, k);
  return new EntryInk(wordOf(text, tr, k), wordOf(ask.title, tr, k), unit, rolePx(tr, k));
}

/** `entryField(k, dx)` (TypedEntryPaint.kt:49-50): the box the IME types into. */
export function entryField(k: Scale, dx: number): Edges {
  return new Edges(dx + px(Tok.edge, k.ppu), px(Tok.kb_fieldTop, k.ppu),
    dx + px(k.w - Tok.edge, k.ppu), px(Tok.kb_fieldTop + Tok.kb_fieldH, k.ppu));
}

/** `fill(e, color)` (TypedEntryPaint.kt:52). */
function fill(canvas: drawing.Canvas, brush: drawing.Brush, e: Edges, color: number, alpha: number): void {
  brush.setColor(color);
  brush.setAlpha(alpha255(alpha));
  canvas.attachBrush(brush);
  const rect: common2D.Rect = { left: e.x0, top: e.y0, right: e.x1, bottom: e.y1 };
  canvas.drawRect(rect);
  canvas.detachBrush();
}

/**
 * `DrawScope.entryPanel(ink, k, dx, look, accent, bare, paint)`
 * (TypedEntryPaint.kt:56-75): the scrim, the elevated ground and the field.
 */
export function entryPanel(canvas: drawing.Canvas, ink: EntryInk, k: Scale, dx: number,
  look: PanelLook, accent: number, bare: boolean, box: Scale): void {
  const brush = new drawing.Brush();
  brush.setAntiAlias(true);
  const whole: common2D.Rect = { left: 0, top: 0, right: box.widthPx, bottom: box.heightPx };
  brush.setColor(Ink.BG);
  brush.setAlpha(alpha255(f(look.alpha) * f(Tok.motion_sheetScrim)));
  canvas.attachBrush(brush);
  canvas.drawRect(whole);
  canvas.detachBrush();
  layered(canvas, look.alpha, (): void => {
    shifted(canvas, 0, px(look.dyU, k.ppu), (): void => {
      brush.setColor(Ink.ELEVATED);
      brush.setAlpha(alpha255(1.0));
      canvas.attachBrush(brush);
      canvas.drawRect(whole);
      canvas.detachBrush();
      const field = entryField(k, dx);
      const bars = Rows.letterBorder(field, px(Tok.kb_fieldBorder, k.ppu));
      for (let i = 0; i < bars.length; i++) {
        fill(canvas, brush, bars[i], Ink.BORDER, 1.0);
      }
      entryText(canvas, brush, ink, k, dx, field, accent, bare);
    });
  });
}

/**
 * `entryText(ink, k, dx, f, accent, bare)` (TypedEntryPaint.kt:77-109): the unit,
 * the text or its hint, and the caret.
 */
function entryText(canvas: drawing.Canvas, brush: drawing.Brush, ink: EntryInk, k: Scale,
  dx: number, field: Edges, accent: number, bare: boolean): void {
  if (bare) {
    return;
  }
  const pad = px(Tok.kb_fieldPad, k.ppu);
  const top = px(Tok.kb_fieldTop + Tok.kb_fieldPad, k.ppu);
  const base = top + Metrics.ascent(ink.textPx);
  let right = field.x1 - pad;
  if (ink.unit.text.length > 0) {
    const ux = right - ink.unit.width;
    brush.setColor(Ink.WHITE);
    brush.setAlpha(alpha255(Roles.listCount.alpha));
    drawWord(canvas, brush, ink.unit, ux, base);
    right = Math.min(dx + px(k.w - Tok.edge - Tok.kb_keyW, k.ppu),
      right - Math.ceil(ink.unit.width)) - pad;
  }
  const cw = px(Tok.kb_cursorW, k.ppu);
  const left = field.x0 + pad;
  const w = ink.text.width;
  const x = Math.min(left, right - cw - w);
  const hx = left + cw + px(Tok.qpGutter, k.ppu);
  clipped(canvas, left, field.y0, right, field.y1, (): void => {
    if (ink.text.text.length === 0) {
      brush.setColor(Ink.WHITE);
      brush.setAlpha(alpha255(Tok.alpha_low));
      drawWord(canvas, brush, ink.hint, hx, base);
    } else {
      brush.setColor(Ink.WHITE);
      brush.setAlpha(alpha255(Tok.alpha_full));
      drawWord(canvas, brush, ink.text, x, base);
    }
  });
  const cx = Math.floor(x + w);
  const caret = new Edges(cx, top, cx + cw, top + Metrics.ascent(ink.textPx) + Metrics.descent(ink.textPx));
  fill(canvas, brush, caret, accent, 1.0);
}
