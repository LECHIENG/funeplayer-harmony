// Ported 1:1 from kit/kit/.../kit/Rows.kt (GPL-3.0-or-later), lines 172-228.
//
// This file holds the *measuring half* of list rows: `RowInk` carries every
// measured Word the painter will later draw, and `rowInk()` builds one from
// a RowModel + Scale. The *drawing half* (listRow / drawRow / letterTile /
// ring / glyph / wifi / arc) still lives in Rows.kt lines 255-336 and will
// port next to complete the slice.
//
// Fidelity notes.
//   * The Kotlin original takes a `TextMeasurer`, `FontFamily.Resolver`,
//     `Density` and `Covers?` — ArkTS `word()` (Words.ets:677) absorbs all of
//     those; we only need `role.cased` + a `TextFace` pair +
//     `s.board.fontHanMinPx`.
//   * `roleStyle(role, s, density, Ink.white)` in Kotlin creates a TextStyle;
//     ArkTS skips the TextStyle layer entirely — `faceOf(role, s, ppu)` builds
//     the needed `TextFace` directly and `word()` draws from that.
//   * The Kotlin `digits` HashMap caches the widest single-digit width across
//     roles/densities/ppu; the ArkTS equivalent uses a module-level Map keyed
//     by the three (roleRole, ppu, density-fallback — we fold ppu and density
//     into a single float key).
//   * `GlowText` / `Glow` / `glowClip` are stripped for this slice — HubPaint
//     doesn't pass them into the row painter until its glow pipeline ports.
//     RowInk exposes the fields as optional; drawRow (coming next) will
//     handle their absence.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Role, Roles, px, rolePx, roleFont } from './Fonts';
import type { Scale } from './Fonts';
import { Glow } from './Glow';
import { HomeGlowText } from './home/Home';
import { HomeTextGlow } from './home/HomeDraw';
import { Fonts } from './Fonts';
import { Rows, RowModel, RowKind, RingSpot } from './Rows';
import { Edges } from './Edges';
import { Layout, RowLines, pen64, pen64Px, penCeil, penFloor, penPx } from './Layout';
import { Word, word as wordMeasure, TextFace } from './text/Words';
import { drawWord } from './text/Draw';
import { drawRing, drawGlyph, drawArc } from './GlyphDraw';
import { Inks, ringPress, ringHalo } from './np/NpDraw';
import { RowTrack } from './np/ThumbFade';
import { Glyphs } from '../gen/Glyphs';
import { alpha255 } from './Alpha';
import { Tok } from '../gen/Tok';

const DIGITS = '0123456789';

/** One white ink pair for the press halo; `ringPress` never changes its colour. */
let haloInkRef: Inks | null = null;
let haloLogged: boolean = false;

function haloInks(): Inks {
  if (haloInkRef === null) {
    haloInkRef = new Inks();
  }
  return haloInkRef;
}

/**
 * `faceOf(role, s, ppu)` — one role's TextFace (file index, px size, em tracking).
 * Same pattern as HomeDraw.ets:73 / Quickplay.ets:103 / Chrome.ets:391 /
 * PlainPagePaint.ets:165.
 */
function f(v: number): number {
  return Math.fround(v);
}

function faceOf(r: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(r, s, ppu);
  const file = roleFont(r, s, ppu);
  return new TextFace(file, size, f(f(r.tracking) * f(ppu)) / size);
}

/** Cache key → widest single-digit width. */
const digitCache: Map<string, number> = new Map();

function widestDigitWidth(s: Scale, ppu: number): number {
  const countRole = Roles.listCount;
  const size = rolePx(countRole, s, ppu);
  const file = Fonts.file(countRole.weight);
  const key = `${file}|${Math.round(size)}|${Math.round(ppu)}`;
  const cached = digitCache.get(key);
  if (cached !== undefined) {
    return cached;
  }
  const face = faceOf(countRole, s, ppu);
  let w = 0;
  for (let i = 0; i < DIGITS.length; i++) {
    const dw = wordMeasure(DIGITS.charAt(i), countRole.cased, face, face, null, s.board.fontHanMinPx).width;
    if (dw > w) {
      w = dw;
    }
  }
  digitCache.set(key, w);
  return w;
}

