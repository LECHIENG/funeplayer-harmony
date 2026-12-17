// Ported 1:1 from kit/kit/.../kit/home/Home.kt (GPL-3.0-or-later).
//
// The drawing half of Home.kt, held back from the first port because it needs
// a TextMeasurer, a DrawScope and a Bitmap. Home.ets holds everything that
// decides a number; this file turns those numbers into pixels:
//   * measureHomeInk  = Home.kt's `homeInk` (the TextMeasurer shaper pass),
//   * drawHomeMenu    = Home.kt's `DrawScope.homeMenu`,
//   * HomeGlowCache   = Glow.kt's `pressGlow` raster half for text.
//
// Fidelity notes.
//   * Every coordinate the original passes as a Float is frounded here, and
//     the roundToInt calls that place words/rings round ties toward +Infinity
//     as Kotlin's roundToInt does. `pxf` reproduces Kotlin's Float multiply
//     before rounding (see Home.ets).
//   * TextMeasurer.word becomes Words.word(): role style, its regular-weight
//     fallback face, the CJK cover and the han-min-pixel floor are all passed,
//     exactly as NpMeasure.word does for the now-playing page.
//   * `word()` draws with `Ink.white` and the per-row alpha; drawWord ignores
//     alpha, so alpha rides on the brush exactly as NpDraw does.
//   * `DrawRecord rec` is dropped. In the original it only feeds the transition
//     recorder and nothing reads it back (see NpDraw's fidelity note).
//   * `pressGlow`'s ImageBitmap is a PixelMap here. The text is rasterised
//     offscreen in white, its alpha read back as coverage, dilated with the
//     same three-pass box blur GlowMath uses for the ring halo, then packed
//     into a white PixelMap and drawn under the rows.
//   * Glow.tune/mask/prepare/build keep their original signature-cache rule;
//     the original's `sigTexts`/`sigClip`/`sigPpu` are real fields here, not
//     inert as in Glow.ets's state-only port.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Glyphs } from '../../gen/Glyphs';
import { Tok } from '../../gen/Tok';
import { Metrics, Role, Roles, Scale, px, roleFont, rolePx } from '../Fonts';
import { Edges } from '../Edges';
import { pen64, pen64Px, penFloor, penCeil, penPx } from '../Layout';
import { drawGlyph, drawRing } from '../GlyphDraw';
import { alpha255 } from '../Alpha';
import { drawWord } from '../text/Draw';
import { Cover, TextFace, Word, word, glyphInks } from '../text/Words';
import { DIRECTION_DEFAULT_LEFT_TO_RIGHT } from '../text/Bidi';
import { Glow } from '../Glow';
import { Inks, ringPress, GlowMath } from '../np/NpDraw';
import type { HomeEntry } from './Home';
import {
  HomeGeo, HomeGlowText, HomeInk, HomeLook, HomeMenu, HomeRect, HomeRest,
  WATERMARK, homeSubDropOf, itemRect,
} from './Home';

const HALF = 2;
const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneShell';

/** How many press-glow masks one glow state keeps before it starts over. */
const KEPT_MASKS = 6;

function f(v: number): number {
  return Math.fround(v);
}

function pxf(u: number, ppu: number): number {
  return Math.round(f(f(u) * f(ppu)));
}

/** Kotlin's `(u * ppu).roundToInt()` in Float, matching Home.ets. */
function pxk(u: number, ppu: number): number {
  return Math.round(f(f(u) * f(ppu)));
}

// ------------------------------------------------------------- text ink

/**
 * One role's TextFace pair, resolved the same way NpMeasure.word resolves it:
 * the styled face is the role's font file at its rolePx, with the role's
 * tracking scaled by ppu, and the regular face is that same file (the port's
 * roles resolve to one Selawik weight at a time).
 */
function faceOf(r: Role, s: Scale, ppu: number): TextFace {
  const size = rolePx(r, s, ppu);
  const file = roleFont(r, s, ppu);
  // Kotlin's roleStyle hands Fonts.style a trackPx (role.tracking * ppu); the
  // TextStyle keeps it in sp and Words.kt reads it back with toPx(), so the
  // port's TextFace — whose track is em, like Android's Paint.letterSpacing —
  // takes trackPx / size. Passing px here scales the tracking by the size a
  // second time and lays the word out backwards.
  return new TextFace(file, size, f(f(r.tracking) * f(ppu)) / size);
}

