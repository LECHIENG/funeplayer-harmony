// Ported 1:1 from kit/kit/.../kit/Ground.kt (GPL-3.0-or-later) — the page
// backdrop's arithmetic and the one piece of pure geometry in the file.
//
// What this file is. `Band`, `groundBands`, `blendPx` and the four-argument
// `pageGround(bands, accent, leave, arrive)` are the backdrop every grounded
// page paints under its content: the host cuts the window height into level
// bands (`groundBands`), and the painter draws the background plus one
// full-width rect per band, tinted towards the accent by the band's level and
// by the leave / arrive alphas of the turn. `navBand(s)` is the navigation band
// at the foot of the window, which `Toast.toastSurface` reads.
//
// What is NOT ported, because nothing in the port calls it: `bandGround` and
// `bandRects` (they only feed the two-argument `pageGround(bands, accent)` and
// `navBand(s, g)`; the port's rest path asks the painter's `ground(1, 0)`,
// which paints the same picture), `hostGround` (the host clears the canvas with
// `Ink.BG`, which is that rect) and `NavGround` / `navBand(s, g)` (the menu and
// jump-grid layers that read them are not ported).
//
// Fidelity notes.
//   * `blendPx` is 32-bit integer arithmetic. Kotlin's `and 0xFFFFFFFF` /
//     `ushr 8` are the same `& 0xFFFFFFFF` / `>>> 8` pair here: both reduce the
//     `(s - d) * a` product to its low 32 bits before the logical shift, and the
//     product never reaches 2^32, so the double loses nothing.
//   * `DrawScope.size` is the page's `pxSize(s.widthPx, s.heightPx)` box, so the
//     port takes the width and height the painter's scale carries.
//   * `Color` is an ARGB `number`, as everywhere else in this port; the colour
//     the original builds with `or OPAQUE` is `>>> 0` so it stays unsigned.
//   * `Int` division truncates toward zero in both languages, and `navBand`
//     spans the full width from the content bottom to the window bottom, both
//     ends already being Ints on `Scale`, so there is no rounding to reproduce.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Edges } from './Edges';
import { Scale, px, roundToInt } from './Fonts';
import { Tok } from '../gen/Tok';
import { Ink, Scheme } from './np/NpDraw';

const LEVELS: number = 256;
const RB: number = 0xFF00FF;
const GREEN: number = 0xFF00;
const SHIFT: number = 8;
const U32: number = 0xFFFFFFFF;
const OPAQUE: number = 0xFF000000;

/** `Band(y0, y1, level)`: one horizontal slice of the backdrop and its tint level. */
export class Band {
  readonly y0: number;
  readonly y1: number;
  readonly level: number;

  constructor(y0: number, y1: number, level: number) {
    this.y0 = y0;
    this.y1 = y1;
    this.level = level;
  }
}

/**
 * `groundBands(heightPx, accentOff, headerDrop)` — Ground.kt:28-44.
 *
 * The level starts at `pageSurface_alphaTop` (0 when the accent is off) and
 * falls linearly to 0 across the window, so the bands are the runs of equal
 * level; the last one closes at `h`, where the sentinel level -1 ends the list.
 * With the accent off every band has level 0, which is what makes `pageGround`
 * paint nothing at all.
 */
export function groundBands(heightPx: number, accentOff: boolean, headerDrop: number = 0): Band[] {
  const top: number = accentOff ? 0 : roundToInt(Tok.pageSurface_alphaTop * LEVELS);
  const h: number = heightPx + headerDrop;
  const span: number = Math.max(1, h);
  const out: Band[] = [];
  let y0: number = 0;
  let level: number = top;
  for (let y = 0; y <= h; y++) {
    const a: number = y === h ? -1
      : top + Math.trunc((0 - top) * Math.min(Math.max(y, 0), span) / span);
    if (a !== level) {
      if (y > y0) {
        out.push(new Band(y0 - headerDrop, y - headerDrop, level));
      }
      y0 = y;
      level = a;
    }
  }
  return out;
}

/**
 * `blendPx(d, s, a)` — Ground.kt:46-52: red/blue and green of `d` lerped towards
 * `s` by `a / 256`, the alpha byte untouched.
 */
export function blendPx(d: number, s: number, a: number): number {
  const rb: number = d & RB;
  const g: number = d & GREEN;
  const rbOut: number = (rb + (((((s & RB) - rb) & U32) * a & U32) >>> SHIFT)) & RB;
  const gOut: number = (g + (((((s & GREEN) - g) & U32) * a & U32) >>> SHIFT)) & GREEN;
  return rbOut | gOut;
}

/** `ground(gray, black)` — Ground.kt:54: the scheme picks the backdrop's grey. */
function ground(gray: number, black: number): number {
  return Ink.scheme === Scheme.Black ? black : gray;
}

/**
 * `DrawScope.pageGround(bands, accent, leave, arrive)` — Ground.kt:75-87.
 *
 * A page whose bands hold no level owns no backdrop and draws nothing; the
 * host's own background is what shows. Otherwise the background covers the
 * canvas from the first band's top (never below 0) down, and every band with a
 * level gets one full-width rect in the accent-tinted grey, faded by `leave`
 * towards and by `arrive` away from that colour.
 *
 * @param w the page box's width, `size.width` in the original
 * @param h the page box's height, `size.height` in the original
 */
// 每帧每个 grounded 页面都会走 pageGround；复用模块级 Brush / Rect，避免逐帧堆分配。
const groundBackBrush: drawing.Brush = new drawing.Brush();
const groundBandBrush: drawing.Brush = new drawing.Brush();
const groundRect: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };

export function pageGround(canvas: drawing.Canvas, w: number, h: number, bands: Band[],
  accent: number, leave: number, arrive: number): void {
  let any = false;
  for (let i = 0; i < bands.length; i++) {
    if (bands[i].level > 0) {
      any = true;
      break;
    }
  }
  if (!any) {
    return;
  }
  const top: number = Math.min(0, bands[0].y0);
  groundBackBrush.setColor(Ink.BG);
  canvas.attachBrush(groundBackBrush);
  groundRect.left = 0;
  groundRect.top = top;
  groundRect.right = w;
  groundRect.bottom = h;
  canvas.drawRect(groundRect);
  canvas.detachBrush();
  const over: number = accent;
  const la: number = roundToInt(leave * LEVELS);
  const aa: number = roundToInt(arrive * LEVELS);
  const base: number = ground(Tok.color_bg, Tok.color_black);
  for (let i = 0; i < bands.length; i++) {
    const b = bands[i];
    if (b.level <= 0) {
      continue;
    }
    const g: number = blendPx(base, over, b.level);
    groundBandBrush.setColor((blendPx(blendPx(base, g, la), g, aa) | OPAQUE) >>> 0);
    groundRect.left = 0;
    groundRect.top = b.y0;
    groundRect.right = w;
    groundRect.bottom = b.y1;
    canvas.attachBrush(groundBandBrush);
    canvas.drawRect(groundRect);
    canvas.detachBrush();
  }
}

/**
 * `navBand(s)`: the navigation band at the foot of the window.
 *
 * The original is `Edges(0, px(s.stdContentBottom, s.stdPpu), s.widthPx,
 * s.heightPx)`, so the band starts at the standard content bottom scaled by the
 * standard ppu and reaches the window's bottom edge.
 */
export function navBand(s: Scale): Edges {
  return new Edges(0, px(s.stdContentBottom, s.stdPpu), s.widthPx, s.heightPx);
}