/**
 * `measureRowText(t, role, s)` — module-level (no nesting). ArkTS forbids
 * nested functions (arkts-no-nested-funcs) so this one lives at file scope.
 */
function measureRowText(t: string, role: Role, s: Scale): Word {
  const face = faceOf(role, s, s.ppu);
  return wordMeasure(t, role.cased, face, face, null, s.board.fontHanMinPx);
}

/**
 * `RowInk` — everything one row painter needs: words, layout, rings.
 * Rows.kt:172-188.
 *
 * Omits glowText / glowClip (pipelined after glow port) and the explicit
 * `Ink.white` color (drawRow will hard-code white as the base, tinting only
 * for accent rows).
 */
export class RowInk {
  readonly r: RowModel;
  readonly primary: Word;
  readonly secondary: Word;
  readonly album: Word;
  readonly albumX64: number;
  readonly number: Word;
  readonly trailing: Word;
  readonly lines: RowLines;
  readonly right: number;
  readonly trailingX64: number;
  readonly primaryRight: number;
  readonly spot: RingSpot | null;
  readonly spotFocused: RingSpot | null;
  /** `glowText`: the words the press glow is silhouetted from — Rows.kt:225. */
  readonly glowText: HomeGlowText[];
  /** `glowClip`: the band the glow may cover, in row-local px — Rows.kt:226. */
  readonly glowClip: Edges;

  constructor(r: RowModel, primary: Word, secondary: Word, album: Word,
    albumX64: number, number: Word, trailing: Word, lines: RowLines,
    right: number, trailingX64: number, primaryRight: number,
    spot: RingSpot | null, spotFocused: RingSpot | null,
    glowText: HomeGlowText[], glowClip: Edges) {
    this.r = r;
    this.primary = primary;
    this.secondary = secondary;
    this.album = album;
    this.albumX64 = albumX64;
    this.number = number;
    this.trailing = trailing;
    this.lines = lines;
    this.right = right;
    this.trailingX64 = trailingX64;
    this.primaryRight = primaryRight;
    this.spot = spot;
    this.spotFocused = spotFocused;
    this.glowText = glowText;
    this.glowClip = glowClip;
  }
}

/**
 * `rowModelKey(r)`: every RowModel field `rowInk` and `listRow` bake into a
 * row's pixels, folded into one string — the content half of a row raster
 * cache key. The callers append their own draw state (focus, alpha, accent,
 * band geometry), so a row whose content changed misses the cache instead of
 * serving stale pixels. `rowModel` implementations answer with a fresh
 * RowModel on every call, so identity is worthless as a key — the fields
 * themselves are the key (HubModel.ets:714, QueueModel.ets:202).
 */
export function rowModelKey(r: RowModel): string {
  return `${r.kind}:${r.primary}:${r.secondary}:${r.album}:${r.number}:${r.trailing}`
    + `:${r.accent}:${r.bold}:${r.ring}:${r.ringBare}:${r.collection}:${r.song}`
    + `:${r.libSub}:${r.countLine}:${r.glyph.name}:${r.wifi}:${r.arc}:${r.level}`
    + `:${r.ringScale}:${r.art}:${r.appTile}:${r.hide}:${r.ringToggle}:${r.ringOn}`;
}

/**
 * `rowInk(r, s, accentOff)` — measure one RowModel to build a RowInk.
 * Rows.kt:190-228 (without TextMeasurer/FontFamily/Density/Covers args).
 *
 * Steps:
 *   1. choose the primary role (letterGlyph for divider, Rows.primaryRole for item)
 *   2. build a TextFace pair (bold when accent and not accentOff)
 *   3. measure primary → number (if not divider, not empty) → trailing → secondary → album
 *   4. build RowLines via Layout.row()
 *   5. compute number column indent, trailing right edge, primary right edge
 *   6. compute ring spots (focused + idle) if row.rings
 */