/**
 * `homeInk(m, fonts, s, density, keys, subOf)`: measure every row's name,
 * subtitle and the watermark, then decide each subtitle's drop from the
 * name's ink boxes. `density` has no separate port counterpart — Sprites are
 * measured at stdPpu, which is what `s` carries.
 */
export function measureHomeInk(s: Scale, keys: HomeEntry[], subOf: (e: HomeEntry) => string = (e) => e.sub): HomeInk {
  const sp = s.stdPpu;
  const itemFace = faceOf(Roles.homeItem, s, sp);
  const subFace = faceOf(Roles.homeSubtitle, s, sp);
  const markFace = faceOf(Roles.watermark, s, sp);
  const itemSize = rolePx(Roles.homeItem, s, sp);
  const subSize = rolePx(Roles.homeSubtitle, s, sp);
  const names: Word[] = [];
  const subs: Word[] = [];
  const drops: number[] = [];
  for (let i = 0; i < keys.length; i++) {
    const e = keys[i];
    const name = word(e.word, Roles.homeItem.cased, itemFace, itemFace, null,
      s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
    const sub = word(subOf(e), Roles.homeSubtitle.cased, subFace, subFace, null,
      s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
    names.push(name);
    subs.push(sub);
    const inks = glyphInks(e.word, Roles.homeItem.cased, itemFace, s.board.fontHanMinPx);
    // Words.inkOf returns [left, top, right, bottom]; HomeRect wants (bottom, right, left).
    const rects: HomeRect[] = inks.map((ink: number[]): HomeRect => new HomeRect(f(ink[3]), f(ink[2]), f(ink[0])));
    drops.push(homeSubDropOf(rects, sub, sp));
  }
  const watermark = word(WATERMARK, Roles.watermark.cased, markFace, markFace, null,
    s.board.fontHanMinPx, DIRECTION_DEFAULT_LEFT_TO_RIGHT);
  return new HomeInk(s, keys, names, subs, watermark, drops);
}

// ------------------------------------------------------------- text glow

/**
 * `Glow.build` / `Glow.mask` for text. The signature rule is the original's:
 * rebuild only when the text list, clip, ppu or the tune knobs change.
 */
export class HomeTextGlow {
  private sigTexts: HomeGlowText[] | null = null;
  private sigClip: Edges | null = null;
  private sigPpu: number = 0;
  private sigDilate: number = -1;
  private sigBlur: number = -1;
  private maskImage: GlowMask | null = null;
  /**
   * Masks kept per signature, beyond the original's single slot.
   *
   * The original rebuilds whenever another row is pressed, which costs a few
   * milliseconds with Android's native blur; here the same field is a JS
   * dilate + box blur over ~150k pixels, so pressing the rows in turn would
   * stall a frame every time. A mask is only ever asked for again with the
   * signature it was built for, so keeping a few of them changes nothing that
   * is drawn.
   */
  private readonly kept: Map<string, GlowMask | null> = new Map<string, GlowMask | null>();

  /** `Glow.tune`: a change in dilate or blur invalidates the cached mask. */
  tune(g: Glow, dilate: number, blur: number, alpha: number): void {
    if (dilate !== this.sigDilate || blur !== this.sigBlur) {
      this.sigTexts = null;
      this.kept.clear();
    }
    g.dilate = dilate;
    g.blur = blur;
    g.alpha = alpha;
    this.sigDilate = dilate;
    this.sigBlur = blur;
  }

  /**
   * `Glow.prepare` + `Glow.build`: rasterise the words in white into an
   * offscreen PixelMap, read their alpha as coverage, dilate and box-blur it,
   * then pack the result into a white PixelMap at (x0-g, y0-g).
   */
  mask(g: Glow, texts: HomeGlowText[], clip: Edges, ppu: number): GlowMask | null {
    const same = this.sigTexts !== null && this.sigClip !== null
      && sameTexts(this.sigTexts, texts) && this.sigClip.same(clip)
      && this.sigPpu === ppu;
    if (!same) {
      const key = HomeTextGlow.keyOf(g, texts, clip, ppu);
      const hit = this.kept.get(key);
      if (hit === undefined) {
        if (this.kept.size >= KEPT_MASKS) {
          this.kept.clear();
        }
        this.maskImage = this.build(g, texts, clip, ppu);
        this.kept.set(key, this.maskImage);
        if (warmLogs < 8) {
          warmLogs = warmLogs + 1;
          hilog.info(DOMAIN, TAG, 'glow build: key=%{public}s kept=%{public}d null=%{public}s',
            key.substring(0, 60), this.kept.size, String(this.maskImage === null));
        }
      } else {
        this.maskImage = hit;
      }
      this.sigTexts = texts.slice();
      this.sigClip = new Edges(clip.x0, clip.y0, clip.x1, clip.y1);
      this.sigPpu = ppu;
    }
    return this.maskImage;
  }

  /** The signature a mask was built for: the words, where they sit, the clip and the tune. */
  private static keyOf(g: Glow, texts: HomeGlowText[], clip: Edges, ppu: number): string {    let k = `${ppu}:${g.dilate}:${g.blur}:${clip.x0},${clip.y0},${clip.x1},${clip.y1}`;
    for (let i = 0; i < texts.length; i++) {
      const t = texts[i];
      k += `|${t.word.text}:${t.word.width}:${t.x64}:${t.base}:${t.px}`;
    }
    return k;
  }

  /** Has this text list's mask already been rasterised? */
  has(g: Glow, texts: HomeGlowText[], clip: Edges, ppu: number): boolean {
    return this.kept.has(HomeTextGlow.keyOf(g, texts, clip, ppu));
  }

  private build(g: Glow, texts: HomeGlowText[], clip: Edges, ppu: number): GlowMask | null {
    if (texts.length === 0) {
      return null;
    }
    const dil = pxk(g.dilate, ppu);
    const blur = pxk(g.blur, ppu);
    let x0 = Number.MAX_SAFE_INTEGER;
    let y0 = Number.MAX_SAFE_INTEGER;
    let x1 = Number.MIN_SAFE_INTEGER;
    let y1 = Number.MIN_SAFE_INTEGER;
    for (let i = 0; i < texts.length; i++) {
      const t = texts[i];
      x0 = Math.min(x0, penFloor(t.x64));
      y0 = Math.min(y0, t.base - Metrics.ascent(t.px));
      // `t.word.width` is pixels and `t.x64` is pen units, so the width has to
      // be converted before it is added (Glow.kt:248).
      x1 = Math.max(x1, penCeil(t.x64 + pen64Px(f(t.word.width))) + 1);
      y1 = Math.max(y1, t.base + Metrics.descent(t.px));
    }
    x0 = Math.max(x0 - 1, clip.x0) - dil;
    y0 = Math.max(y0 - 1, clip.y0) - dil;
    x1 = Math.min(x1 + 1, clip.x1) + dil;
    y1 = Math.min(y1 + 1, clip.y1) + dil;
    const w = x1 - x0;
    const h = y1 - y0;
    if (w <= HALF * dil || h <= HALF * dil) {
      return null;
    }
    const wq = Math.max(1, Math.ceil(w / GLOW_SCALE));
    const hq = Math.max(1, Math.ceil(h / GLOW_SCALE));
    const dilq = Math.max(1, Math.round(dil / GLOW_SCALE));
    const blurq = Math.max(1, Math.round(blur / GLOW_SCALE));
    const cov = HomeTextGlow.raster(wq, hq, texts, x0, y0, clip, GLOW_SCALE);
    if (cov === null) {
      return null;
    }
    const out = GlowMath.glow(GlowMath.dilate(cov, wq, hq, dilq), wq, hq, blurq, blurq);
    const gw = wq + HALF * blurq;
    const gh = hq + HALF * blurq;
    const packed = packAlpha(out, gw, gh);
    if (packed === null) {
      return null;
    }
    return new GlowMask(packed, (x0 - blur) / GLOW_SCALE, (y0 - blur) / GLOW_SCALE, GLOW_SCALE);
  }

  /** Draw the words in white into an offscreen PixelMap and read their alpha. */
  private static raster(w: number, h: number, texts: HomeGlowText[], x0: number, y0: number,
    clip: Edges, scale: number = 1): Int32Array | null {
    const opts: image.InitializationOptions = {
      alphaType: image.AlphaType.PREMUL,
      editable: true,
      srcPixelFormat: image.PixelMapFormat.RGBA_8888,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: { width: w, height: h },
    };
    const target = image.createPixelMapSync(opts);
    if (target === null) {
      return null;
    }
    const canvas = new drawing.Canvas(target);
    canvas.clear(0x00000000);
    if (scale !== 1) {
      canvas.scale(1 / scale, 1 / scale);
    }
    const box: common2D.Rect = {
      left: clip.x0 - x0, top: clip.y0 - y0, right: clip.x1 - x0, bottom: clip.y1 - y0,
    };
    canvas.clipRect(box, drawing.ClipOp.INTERSECT, true);
    const brush = new drawing.Brush();
    brush.setColor(0xFFFFFFFF);
    brush.setAntiAlias(true);
    for (let i = 0; i < texts.length; i++) {
      const t = texts[i];
      drawWord(canvas, brush, t.word, penPx(t.x64) - x0, f(t.base - y0));
    }
    const buf = new ArrayBuffer(w * h * 4);
    target.readPixelsToBufferSync(buf);
    const px = new Uint8Array(buf);
    const out = new Int32Array(w * h);
    for (let i = 0; i < w * h; i++) {
      out[i] = px[i * 4 + 3];
    }
    return out;
  }
}

/**
 * Builds one missing rest-state glow mask, if any, and says whether it did.
 *
 * `mask` is a JS dilate + box blur over ~150k pixels — 165–235 ms on the
 * emulator — so building it on the frame that first needs it stalls that frame,
 * and the frame that first needs it is usually the one a transition lands on.
 * The pump calls this on idle frames instead: one mask per idle frame, no
 * change to what is on screen.
 */
export function warmHomeGlow(ink: HomeInk, m: HomeMenu, geo: HomeGeo): boolean {
  const sp = geo.s.stdPpu;
  glowState.tune(m.glow, geo.s.board.homeGlowDilate, geo.s.board.homeGlow, geo.s.board.homeGlowAlpha);
  for (let i = 0; i < ink.keys.length; i++) {
    const texts = ink.glowText(i);
    const clip = ink.rect(i);
    if (!glowState.has(m.glow, texts, clip, sp)) {
      glowState.mask(m.glow, texts, clip, sp);
      return true;
    }
  }
  return false;
}

/** A halo mask: a white PixelMap whose alpha is the blurred text coverage. */
export class GlowMask {
  readonly image: image.PixelMap;
  readonly x: number;
  readonly y: number;
  /** Device pixels per mask pixel; the field is built at `GLOW_SCALE`. */
  readonly scale: number;

  constructor(pm: image.PixelMap, x: number, y: number, scale: number = 1) {
    this.image = pm;
    this.x = x;
    this.y = y;
    this.scale = scale;
  }
}

/**
 * Device pixels per mask pixel for the text glow.
 *
 * The field is a JS dilate + box blur over every pixel of the row's box
 * (~278k for `music`), which measured 240–490 ms per mask on the emulator —
 * four of them at every cold start. A glow is soft by definition, so a
 * quarter-linear field (a sixteenth of the pixels) is indistinguishable and
 * keeps the idle frames that build it inside a frame's budget.
 */
const GLOW_SCALE: number = 4;

/**
 * `GlowCache.image`'s text counterpart: white RGB with the coverage as alpha.
 *
 * The options are deliberately the ones Art.ets:502-507 uses for a cover. A
 * mask created with an explicit `alphaType` / `srcPixelFormat` read back
 * correctly but `Canvas.drawImage` painted nothing on the device (seen on the
 * jump grid's press glow, 2026-12-10).
 */
function packAlpha(cov: Int32Array, w: number, h: number): image.PixelMap | null {
  const buf = new ArrayBuffer(cov.length * 4);
  if (LITTLE_ENDIAN) {
    // One 32-bit write per pixel instead of four byte writes: the same
    // [255, 255, 255, a] bytes a little-endian view packs into one word.
    const px32 = new Uint32Array(buf);
    for (let i = 0; i < cov.length; i++) {
      const a = cov[i];
      px32[i] = a <= 0 ? 0x00FFFFFF : (a >= 255 ? 0xFFFFFFFF : (0x00FFFFFF | (a << 24)));
    }
  } else {
    const px = new Uint8Array(buf);
    for (let i = 0; i < cov.length; i++) {
      const a = Math.min(255, Math.max(0, cov[i]));
      px[i * 4] = 255;
      px[i * 4 + 1] = 255;
      px[i * 4 + 2] = 255;
      px[i * 4 + 3] = a;
    }
  }
  const opts: image.InitializationOptions = {
    size: { width: w, height: h },
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    editable: true,
  };
  return image.createPixelMapSync(buf, opts);
}

/** Is a 32-bit word laid out least-significant byte first? */
const LITTLE_ENDIAN: boolean = ((): boolean => {
  const probe = new ArrayBuffer(4);
  new Uint32Array(probe)[0] = 0x0A0B0C0D;
  return new Uint8Array(probe)[0] === 0x0D;
})();

function sameTexts(a: HomeGlowText[], b: HomeGlowText[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    const wa = a[i].word;
    const wb = b[i].word;
    // Home measures once, so its words keep their identity. The hub's rows are
    // re-measured every frame, so equal content has to count as equal or the
    // mask would be rasterised again on every frame of a press.
    if (wa !== wb && (wa.text !== wb.text || wa.width !== wb.width)) {
      return false;
    }
    if (a[i].x64 !== b[i].x64 || a[i].base !== b[i].base || a[i].px !== b[i].px) {
      return false;
    }
  }
  return true;
}

/**
 * Draws a text glow mask at its own offset with `alpha`.
 *
 * ArkGraphics2D's `drawImage` takes no paint, so an attached brush does not
 * fade the bitmap — the alpha rides on a layer instead, which is what
 * Compose's `drawImage(alpha=)` does to the image as a unit
 * (`RowsPaint.pressGlow` layers for the same reason).
 */
// 复用发光层遮罩的 Brush / Rect，避免每行每帧重新分配。
const homeGlowBrush: drawing.Brush = new drawing.Brush();
homeGlowBrush.setColor(0xFFFFFFFF);
const homeGlowRect: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };
const homeRingPoint: common2D.Point = { x: 0, y: 0 };

function drawGlowMask(canvas: drawing.Canvas, m: GlowMask, alpha: number): void {
  if (alpha <= 0) {
    return;
  }
  const size = m.image.getImageInfoSync().size;
  const s = m.scale;
  // The layer rect is in the canvas' current space, so it is the mask's own box
  // and rides the scale applied below (`m.x` / `m.y` are mask pixels).
  homeGlowRect.left = m.x;
  homeGlowRect.top = m.y;
  homeGlowRect.right = m.x + size.width;
  homeGlowRect.bottom = m.y + size.height;
  homeGlowBrush.setAlpha(alpha255(alpha));
  canvas.save();
  if (s !== 1) {
    canvas.scale(s, s);
  }
  canvas.saveLayer(homeGlowRect, homeGlowBrush);
  canvas.drawImage(m.image, m.x, m.y);
  canvas.restore();
  canvas.restore();
}

/** Global text-glow signature cache, mirroring Glow.kt's per-Glow fields. */
const glowState = new HomeTextGlow();
/** Probe: how many `home draw` lines have been printed. */
let homeLogs = 0;
let warmLogs = 0;
// ------------------------------------------------------------- draw page

/**
 * `DrawScope.homeMenu(ink, m, geo, rest, look, off, rec)`: the whole home page.
 * `rec` is dropped (see fidelity notes). The glow is drawn only when
 * `look == null` and a row's `rest.glow` is non-null, as in the original.
 */
export function drawHomeMenu(canvas: drawing.Canvas, inks: Inks, ink: HomeInk, m: HomeMenu,
  geo: HomeGeo, rest: HomeRest, look: HomeLook | null, off: number = 0): void {
  const s = geo.s;
  // 转场里首页整体淡到 0（或只剩选中行）时，别再把看不见的水印/圆环/全部行
  // 照样画一遍：跳过 alpha 为 0 的图元，把帧预算留给正在动的页面与标题字。
  if (look !== null && look.items <= 0.001 && look.selAlpha <= 0.001 && look.sub <= 0.001
    && look.ring <= 0.001 && look.mark <= 0.001) {
    return;
  }
  const sp = s.stdPpu;
  const prof = homeLogs < 8;
  const probe0 = prof ? Date.now() : 0;
  const markA = look === null ? 1.0 : look.mark;
  const ringA = look === null ? 1.0 : look.ring;
  const x0 = pen64(f(Tok.homeTextX), sp);
  const wb = pxk(f(geo.watermarkBaseline - f(off)), sp);
  const wa = f(f(Roles.watermark.alpha) * markA);
  if (wa > 0.001) {
    inks.brush.setAlpha(alpha255(wa));
    drawWord(canvas, inks.brush, ink.watermark, penPx(x0), wb);
  }

  homeRingPoint.x = pxk(f(Tok.homeRingX), sp);
  homeRingPoint.y = pxk(f(f(Tok.homeRingY) - f(off)), sp);
  const c: common2D.Point = homeRingPoint;
  const d = pxk(f(Tok.homeRingSize), sp);
  const ra = f(rest.ring * ringA);
  const stroke = pxk(f(Tok.homeRingStroke), sp);
  if (ra > 0.001) {
    if (look === null) {
      ringPress(canvas, inks, d, stroke, c.x, c.y, rest.ringLit, ra,
        px(Tok.homeRingHalo, sp), px(Tok.homeRingHaloSpread, sp), Tok.homeRingHaloAlpha);
    }
    drawRing(canvas, inks.pen, c.x, c.y, d, stroke, ra);
    drawGlyph(canvas, inks.brush, inks.pen, Glyphs.play, c.x, c.y, Math.trunc(d / HALF), ra);
  }
  const probe1 = prof ? Date.now() : 0;
  let glowMs = 0;

  for (let i = 0; i < ink.keys.length; i++) {
    const item = rest.items[i];
    const enter = look === null ? item.enter : 1.0;
    const shift = pxk(f(f(Tok.motion_homeEnterShift) * f(1.0 - enter)), sp);
    const x64 = x0 + pen64Px(shift);
    const base = pxk(f(geo.baseline(i) - f(off)), sp);
    let a: number;
    let sa: number;
    if (look === null) {
      a = item.alpha;
      sa = item.sub;
    } else {
      a = f(item.focus * (i === look.sel ? look.selAlpha : look.items));
      sa = (look.sel < 0 || i === look.sel) ? look.sub : f(f(Roles.homeSubtitle.alpha) * look.items);
    }
    const still = x64 === x0 && off === 0;
    if (a <= 0.001 && sa <= 0.001) {
      continue;
    }
    const r = still ? ink.rect(i) : itemRect(ink, i, x64, base, s);
    const w = ink.names[i];
    const g = item.glow;
    // The halo is always rasterised for the row's rest place and then blitted at
    // wherever the row is this frame. Baking the frame's own offset into the mask
    // made every landing frame a fresh signature — a JS dilate + box blur over
    // ~150k pixels, measured at 165–235 ms on the emulator — for a picture that
    // only moved.
    if (look === null && g !== null) {
      glowState.tune(m.glow, s.board.homeGlowDilate, s.board.homeGlow, s.board.homeGlowAlpha);
      const mask = glowState.mask(m.glow, ink.glowText(i), ink.rect(i), sp);
      if (mask !== null) {
        const pad = pxk(m.glow.dilate, sp) + pxk(m.glow.blur, sp);
        const dx = penPx(x64) - penPx(x0);
        const dy = base - pxk(f(geo.baseline(i)), sp);
        canvas.save();
        const glowClip: common2D.Rect = { left: r.x0 - pad, top: r.y0, right: r.x1, bottom: r.y1 };
        canvas.clipRect(glowClip, drawing.ClipOp.INTERSECT, true);
        canvas.translate(dx, dy);
        drawGlowMask(canvas, mask, Math.min(1.0, f(m.glow.alpha * g)));
        canvas.restore();
      }
    }
    inks.brush.setAlpha(alpha255(a));
    drawWord(canvas, inks.brush, w, penPx(x64), base);
    const sx = penPx(f(x64 + pen64(f(Tok.homeSubtitleX), sp)));
    const sb = base + ink.subDrop(i);
    inks.brush.setAlpha(alpha255(sa));
    drawWord(canvas, inks.brush, ink.subs[i], sx, sb);
  }
  const probe2 = prof ? Date.now() : 0;
  if (prof && probe2 - probe0 > 20) {
    homeLogs = homeLogs + 1;
    hilog.info(DOMAIN, TAG, 'home draw: head=%{public}d rows=%{public}d glow=%{public}d',
      probe1 - probe0, probe2 - probe1, glowMs);
  }
}
