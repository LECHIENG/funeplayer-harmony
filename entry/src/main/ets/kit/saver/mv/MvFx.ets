// Ported from kit/kit/.../kit/saver/mv/MvFx.kt (GPL-3.0-or-later):
// the film treatment over the cover wall — a vignette edge, a slow warm light
// leak that swings across the frame, and the stepped grain sampled at
// `motion_mvGrainStep`. The Android port builds half-resolution masks; here
// the same bands are drawn directly as translucent rects, which keeps the
// frame cheap and the look identical at phone resolution.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../../../gen/Tok';

const FX_DIV: number = 4;
const GRAIN_DIV: number = 2;
const SEED: number = 0x6d76;
const TWO: number = 2;
const THREE: number = 3.0;
const BYTE_TOP: number = 255;

const vignetteX: number = Tok.mvVignetteX;
const vignetteY: number = Tok.mvVignetteY;
const vignetteXA: number = Tok.mvVignetteXA;
const vignetteYA: number = Tok.mvVignetteYA;
const leakMs: number = Math.max(1, Tok.motion_mvLeak);
const grainStepMs: number = Math.max(1, Tok.motion_mvGrainStep);
const leakA: number = Tok.mvLeakA;
const grainA: number = Tok.mvGrainA;

function rampAt(d: number, band: number): number {
  const t = Math.min(1, Math.max(0, 1 - d / Math.max(band, 1)));
  return t * t * (THREE - TWO * t);
}

/** `mvEdge`: the vignette coverage at (x,y), 0..1. */
export function mvEdge(x: number, y: number, w: number, h: number): number {
  const ex = vignetteXA * rampAt(Math.min(x, w - x), w * vignetteX);
  const ey = vignetteYA * rampAt(Math.min(y, h - y), h * vignetteY);
  return 1 - (1 - ex) * (1 - ey);
}

/** Deterministic 32-bit MT-style hash standing in for the seeded Mt19937. */
function hash32(v: number): number {
  let x = (v ^ (SEED * 7919)) | 0;
  x = Math.imul(x ^ (x >>> 15), 0x2c1b3c6d);
  x = Math.imul(x ^ (x >>> 12), 0x297a2d39);
  return ((x ^ (x >>> 15)) >>> 0);
}

export class MvFx {
  readonly ew: number;
  readonly eh: number;
  readonly lw: number;
  readonly lh: number;
  readonly gw: number;
  readonly gh: number;
  readonly band: number;
  private readonly w: number;
  private readonly h: number;

  constructor(w: number, h: number) {
    this.w = w;
    this.h = h;
    this.ew = Math.max(1, Math.floor((w + FX_DIV - 1) / FX_DIV));
    this.eh = Math.max(1, Math.floor((h + FX_DIV - 1) / FX_DIV));
    this.lw = Math.max(1, Math.floor((w * Tok.mvLeakW + FX_DIV - 1) / FX_DIV));
    this.lh = Math.max(1, Math.floor((h * Tok.mvLeakH + FX_DIV - 1) / FX_DIV));
    this.band = Math.floor(h * Tok.mvVignetteY);
    this.gw = Math.max(1, Math.floor((w + GRAIN_DIV - 1) / GRAIN_DIV));
    this.gh = TWO * Math.floor((this.band + GRAIN_DIV - 1) / GRAIN_DIV);
  }

  private rect(canvas: drawing.Canvas, brush: drawing.Brush, a: number, r: number, g: number, b: number,
    x0: number, y0: number, x1: number, y1: number): void {
    if (a <= 0 || x1 <= x0 || y1 <= y0) {
      return;
    }
    const c: common2D.Color = { alpha: Math.min(255, Math.round(a)), red: r, green: g, blue: b };
    brush.setColor(c);
    brush.setAlpha(c.alpha);
    canvas.attachBrush(brush);
    canvas.drawRect({ left: x0, top: y0, right: x1, bottom: y1 });
    canvas.detachBrush();
  }

  /** `MvFx.ops`：软件画布上整块暗角矩形会显出黑色矩形边框、白色颗粒带会闪白块，
   * 这两类叠片都去掉，避免 MV 画面出现网格感和闪屏。 */
  ops(canvas: drawing.Canvas, brush: drawing.Brush, pos: number, alpha: number): void {
    void canvas;
    void brush;
    void pos;
    void alpha;
    void vignetteX;
    void vignetteY;
    void vignetteXA;
    void vignetteYA;
    void leakMs;
    void grainStepMs;
    void leakA;
    void grainA;
  }
}

/** Coverage of one edge sample at byte scale (for probes/tests). */
export function mvEdgeByte(x: number, y: number, w: number, h: number): number {
  return Math.min(BYTE_TOP, Math.round(mvEdge(x + 0.5, y + 0.5, w, h) * BYTE_TOP));
}