export function rowInk(r: RowModel, s: Scale, accentOff: boolean): RowInk {
  const ppu = s.ppu;
  const divider = r.kind === RowKind.Divider;

  // --- 1. choose the primary role -------------------------------------------
  const p: Role = divider ? Roles.letterGlyph : Rows.primaryRole(r);

  // --- 2. primary -----------------------------------------------------------
  const primary = measureRowText(r.primary, p, s);

  // --- 3. number column -----------------------------------------------------
  let number: Word;
  let digit = 0;
  if (divider || r.number.length === 0) {
    number = Word.none;
  } else {
    digit = widestDigitWidth(s, ppu);
    number = measureRowText(r.number, Roles.listCount, s);
  }
  const number64 = r.number.length === 0 ? 0 : Layout.numberColumn64(s, r.number.length, pen64Px(digit));

  // --- 4. RowLines + right edge ---------------------------------------------
  const lines = Layout.row(s, 0, r.collection, r.bold, r.countLine,
    r.secondary.length > 0, r.ring, number64, r.appTile, r.song);
  const right = Rows.right(s);

  // --- 5. trailing ----------------------------------------------------------
  const trailing = divider ? Word.none : measureRowText(r.trailing, Roles.listCount, s);
  const trailingX64 = r.trailing.length === 0 ? 0 :
    Rows.trailingX64(s, pen64Px(trailing.width));

  // --- 6. primary right edge (clips the primary text) -----------------------
  const primaryRight = r.trailing.length === 0 ? right :
    penFloor(trailingX64) - Math.round(Tok.gutter * ppu);

  // --- 7. secondary (sub-line) ----------------------------------------------
  const secondary = divider ? Word.none :
    (r.secondary.length === 0 ? Word.none : measureRowText(r.secondary, Rows.secondaryRole(r), s));

  // --- 8. album (song rows with album) ---------------------------------------
  let album: Word;
  let albumX64 = 0;
  if (divider || !r.song || r.album.length === 0) {
    album = Word.none;
  } else {
    album = measureRowText(r.album, Rows.secondaryRole(r), s);
    if (r.secondary.length > 0) {
      albumX64 = pen64Px(secondary.inkRight) + pen64(Tok.gutter, ppu) - pen64Px(album.inkLeft);
    }
  }

  // --- 9. ring spots -------------------------------------------------------
  const spot = r.ring ? Rows.ring(s, 0, r, false) : null;
  const spotFocused = r.ring ? Rows.ring(s, 0, r, true) : null;

  return new RowInk(r, primary, secondary, album, albumX64, number, trailing,
    lines, right, trailingX64, primaryRight, spot, spotFocused,
    [new HomeGlowText(primary, lines.titleX64, lines.title, rolePx(p, s, ppu))],
    new Edges(lines.titleX, 0, primaryRight, lines.pitch));
}

// ============== Drawing half ================================================
//
// Port of Rows.kt lines 162-168 (fill + letterTile) and 255-336 (listRow).
//
// All colours come from Tok.color_*; the Kotlin original has them behind
// `Ink.*` which was a small Compose Color object. ArkGraphics2D uses ints.
//
// Three small helpers first:
//   fillRect  — fill a Edges with a color+alpha
//   clipRect  — clip canvas to a Edges
//   tileBg    — draw a letter tile's background + border for divider rows.

/** White fill brush, attached/detached per drawWord call. */
const WHITE_BRUSH = 0xFFFFFFFF;
const WHITE_PEN = 0xFFFFFFFF;

// 列表每帧要画十几行，每行原先 new 5~8 个 Brush/Pen/Rect/Path。
// 绘制调用是同步顺序执行的，模块级复用这些绘制对象，避免高刷下列表滚动时的堆分配。
const rowFillBrush: drawing.Brush = new drawing.Brush();
const rowClipBox: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };
const rowPenScratch: drawing.Pen = new drawing.Pen();
const rowTextBrush: drawing.Brush = new drawing.Brush();
const pressGlowBrush: drawing.Brush = new drawing.Brush();
pressGlowBrush.setColor(WHITE_BRUSH);
const pressGlowBox: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };
const pressGlowLayer: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };

