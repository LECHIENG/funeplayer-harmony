// Ported 1:1 from kit/kit/.../stack/MovePaint.kt (GPL-3.0-or-later), lines 51-330:
// the value types the transition painter passes around, the two paint
// interfaces, and the row/band helpers that turn a page into clipped bands.
//
// Three conventions differ from the original, on purpose:
//
//   * `rec: DrawRecord?` is gone. The recorder only fed the original's
//     transition recorder, which nothing on this side reads back (see the
//     header of HomeDraw.ets / NpDraw.ets), so every helper here takes the
//     canvas and nothing else. `name: String` went with it — it was the
//     recorder's label.
//   * `DrawScope` receivers become an explicit `canvas: drawing.Canvas`
//     argument, and `with(p) { row(...) }` becomes `p.row(canvas, ...)`.
//   * An ArkTS interface cannot carry default bodies, so `HomePaint` and
//     `PagePaint` are abstract classes with the same defaults the Kotlin
//     interfaces declare. Every `val` becomes a getter method, because the
//     subclasses are plain classes driven by one frame pump.
//
// Alpha follows kit/Alpha.ets: the drawing canvas wants 0-255.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { Tok } from '../../gen/Tok';
import { Scale, px } from '../Fonts';
import { Edges } from '../Edges';
import { Chrome } from '../Chrome';
import { Ink } from '../np/NpDraw';
import { Word } from '../text/Words';
import { drawWord } from '../text/Draw';
import { NpLeave, Part } from '../motion/PageMove';
import { lerp } from '../motion/Motion';
import { alpha255 } from '../Alpha';
import { PageKind } from './PageStack';

const HALF = 2.0;
const FX = 65536.0;

/** `Bands`: the rows of a page, as band tops `y` plus a per-band `dy` offset. */
export class Bands {
  readonly first: number;
  readonly y: number[];
  readonly dy: number[];
  readonly dx: number;

  constructor(first: number, y: number[], dy: number[], dx: number) {
    this.first = first;
    this.y = y;
    this.dy = dy;
    this.dx = dx;
  }
}

/** `Place`: where a lifted page sits — scale `s` about (`xa`, `ya`), then (`dx`, `dy`). */
export class Place {
  readonly s: number;
  readonly dx: number;
  readonly dy: number;
  readonly xa: number;
  readonly ya: number;

  constructor(s: number, dx: number, dy: number, xa: number, ya: number) {
    this.s = s;
    this.dx = dx;
    this.dy = dy;
    this.xa = xa;
    this.ya = ya;
  }

  /** The identity place: no scale, no shift. */
  static rest(): Place {
    return new Place(1, 0, 0, 0, 0);
  }
}

/** Which `Content` a value is; the sealed interface becomes a tag. */
export enum ContentKind {
  Rest,
  Zoom,
  Rows,
  Frozen,
  Lift,
}

/**
 * `Content`: how a page's rows are drawn this frame. The Kotlin sealed
 * interface becomes one class with a `kind` tag and the union of the fields,
 * built through the same factories the original declares.
 */
export class Content {
  readonly kind: ContentKind;
  /** `Zoom.s` and `Rows.sy`. */
  readonly s: number;
  /** `Zoom.origin`. */
  readonly ox: number;
  readonly oy: number;
  /** `Rows.ya` and `Rows.dx`. */
  readonly ya: number;
  readonly dx: number;
  /** `Frozen.bands` and `Lift.bands`. */
  readonly bands: Bands | null;
  /** `Lift.at`. */
  readonly at: Place;
  /** `Lift.cut`: null means no cut. */
  readonly cut: number | null;
  readonly tail: number;
  readonly barX: number;
  readonly lineTop: number;

  constructor(kind: ContentKind, s: number, ox: number, oy: number, ya: number, dx: number,
    bands: Bands | null, at: Place, cut: number | null, tail: number, barX: number, lineTop: number) {
    this.kind = kind;
    this.s = s;
    this.ox = ox;
    this.oy = oy;
    this.ya = ya;
    this.dx = dx;
    this.bands = bands;
    this.at = at;
    this.cut = cut;
    this.tail = tail;
    this.barX = barX;
    this.lineTop = lineTop;
  }

