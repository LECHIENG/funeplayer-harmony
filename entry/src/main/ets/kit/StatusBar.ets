// Canvas `StatusPainter` + `rememberStatusInk` (kit/kit/.../kit/Status.kt:48-70)
// for the launcher's self-drawn status bar, and `clockText` (Launcher.kt:366).

import { drawing } from '@kit.ArkGraphics2D';
import { Clock } from '../settings/Look';
import { Case, Fonts, Roles, Scale, Weight } from './Fonts';
import { Glyph, Glyphs } from '../gen/Glyphs';
import { drawGlyph } from './GlyphDraw';
import { Tok } from '../gen/Tok';
import { TextFace, Word, word } from './text/Words';
import { drawWord } from './text/Draw';
import { StatusBox, StatusLine, statusLine, npStatus, pageStatus } from './Layout';
import { Play, StatusInk, StatusPainter, StatusState, StatusText } from './Status';

const HOURS_12 = 12;
const HOUR_SHIFT = 11;
const TEN = 10;
const FULL = 255;

/** `clockText(ms, clock)` (Launcher.kt:366-372). */
export function clockText(nowMs: number, clock: Clock): string {
  if (clock === Clock.Off) {
    return '';
  }
  const d = new Date(nowMs);
  let h = d.getHours();
  if (clock === Clock.H12) {
    h = (h + HOUR_SHIFT) % HOURS_12 + 1;
  }
  const m = d.getMinutes();
  return `${h}:${m < TEN ? '0' : ''}${m}`;
}

/** `rememberStatusInk(state, scale, box)` (Status.kt:48-70). */
export function statusInkOf(state: StatusState, s: Scale, box: StatusBox): StatusInk {
  const line: StatusLine = statusLine(s, box);
  const size = line.textPx;
  const file = Fonts.file(Fonts.stem(Roles.time.weight, size, s.minStem));
  const style = new TextFace(file, size, (Roles.time.tracking * s.ppu) / size);
  const regular = new TextFace(file, size, style.track);
  const measure = (t: string): Word => t.length === 0 ? Word.none
    : word(t, Case.Mixed, style, regular, null, 1);
  const clock: Word | null = state.clock.length === 0 ? null : measure(state.clock);
  const percent: Word | null = state.battery >= 0
    ? measure(`${Math.min(state.battery, 100)}%`) : null;
  const volume: Word | null = state.volume >= 0 ? measure(`${state.volume}`) : null;
  return new StatusInk(state, new StatusText(clock, percent, volume), line, s, box);
}

/** Canvas-backed `StatusPainter` for `statusRow` (Status.kt:72). */
export class StatusCanvasPainter implements StatusPainter {
  private readonly canvas: drawing.Canvas;
  private readonly brush: drawing.Brush;
  private readonly pen: drawing.Pen;

  constructor(canvas: drawing.Canvas, brush: drawing.Brush, pen: drawing.Pen) {
    this.canvas = canvas;
    this.brush = brush;
    this.pen = pen;
  }

  private tint(argb: number, alpha: number): number {
    const a = Math.max(0, Math.min(FULL, Math.round(((argb >>> 24) & 0xFF) * alpha)));
    return (a << 24) | (argb & 0x00FFFFFF);
  }

  private paint(argb: number, alpha: number): void {
    const c = this.tint(argb, alpha);
    this.brush.setColor(c);
    this.pen.setColor(c);
  }

  rect(x: number, y: number, w: number, h: number, argb: number, alpha: number): void {
    if (w <= 0 || h <= 0) {
      return;
    }
    this.paint(argb, alpha);
    this.canvas.save();
    this.canvas.attachBrush(this.brush);
    this.canvas.drawRect({ left: x, top: y, right: x + w, bottom: y + h });
    this.canvas.detachBrush();
    this.canvas.restore();
  }

  glyph(g: Glyph, cx: number, cy: number, slot: number, argb: number, alpha: number): void {
    this.paint(argb, (argb >>> 24 & 0xFF) / FULL);
    drawGlyph(this.canvas, this.brush, this.pen, g, cx, cy, slot, alpha);
  }

  wifi(cx: number, cy: number, slot: number, level: number, argb: number, alpha: number): void {
    const a = (argb >>> 24 & 0xFF) / FULL;
    this.paint(argb, a);
    drawGlyph(this.canvas, this.brush, this.pen, Glyphs.wifiDot, cx, cy, slot, alpha);
    const low = alpha * Tok.alpha_low;
    // `level < 0` lights all three arcs; otherwise arcs past `level` dim.
    const arcs: Glyph[] = [Glyphs.wifiArc1, Glyphs.wifiArc2];
    for (let i = 0; i < arcs.length; i++) {
      const lit = level < 0 || i < level;
      drawGlyph(this.canvas, this.brush, this.pen, arcs[i], cx, cy, slot, lit ? alpha : low);
    }
  }

  word(t: Word, x: number, baseline: number, argb: number, alpha: number): void {
    this.paint(argb, alpha);
    drawWord(this.canvas, this.brush, t, x, baseline);
  }
}

export { pageStatus, npStatus };
export { Play, StatusState, statusLine };