/** `fillRect(canvas, rect, color, alpha)` — fill a rectangle using common2D.Rect. */
function fillRect(canvas: drawing.Canvas, r: Edges, color: number, alpha: number): void {
  rowFillBrush.setColor(color);
  rowFillBrush.setAlpha(alpha255(alpha));
  rowClipBox.left = r.x0;
  rowClipBox.top = r.y0;
  rowClipBox.right = r.x1;
  rowClipBox.bottom = r.y1;
  canvas.save();
  canvas.attachBrush(rowFillBrush);
  canvas.drawRect(rowClipBox);
  canvas.detachBrush();
  canvas.restore();
}

/** `applyClip(canvas, rect)` — INTERSECT clip. Don't forget canvas.restore() afterwards. */
function applyClip(canvas: drawing.Canvas, r: Edges): void {
  rowClipBox.left = Math.trunc(r.x0);
  rowClipBox.top = Math.trunc(r.y0);
  rowClipBox.right = Math.trunc(r.x1);
  rowClipBox.bottom = Math.trunc(r.y1);
  canvas.clipRect(rowClipBox, drawing.ClipOp.INTERSECT, true);
}

/** 同上，省掉调用点创建临时 Edges 对象。 */
function applyClip4(canvas: drawing.Canvas, x0: number, y0: number, x1: number, y1: number): void {
  rowClipBox.left = Math.trunc(x0);
  rowClipBox.top = Math.trunc(y0);
  rowClipBox.right = Math.trunc(x1);
  rowClipBox.bottom = Math.trunc(y1);
  canvas.clipRect(rowClipBox, drawing.ClipOp.INTERSECT, true);
}

/** `letterTile(canvas, t, bw, borderAlpha, ppu)` — divider letter tile (bg + border). */
function letterTile(canvas: drawing.Canvas, t: Edges, bw: number, borderAlpha: number, ppu: number): void {
  // bg = Ink.bg = scheme-dependent; Dark = Tok.color_bg = 0xFF111111
  fillRect(canvas, t, Tok.color_bg, 1.0);
  const borderColor = Tok.color_pageHeader; // Ink.white
  const rects = Rows.letterBorder(t, Math.round(bw));
  for (let i = 0; i < rects.length; i++) {
    fillRect(canvas, rects[i], borderColor, borderAlpha);
  }
}

/** `RowGlow` (Rows.kt:253): the glow that follows this row's press, and its level. */
export class RowGlow {
  readonly glow: Glow;
  readonly level: number;

  constructor(glow: Glow, level: number) {
    this.glow = glow;
    this.level = level;
  }
}

/**
 * One text-glow mask cache per `Glow` slot, as Glow.kt keeps `sigTexts` / `mask`
 * on the Glow itself. Rows are re-measured every frame, so the cache has to key
 * on the glow's text content (HomeDraw's `sameTexts` compares it) rather than on
 * the Word identity a one-off measurement would give.
 */
const rowGlowMasks: Map<Glow, HomeTextGlow> = new Map();

function glowMaskState(g: Glow): HomeTextGlow {
  let state = rowGlowMasks.get(g);
  if (state === undefined) {
    state = new HomeTextGlow();
    rowGlowMasks.set(g, state);
  }
  return state;
}

/**
 * `pressGlow(g, texts, clip, ppu, level)` — Glow.kt:279-286.
 *
 * The mask is the row's primary word rasterised in white, dilated and blurred;
 * it is drawn under the word, clipped to the row band widened by the dilate on
 * the left only (`clip.x0 - pad`, Glow.kt:283).
 *
 * Exported because `jumpGridDraw` (JumpGrid.kt:289) draws the jump grid's letter
 * glow through this same function.
 *
 * The alpha rides on a layer: ArkGraphics2D's `drawImage` takes no paint, so an
 * attached brush does not fade the bitmap — NpBackdrop.ets:256-263 layers for
 * the same reason.
 */