  static rest(): Content {
    return new Content(ContentKind.Rest, 1, 0, 0, 0, 0, null, Place.rest(), null, 0, Number.MAX_VALUE, -1);
  }

  static zoom(s: number, ox: number, oy: number): Content {
    return new Content(ContentKind.Zoom, s, ox, oy, 0, 0, null, Place.rest(), null, 0, Number.MAX_VALUE, -1);
  }

  static rows(sy: number, ya: number, dx: number): Content {
    return new Content(ContentKind.Rows, sy, 0, 0, ya, dx, null, Place.rest(), null, 0, Number.MAX_VALUE, -1);
  }

  static frozen(bands: Bands): Content {
    return new Content(ContentKind.Frozen, 1, 0, 0, 0, 0, bands, Place.rest(), null, 0, Number.MAX_VALUE, -1);
  }

  static lift(bands: Bands | null, at: Place, cut: number | null, tail: number = 0,
    barX: number = Number.MAX_VALUE, lineTop: number = -1): Content {
    return new Content(ContentKind.Lift, 1, 0, 0, 0, 0, bands, at, cut, tail, barX, lineTop);
  }
}

/** `WordSide`: a word flying between a row and the header, and where it is. */
export class WordSide {
  readonly text: string;
  readonly s: number;
  readonly look: number;
  readonly x: number;
  readonly y: number;
  readonly pivot: number;
  readonly header: boolean;
  readonly word: Word;

  constructor(text: string, s: number, look: number, x: number, y: number, pivot: number,
    header: boolean, word: Word) {
    this.text = text;
    this.s = s;
    this.look = look;
    this.x = x;
    this.y = y;
    this.pivot = pivot;
    this.header = header;
    this.word = word;
  }

  /** `MovePaint.kt`'s private `WordSide.at(drop)`: the same word, `drop` px lower. */
  at(drop: number): WordSide {
    return new WordSide(this.text, this.s, this.look, this.x, this.y + drop, this.pivot, this.header, this.word);
  }
}

/** `TileHide`: an album tile the painter must not draw, and whether its ring goes too. */
export class TileHide {
  readonly album: number;
  readonly ring: boolean;

  constructor(album: number, ring: boolean) {
    this.album = album;
    this.ring = ring;
  }
}

/** One entry of `NpBands.bands`: the band box and the NP part that owns it. */
export class EdgePart {
  readonly box: Edges;
  readonly part: Part;

  constructor(box: Edges, part: Part) {
    this.box = box;
    this.part = part;
  }
}

/** `NpBands`: the bands the now-playing page splits into while it leaves. */
export class NpBands {
  readonly form: NpLeave;
  readonly bands: EdgePart[];

  constructor(form: NpLeave, bands: EdgePart[]) {
    this.form = form;
    this.bands = bands;
  }
}

/** `KeyTile`: the home key tile, and how far it has reached. */
export class KeyTile {
  readonly reach: number;
  readonly tile: Edges | null;

  constructor(reach: number, tile: Edges | null) {
    this.reach = reach;
    this.tile = tile;
  }
}

/** `HomeMove`: the home menu's look during a move. */
export class HomeMove {
  readonly items: number;
  readonly sel: number;
  readonly selAlpha: number;
  readonly sub: number;
  readonly off: number;
  readonly watermark: boolean;

  constructor(items: number, sel: number, selAlpha: number, sub: number, off: number,
    watermark: boolean = true) {
    this.items = items;
    this.sel = sel;
    this.selAlpha = selAlpha;
    this.sub = sub;
    this.off = off;
    this.watermark = watermark;
  }
}

/** `HomePaint`: what the home menu can draw for the transition painter. */
export abstract class HomePaint {
  abstract quickplay(): boolean;

  abstract peekAlpha(at: number): number;

  abstract baseline(item: number): number;

  abstract peek(canvas: drawing.Canvas, alpha: number, now: number): void;

