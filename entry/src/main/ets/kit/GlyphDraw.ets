// Icon and ring drawing on drawing.Canvas (GPL-3.0-or-later).
//
// kit/Glyph.ets flattens an icon's path into an `Outline` and builds a `Path2D`
// from it; those paths are verified against the original point for point. This
// file replays the same flattened points into a `drawing.Path` so the icons
// draw on the same canvas as the text, instead of on a Canvas2D context the
// drawing layer cannot reach.
//
// The flattening itself is NOT redone here — `outline` and the Float rounding
// inside it are the verified part, so they are imported. Only the path-building
// and the fill/stroke calls are duplicated, because the two canvases have
// different path objects.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Glyph, Glyphs } from '../gen/Glyphs';
import { boxCenterAt, outline, Outline } from './Glyph';
import { alpha255 } from './Alpha';

const HALF = 2.0;
const MITER = 4;

/** Icons flattened into a `drawing.Path`, cached per icon and pixel size. */
export class IconPaths {
  private static readonly outlines = new Map<string, Outline>();
  private static readonly sized = new Map<string, drawing.Path>();

  /**
   * The path for `g` at `slotPx`, in a box of `slotPx` pixels.
   *
   * The arithmetic is Glyph.kt's, in Float: `k` is slotPx / box, and every
   * point is `mid + (p - half) * k`. `Math.fround` keeps each step single
   * precision, or an icon lands a hair off and shifts a pixel.
   */
  static path(g: Glyph, slotPx: number): drawing.Path {
    const key = `${g.name}|${slotPx}`;
    const hit = IconPaths.sized.get(key);
    if (hit !== undefined) {
      return hit;
    }
    let o = IconPaths.outlines.get(g.name);
    if (o === undefined) {
      o = outline(g.path);
      IconPaths.outlines.set(g.name, o);
    }
    const px = Math.trunc(slotPx);
    const k = Math.fround(slotPx / Glyphs.box);
    const mid = Math.fround(px / HALF);
    const half = Math.fround(Glyphs.box / HALF);
    const p = new drawing.Path();
    for (let s = 0; s < o.subs.length; s++) {
      const pts = o.subs[s];
      p.moveTo(Math.fround(mid + Math.fround(Math.fround(pts[0] - half) * k)),
        Math.fround(mid + Math.fround(Math.fround(pts[1] - half) * k)));
      for (let q = 2; q < pts.length; q += 2) {
        p.lineTo(Math.fround(mid + Math.fround(Math.fround(pts[q] - half) * k)),
          Math.fround(mid + Math.fround(Math.fround(pts[q + 1] - half) * k)));
      }
      if (o.closed[s]) {
        p.close();
      }
    }
    IconPaths.sized.set(key, p);
    return p;
  }

  /** How far an icon's stroke extends, in pixels. */
  static strokeWidth(g: Glyph, slotPx: number): number {
    return Math.fround(Glyphs.stroke * Math.fround(slotPx / Glyphs.box));
  }
}

/** Glyph.kt's `corner`: the top-left pixel of the icon box centred on `c`. */
function corner(c: number, px: number): number {
  return Math.floor(c) - (px >> 1);
}

/**
 * Draws icon `g` centred on (cx, cy) in a box of `slotPx` pixels.
 *
 * `scale` scales about the box centre, as the press animation uses.
 */
export function drawGlyph(canvas: drawing.Canvas, brush: drawing.Brush, pen: drawing.Pen,
  g: Glyph, cx: number, cy: number, slotPx: number, alpha: number, scale: number = 1): void {
  const px = Math.trunc(slotPx);
  const mid = px / HALF;
  const path = IconPaths.path(g, slotPx);
  canvas.save();
  canvas.translate(corner(cx, px), corner(cy, px));
  if (scale !== 1) {
    canvas.translate(mid, mid);
    canvas.scale(scale, scale);
    canvas.translate(-mid, -mid);
  }
  brush.setAlpha(alpha255(alpha));
  if (g.fill) {
    canvas.attachBrush(brush);
    canvas.drawPath(path);
    canvas.detachBrush();
  } else {
    pen.setStrokeWidth(IconPaths.strokeWidth(g, slotPx));
    pen.setJoinStyle(drawing.JoinStyle.MITER_JOIN);
    pen.setCapStyle(drawing.CapStyle.FLAT_CAP);
    pen.setMiterLimit(MITER);
    pen.setAlpha(alpha255(alpha));
    canvas.attachPen(pen);
    canvas.drawPath(path);
    canvas.detachPen();
  }
  canvas.restore();
}

/** Glyph.kt's `ring`: a stroked circle centred on (cx, cy). */
export function drawRing(canvas: drawing.Canvas, pen: drawing.Pen,
  cx: number, cy: number, diameterPx: number, strokePx: number, alpha: number, scale: number = 1): void {
  const d = diameterPx * scale;
  const w = strokePx * scale;
  const c = boxCenterAt(cx, cy, diameterPx);
  pen.setStrokeWidth(w);
  pen.setAlpha(alpha255(alpha));
  canvas.save();
  canvas.attachPen(pen);
  canvas.drawCircle(c[0], c[1], (d - w) / HALF);
  canvas.detachPen();
  canvas.restore();
}

/** Glyph.kt's `arc`: a stroked arc from `startDeg`, sweeping `sweepDeg`. */
export function drawArc(canvas: drawing.Canvas, pen: drawing.Pen,
  cx: number, cy: number, diameterPx: number, strokePx: number,
  startDeg: number, sweepDeg: number, alpha: number): void {
  const r = (diameterPx - strokePx) / HALF;
  const c = boxCenterAt(cx, cy, diameterPx);
  pen.setStrokeWidth(strokePx);
  pen.setAlpha(alpha255(alpha));
  const rect: common2D.Rect = { left: c[0] - r, top: c[1] - r, right: c[0] + r, bottom: c[1] + r };
  canvas.save();
  canvas.attachPen(pen);
  // Compose measures angles clockwise from the positive x-axis, as the drawing
  // canvas does, so the degrees carry over unchanged.
  canvas.drawArc(rect, startDeg, sweepDeg);
  canvas.detachPen();
  canvas.restore();
}