export function pressGlow(canvas: drawing.Canvas, g: Glow, texts: HomeGlowText[], clip: Edges,
  ppu: number, level: number): void {
  if (texts.length === 0 || level <= 0) {
    return;
  }
  const m = glowMaskState(g).mask(g, texts, clip, ppu);
  if (m === null) {
    return;
  }
  const pad = px(g.dilate, ppu) + px(g.blur, ppu);
  pressGlowBrush.setColor(WHITE_BRUSH);
  pressGlowBrush.setAlpha(alpha255(Math.min(1.0, g.alpha * level)));
  canvas.save();
  pressGlowBox.left = clip.x0 - pad;
  pressGlowBox.top = clip.y0;
  pressGlowBox.right = clip.x1;
  pressGlowBox.bottom = clip.y1;
  canvas.clipRect(pressGlowBox, drawing.ClipOp.INTERSECT, true);
  // Glow masks are rasterised at 1/GLOW_SCALE resolution; m.x/m.y are in mask
  // pixels, so scale the canvas before drawing the image (HomeDraw.drawGlowMask
  // does the same). Without this the mask lands at quarter size in the corner
  // instead of under the pressed row.
  if (m.scale !== 1) {
    canvas.scale(m.scale, m.scale);
  }
  const size = m.image.getImageInfoSync().size;
  pressGlowLayer.left = m.x;
  pressGlowLayer.top = m.y;
  pressGlowLayer.right = m.x + size.width;
  pressGlowLayer.bottom = m.y + size.height;
  canvas.saveLayer(pressGlowLayer, pressGlowBrush);
  canvas.drawImage(m.image, m.x, m.y);
  canvas.restore();
  canvas.restore();
}

/**
 * `listRow` — port of Rows.kt DrawScope.listRow (lines 255-336).
 *
 * Draw order for an item row:
 *   1. ring slot (art cover OR tile placeholder OR empty ring + glyph)
 *   2. track number (left of titleX, not on song rows)
 *   3. trailing (right edge, always if present)
 *   4. primary title (clipped to titleX64..primaryRight)
 *   5. secondary (sub-line, below)
 *   6. album (song rows with album, beside secondary)
 *
 * For divider rows: letter tile bg + border, then letter word centred.
 *
 * @param canvas      the draw surface
 * @param ink         measured RowInk from rowInk()
 * @param s           resolved scale
 * @param rowTopPx    absolute row top, in device pixels (HubPagePaint passes this)
 * @param focused     row is focused → ring stroke thickens
 * @param artPixelMap optional cover bitmap for rows with art=true
 * @param focusShown  focus ring is explicitly shown (tinted accent)
 * @param ringLit     ring press halo progress (0..1) — Rows.kt:296-299
 * @param alpha       the row's own alpha — Rows.kt:321, it only rides the primary word
 * @param accent      the accent colour an accent row's primary is tinted with
 * @param glow        the press glow, or null when this row has none — Rows.kt:263
 */