  abstract home(canvas: drawing.Canvas, look: HomeMove, now: number): void;

  frontPane(): Edges | null {
    return null;
  }

  front(canvas: drawing.Canvas, now: number): void {
  }

  frontPeek(canvas: drawing.Canvas, alpha: number, now: number): void {
  }

  itemWord(item: number): Word | null {
    return null;
  }

  keyTile(): KeyTile | null {
    return null;
  }

  peekRect(): Edges | null {
    return null;
  }
}

let tileBrushRef: drawing.Brush | null = null;

function tileBrush(): drawing.Brush {
  if (tileBrushRef === null) {
    tileBrushRef = new drawing.Brush();
    tileBrushRef.setColor(Ink.TILE);
  }
  return tileBrushRef;
}

/** `PagePaint`: what a page can draw for the transition painter. */
export abstract class PagePaint {
  abstract chrome(): Chrome | null;

  abstract header(): Word | null;

  abstract item(): number;

  abstract grounded(): boolean;

  abstract kind(): PageKind;

  abstract top(): number;

  abstract bottom(): number;

  abstract count(): number;

  scroll(): number {
    return 0;
  }

  /** 列表超滚位移（px）；FuneList 的 `translationY = -touch.over`，行坐标统一减它。 */
  over(): number {
    return 0;
  }

  above(): number {
    return 0;
  }

  abstract rowY(i: number): number;

  abstract ground(canvas: drawing.Canvas, leave: number, arrive: number): void;

  abstract row(canvas: drawing.Canvas, i: number, y: number, now: number): void;

  wordSide(pivot: boolean): WordSide | null {
    return null;
  }

  rowSide(row: number): WordSide | null {
    return null;
  }

  hideRow(row: number): void {
  }

  tapsRow(): boolean {
    return true;
  }

  nowPlaying(): boolean {
    return false;
  }

  queue(): boolean {
    return false;
  }

  albumCol(): boolean {
    return false;
  }

  tileRect(album: number): Edges | null {
    return null;
  }

  tile(canvas: drawing.Canvas, album: number, side: number, cx: number, cy: number, alpha: number): void {
    const h = side / HALF;
    const brush = tileBrush();
    brush.setAlpha(alpha255(alpha));
    canvas.save();
    canvas.attachBrush(brush);
    canvas.drawRect(cx - h, cy - h, cx + h, cy + h);
    canvas.detachBrush();
    canvas.restore();
  }

  thumbRect(row: number): Edges | null {
    return null;
  }

  hide(h: TileHide | null): void {
  }

  pivotRow(): Edges | null {
    return null;
  }

  lineBand(): Edges | null {
    return null;
  }

  pivotRowInk(canvas: drawing.Canvas): void {
  }

  thumbFade(at: number): number {
    return 0;
  }

  thumb(canvas: drawing.Canvas, fade: number): void {
  }

  rest(canvas: drawing.Canvas, now: number): void {
    restRows(canvas, this, now);
  }

  content(canvas: drawing.Canvas, c: Content, now: number, fade: number = 0): void {
    contentRows(canvas, this, c, now, fade);
  }

  bands(canvas: drawing.Canvas, b: Bands, now: number): void {
    bandRows(canvas, this, b, now);
  }

  npPart(canvas: drawing.Canvas, part: Part, now: number): void {
    if (part === Part.NpIn) {
      this.content(canvas, Content.rest(), now);
    }
    if (part === Part.NpOut) {
      this.content(canvas, Content.rest(), now);
    }
  }

  npStillRing(canvas: drawing.Canvas, now: number): void {
    this.npPart(canvas, Part.NpRing, now);
  }

  npRing(): Edges | null {
    return null;
  }

  npLeaveBands(): NpBands | null {
    return null;
  }

  npArtTop(): number {
    return -1;
  }
}

// ---------------------------------------------------------------- canvas scope

// 逐帧绘制会反复构造 Rect / Brush（转场一帧上百次），模块级复用对象，
// clipRect / saveLayer 都是同步读取参数，嵌套调用也不会互相污染已生效的裁剪。
const clipScratch: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };
const layerBrushScratch: drawing.Brush = new drawing.Brush();
const layerRectScratch: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };
const spriteRectScratch: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };

/** `DrawRecord.kt`'s `clipped`: clip to a rect, run, restore. */
export function clipped(canvas: drawing.Canvas, x0: number, y0: number, x1: number, y1: number,
  block: () => void): void {
  clipScratch.left = x0;
  clipScratch.top = y0;
  clipScratch.right = x1;
  clipScratch.bottom = y1;
  canvas.save();
  canvas.clipRect(clipScratch, drawing.ClipOp.INTERSECT, true);
  block();
  canvas.restore();
}

/** `DrawRecord.kt`'s `shifted`: translate, run, restore. */
export function shifted(canvas: drawing.Canvas, dx: number, dy: number, block: () => void): void {
  canvas.save();
  canvas.translate(dx, dy);
  block();
  canvas.restore();
}

/** `DrawRecord.kt`'s `zoomed`: scale `k` about (`x`, `y`), run, restore. */
export function zoomed(canvas: drawing.Canvas, k: number, x: number, y: number, block: () => void): void {
  canvas.save();
  canvas.translate(x, y);
  canvas.scale(k, k);
  canvas.translate(-x, -y);
  block();
  canvas.restore();
}

/**
 * `DrawRecord.kt`'s `layer`: draw `block` into a layer faded by `a`. A full
 * alpha skips the layer, exactly as the original does.
 */
export function layered(canvas: drawing.Canvas, a: number, block: () => void): void {
  // alpha 接近 1 时离屏层的可见差异已低于 1/255，直接原位画，省掉一次整屏 saveLayer。
  if (a >= 0.996) {
    block();
    return;
  }
  layerBrushScratch.setAlpha(alpha255(a));
  layerRectScratch.left = 0;
  layerRectScratch.top = 0;
  layerRectScratch.right = canvas.getWidth();
  layerRectScratch.bottom = canvas.getHeight();
  layersOpened = layersOpened + 1;
  canvas.saveLayer(layerRectScratch, layerBrushScratch);
  block();
  canvas.restore();
}

/** M4-m probe: how many full-canvas layers the frame opened, and its reset. */
let layersOpened: number = 0;

export function layersDrawn(): number {
  return layersOpened;
}

export function resetLayers(): void {
  layersOpened = 0;
}

/** `MovePaint.kt`'s private `placed`: a `Place`, with pixel-snapped shift at scale 1. */
export function placed(canvas: drawing.Canvas, at: Place, block: () => void): void {
  if (at.s === 1) {
    shifted(canvas, Math.round(at.dx), Math.round(at.dy), block);
  } else {
    shifted(canvas, at.dx, at.dy, () => {
      zoomed(canvas, at.s, at.xa, at.ya, block);
    });
  }
}

/** `MovePaint.kt`'s private `cut`: clip everything above `y`, or nothing when `y` is null. */
export function cut(canvas: drawing.Canvas, y: number | null, block: () => void): void {
  if (y === null) {
    block();
    return;
  }
  clipped(canvas, 0, 0, canvas.getWidth(), y, block);
}

// ------------------------------------------------------------------ row bands

export function rowTop(p: PagePaint, i: number): number {
  return p.rowY(i) - p.scroll() - p.over();
}

export function clipTopPx(p: PagePaint): number {
  return p.top() - p.above();
}

/** The first row whose bottom edge is below the clip top, or -1. */
export function firstOf(p: PagePaint): number {
  const t = clipTopPx(p);
  let lo = 0;
  let hi = p.count();
  while (lo < hi) {
    const m = (lo + hi) >>> 1;
    if (rowTop(p, m + 1) > t) {
      hi = m;
    } else {
      lo = m + 1;
    }
  }
  return lo < p.count() ? lo : -1;
}