export function listRow(canvas: drawing.Canvas, ink: RowInk, s: Scale, rowTopPx: number,
  focused: boolean, artPixelMap: image.PixelMap | null = null,
  focusShown: boolean = false, ringLit: number = 0,
  alpha: number = 1.0, accent: number = WHITE_BRUSH,
  glow: RowGlow | null = null, accentOff: boolean = true): void {
  const r = ink.r;
  const ppu = s.ppu;
  const h = Rows.pitch(s, r.collection, r.song);
  const spot = focused ? ink.spotFocused : ink.spot;
  const pen = rowPenScratch;
  pen.setColor(WHITE_PEN);
  const brush = rowTextBrush;
  brush.setColor(WHITE_BRUSH);
  brush.setAlpha(255);

  // ---------------------------------------------------------------
  // Divider row: letter tile + letter word
  // ---------------------------------------------------------------
  if (r.kind === RowKind.Divider) {
    const tileW = Math.round(ink.primary.width);
    const tile = Rows.divider(s, rowTopPx, r.collection, tileW, r.appTile, r.song);
    letterTile(canvas, tile, Rows.dividerBorder(s, focused), Rows.dividerAlpha(focused), ppu);
    canvas.save();
    applyClip4(canvas, 0, rowTopPx, canvas.getWidth(), rowTopPx + h);
    const letterRight = Rows.letterRight(tile, s);
    const letterBase = Rows.letterBaseline(tile, s);
    drawWord(canvas, brush, ink.primary, letterRight - ink.primary.width, letterBase);
    canvas.restore();
    return;
  }

  // ---------------------------------------------------------------
  // Item row — three drawing groups
  // ---------------------------------------------------------------

  // --- Group A: ring slot (cover art OR tile placeholder OR empty ring + glyph)
  if (spot !== null) {
    const slot = Rows.artSlot(spot);
    // Offset the ring/spot coordinates by rowTopPx (rowInk measured with top=0)
    const cyAbs = spot.cy + rowTopPx;
    if (r.art) {
      if (artPixelMap !== null) {
        canvas.save();
        applyClip(canvas, slot);
        // ArkGraphics2D Canvas.drawImage only takes 3 args (pm, x, y); no w/h variant.
        // Caller is expected to feed a pre-scaled PixelMap matching the slot size.
        canvas.drawImage(artPixelMap, slot.x0, slot.y0);
        canvas.restore();
      } else {
        // Tile placeholder
        fillRect(canvas, slot, Tok.color_tile, 1.0);
      }
    } else {
      const d = r.ringScale !== 1 ? Math.round(spot.d * r.ringScale) : spot.d;
      const stroke = Math.max(1, Math.round(spot.stroke * d / spot.d));
      // Rows.kt:296-299: the press halo is drawn around the ring before the row is
      // clipped to its own band, so it may spill a `ringHalo` margin outside it.
      if (ringLit > 0) {
        const g = ringHalo(spot.d);
        if (!haloLogged) {
          haloLogged = true;
          hilog.info(0x0F0E, 'FuneShell', 'rows halo: d=%{public}d stroke=%{public}d g=%{public}d '
            + 'lit=%{public}s cx=%{public}d cy=%{public}d', spot.d, spot.stroke, g,
            ringLit.toFixed(3), spot.cx, cyAbs);
        }
        canvas.save();
        applyClip4(canvas, -g, rowTopPx - g, canvas.getWidth() + g, rowTopPx + h + g);
        ringPress(canvas, haloInks(), spot.d, spot.stroke, spot.cx, cyAbs, ringLit);
        canvas.restore();
      }
      if (!r.ringBare) {
        drawRing(canvas, pen, spot.cx, cyAbs, d, stroke, spot.alpha);
      }
      const half = d / 2;
      if (r.wifi) {
        // Glyphs.wifi not defined; hub rows with wifi are rare — draw a disc as stand-in.
        drawGlyph(canvas, brush, pen, Glyphs.wifiDot, spot.cx, cyAbs, half, spot.alpha);
      } else {
        drawGlyph(canvas, brush, pen, r.glyph, spot.cx, cyAbs, half, spot.alpha);
      }
      if (r.arc > 0) {
        drawArc(canvas, pen, spot.cx, cyAbs, d, stroke, Tok.ringArcStart, r.arc, 1.0);
      }
    }
  }

  // --- Group B: number (left of titleX, only on non-song rows)
  if (r.number.length > 0 && !r.song) {
    canvas.save();
    applyClip4(canvas, 0, rowTopPx, canvas.getWidth(), rowTopPx + h);
    // Rows.kt:309: the number sits at the hub edge in px (`penPx(pen64(...))`) and
    // rides the count role's alpha, not the row's.
    brush.setColor(WHITE_BRUSH);
    brush.setAlpha(alpha255(Roles.listCount.alpha));
    drawWord(canvas, brush, ink.number, penPx(pen64(Tok.hubEdge, ppu)),
      rowTopPx + ink.lines.title);
    canvas.restore();
  }

  // --- Group C: trailing (right-aligned)
  if (r.trailing.length > 0) {
    canvas.save();
    applyClip4(canvas, 0, rowTopPx, canvas.getWidth(), rowTopPx + h);
    // Rows.kt:314: the trailing word is in the count role's alpha.
    brush.setColor(WHITE_BRUSH);
    brush.setAlpha(alpha255(Roles.listCount.alpha));
    drawWord(canvas, brush, ink.trailing, penFloor(ink.trailingX64),
      rowTopPx + ink.lines.title);
    canvas.restore();
  }

  // --- Group D: primary title (clipped)
  const clipL = penFloor(ink.lines.titleX64);
  const primaryBase = rowTopPx + ink.lines.title;
  // Rows.kt:318: the glow sits under the primary word and inside the row band.
  // The hub measures with `accentOff = false` (HubPagePaint's
  // `rowInk(rm, this.s, false)`), so an accent row never wears a press glow
  // there; the lists page keeps the Kotlin default `true`.
  if (glow !== null && !r.hide && (!r.accent || accentOff)) {
    canvas.save();
    canvas.translate(0, rowTopPx);
    pressGlow(canvas, glow.glow, ink.glowText, ink.glowClip, ppu, glow.level);
    canvas.restore();
  }
  // Rows.kt:321: an accent row is tinted and stays opaque while focus is not shown
  // (or the row carries a ring); every other row rides `alpha`.
  brush.setColor(r.accent ? accent : WHITE_BRUSH);
  brush.setAlpha(alpha255(r.accent && (!focusShown || r.ring) ? 1.0 : alpha));
  canvas.save();
  applyClip4(canvas, clipL, rowTopPx, ink.primaryRight, rowTopPx + h);
  drawWord(canvas, brush, ink.primary, clipL, primaryBase);
  canvas.restore();

  // --- Group E: secondary sub-line
  if (r.secondary.length > 0) {
    const sa = r.libSub && !r.song ? Roles.listLibSecondary.alpha : Rows.secondaryRole(r).alpha;
    canvas.save();
    applyClip4(canvas, clipL, rowTopPx, ink.right, rowTopPx + h);
    brush.setColor(WHITE_BRUSH);
    brush.setAlpha(255);
    drawWord(canvas, brush, ink.secondary, clipL, rowTopPx + ink.lines.sub);
    canvas.restore();
  }

  // --- Group F: album (song rows with album, beside secondary)
  if (ink.album.text.length > 0) {
    const albumX = penFloor(ink.lines.titleX64 + ink.albumX64);
    canvas.save();
    applyClip4(canvas, clipL, rowTopPx, ink.right, rowTopPx + h);
    brush.setColor(WHITE_BRUSH);
    brush.setAlpha(255);
    drawWord(canvas, brush, ink.album, albumX, rowTopPx + ink.lines.sub);
    canvas.restore();
  }
}

/** `RowWord` — Rows.kt:239: a row's title as a morph source. */
export class RowWord {
  readonly text: string;
  /** The title's pen x, in pen units (1/64 px). */
  readonly x64: number;
  /** The title's baseline, in px. */
  readonly base: number;
  readonly look: number;

  constructor(text: string, x64: number, base: number, look: number) {
    this.text = text;
    this.x64 = x64;
    this.base = base;
    this.look = look;
  }
}

/**
 * `listRowWord` — Rows.kt:241-251: the row's title as a morph source, or null
 * when the row may not be one — off the band, a divider, an accent row, an
 * empty title, or a title that runs past the row's right edge.
 */
export function listRowWord(t: RowTrack, top: number, bottom: number, row: number, grid: boolean,
  m: RowModel | null, ink: RowInk | null, s: Scale): RowWord | null {
  if (m === null || ink === null || grid || row < 0 || row >= t.count) {
    return null;
  }
  const y: number = top + t.topOf(row) - t.q;
  if (y < top || y + t.topOf(row + 1) - t.topOf(row) > bottom) {
    return null;
  }
  if (m.kind !== RowKind.Item || m.accent || m.primary.length === 0) {
    return null;
  }
  let right: number = Rows.right(s);
  if (m.trailing.length > 0) {
    right = penFloor(pen64Px(right) - pen64Px(ink.trailing.width)) - px(Tok.gutter, s.ppu);
  }
  const x64: number = ink.lines.titleX64;
  if (x64 + pen64Px(ink.primary.width) > pen64Px(right)) {
    return null;
  }
  return new RowWord(m.primary, x64, y + ink.lines.title, Rows.primaryRole(m).alpha);
}