/** The last row whose top edge is above the page bottom, or -1. */
export function lastOf(p: PagePaint): number {
  const f = firstOf(p);
  if (f < 0 || rowTop(p, f) >= p.bottom()) {
    return -1;
  }
  let lo = f;
  let hi = p.count() - 1;
  while (lo < hi) {
    const m = (lo + hi + 1) >>> 1;
    if (rowTop(p, m) < p.bottom()) {
      lo = m;
    } else {
      hi = m - 1;
    }
  }
  return lo;
}

/** Every visible row, clipped to the page's content box. */
export function restRows(canvas: drawing.Canvas, p: PagePaint, now: number): void {
  clipped(canvas, 0, clipTopPx(p), canvas.getWidth(), p.bottom(), () => {
    const f = firstOf(p);
    if (f >= 0) {
      const l = lastOf(p);
      for (let i = f; i <= l; i++) {
        p.row(canvas, i, rowTop(p, i), now);
      }
    }
  });
}

/** The rows below a lifted band, drawn so a scale-up does not end on a hard edge. */
export function tailRows(canvas: drawing.Canvas, p: PagePaint, hb: number, tail: number, now: number): void {
  const l = lastOf(p);
  if (l < 0) {
    return;
  }
  let i = l;
  while (i < p.count() && rowTop(p, i) < hb + tail) {
    if (rowTop(p, i + 1) > hb) {
      p.row(canvas, i, rowTop(p, i), now);
    }
    i++;
  }
}

/** `contentRows`: draw a page the way `c` says it is moving. */
export function contentRows(canvas: drawing.Canvas, p: PagePaint, c: Content, now: number,
  fade: number = 0): void {
  const w = canvas.getWidth();
  const h = canvas.getHeight();
  const bar = (): void => {
    if (fade > 0) {
      p.thumb(canvas, fade);
    }
  };
  switch (c.kind) {
    case ContentKind.Rest:
      p.rest(canvas, now);
      bar();
      break;
    case ContentKind.Zoom:
      zoomed(canvas, c.s, c.ox, c.oy, () => {
        p.rest(canvas, now);
        bar();
      });
      break;
    case ContentKind.Rows: {
      const b = bandsOf(p, c.s, c.ya, c.dx);
      if (b !== null) {
        p.bands(canvas, b, now);
      } else {
        p.rest(canvas, now);
      }
      break;
    }
    case ContentKind.Frozen:
      if (c.bands !== null) {
        p.bands(canvas, c.bands, now);
      }
      break;
    case ContentKind.Lift:
      cut(canvas, c.cut, () => {
        const b = c.bands;
        if (b === null) {
          placed(canvas, c.at, () => {
            if (c.lineTop >= 0) {
              clipped(canvas, 0, c.lineTop, w, h, () => {
                p.rest(canvas, now);
                bar();
              });
            } else {
              p.rest(canvas, now);
              bar();
            }
          });
          return;
        }
        const y0 = b.y[0];
        const y1 = b.y[b.y.length - 1];
        const bx = Math.min(c.barX, w);
        placed(canvas, c.at, () => {
          clipped(canvas, 0, y0, bx, y1, () => {
            if (b.first < 0) {
              p.rest(canvas, now);
            } else {
              p.bands(canvas, b, now);
            }
          });
        });
        if (c.tail > 0 && c.at.s !== 1) {
          clipped(canvas, 0, 0, w, y1, () => {
            placed(canvas, c.at, () => {
              clipped(canvas, 0, y1, bx, y1 + c.tail, () => {
                tailRows(canvas, p, y1, c.tail, now);
              });
            });
          });
        }
        if (bx < w) {
          clipped(canvas, bx, y0, w, y1, () => {
            bar();
          });
        }
      });
      break;
  }
}

/** `bandRows`: each row of `b` in its own clip, shifted by its own `dy`. */
export function bandRows(canvas: drawing.Canvas, p: PagePaint, b: Bands, now: number): void {
  const n = b.dy.length;
  const w = canvas.getWidth();
  const h = canvas.getHeight();
  for (let k = 0; k < n; k++) {
    const y0 = b.y[k] + b.dy[k];
    const y1 = k + 1 < n ? b.y[k + 1] + b.dy[k + 1] : Math.min(b.y[n] + b.dy[k], h);
    const dy = b.dy[k];
    clipped(canvas, 0, y0, w, y1, () => {
      shifted(canvas, b.dx, dy, () => {
        const i = b.first + k;
        p.row(canvas, i, rowTop(p, i), now);
      });
    });
  }
}

/** The band tops of the visible rows, or null when nothing is visible. */
export function bandTops(p: PagePaint): number[] | null {
  const f = firstOf(p);
  const l = lastOf(p);
  if (f < 0 || l < f) {
    return null;
  }
  const y: number[] = [];
  y.push(clipTopPx(p));
  for (let r = f + 1; r <= l; r++) {
    const t = rowTop(p, r);
    if (t > y[y.length - 1]) {
      y.push(t);
    }
  }
  y.push(Math.max(p.bottom(), y[y.length - 1] + 1));
  return y;
}

/** The visible rows as bands squeezed towards `ya` by `1 - sy`. */
export function bandsOf(p: PagePaint, sy: number, ya: number, dx: number): Bands | null {
  const y = bandTops(p);
  if (y === null) {
    return null;
  }
  const dy: number[] = [];
  for (let it = 0; it < y.length - 1; it++) {
    dy.push(Math.round((1 - sy) * (ya - y[it])));
  }
  return new Bands(firstOf(p), y, dy, dx);
}

/** The visible rows as bands at rest. */
export function bandsAt(p: PagePaint): Bands | null {
  const y = bandTops(p);
  if (y === null) {
    return null;
  }
  const dy: number[] = [];
  for (let it = 0; it < y.length - 1; it++) {
    dy.push(0);
  }
  return new Bands(firstOf(p), y, dy, 0);
}

function restBand(p: PagePaint): number[] {
  const t = clipTopPx(p);
  return [t, Math.max(p.bottom(), t + 1)];
}

/** The visible bands, or one empty band when the page shows nothing. */
export function bandsOrRest(p: PagePaint): Bands {
  const b = bandsAt(p);
  return b !== null ? b : new Bands(-1, restBand(p), [0], 0);
}

/** `foldWord`: lower-case the ASCII letters of `s`, leaving everything else alone. */
export function foldWord(s: string): string {
  let out = '';
  for (let i = 0; i < s.length; i++) {
    const c = s.charCodeAt(i);
    out += c >= 65 && c <= 90 ? String.fromCharCode(c + 32) : s.charAt(i);
  }
  return out;
}

/**
 * `WordLayer.kt`'s `sprite`: a word scaled about its own origin and clipped at
 * `bottom`, drawn in white at `alpha`.
 */
export function spriteWord(canvas: drawing.Canvas, brush: drawing.Brush, w: Word, scale: number,
  x: number, y: number, alpha: number, bottom: number): void {
  if (alpha <= 0) {
    return;
  }
  const k = Math.max(scale, 1 / FX);
  const h = canvas.getHeight();
  const b = Math.min(Math.max(bottom, 0), h);
  canvas.save();
  // 裁切底边在屏幕下沿或更低时无需裁剪，省一次 clip 的栅格化开销。
  if (b < h) {
    spriteRectScratch.left = 0;
    spriteRectScratch.top = 0;
    spriteRectScratch.right = canvas.getWidth();
    spriteRectScratch.bottom = b;
    canvas.clipRect(spriteRectScratch, drawing.ClipOp.INTERSECT, true);
  }
  canvas.translate(x, y);
  canvas.scale(k, k);
  brush.setColor(Ink.WHITE);
  brush.setAlpha(alpha255(alpha));
  drawWord(canvas, brush, w, 0, 0);
  canvas.restore();
}

/** `WordLayer.kt`'s `wordBottom`: where a flying word's clip bottom sits. */
export function wordBottom(s: Scale, y: number, scale: number, done: number, toHeader: boolean): number {
  const ext = px(s.board.pivotTop, s.stdPpu) - px(Tok.page_headerBaseline, s.stdPpu);
  return Math.round(lerp(s.heightPx + s.headerDrop, y + ext * scale, toHeader ? done : 1 - done));
}
