// Ported 1:1 from kit/screens/.../nowplaying/NpBackdrop.kt (GPL-3.0-or-later).
//
// The blurred-cover backdrop behind Now Playing, and the cross-fade between two
// covers when the track changes.
//
// The state machine (`mix`, `fading`, `each`, `set`, `swap`, `stepTo`) is
// platform-independent and is what the differential test pins down. The one
// piece that needs the platform is `freeze`: when a third cover arrives while a
// fade is still running, the two translucent layers are baked into one frame so
// the new fade starts from a single opaque picture. It draws through
// `image.PixelMap` here instead of a Compose ImageBitmap; the layer list it is
// handed, and the `whole` picture it produces, are identical either way.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { Tok } from '../../gen/Tok';
import { Ink } from './NpDraw';

const HALF = 0.5;

/**
 * Linear filtering, for stretching a small cover over the whole page.
 *
 * The original passes no filter to Compose's `drawImage`, which means its
 * platform default; linear is what a scaled-up cover needs to avoid blocky
 * cells, and a 1:1 blit is unaffected either way.
 */
const NP_SAMPLING: drawing.SamplingOptions =
  new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR);

// 模块级复用：这些绘制对象每帧都在用，旧实现每帧 new 十几个 Brush/Rect/Point。
const BG_BRUSH: drawing.Brush = new drawing.Brush();
const LAYER_BRUSH: drawing.Brush = new drawing.Brush();
const SHADE_BRUSH: drawing.Brush = new drawing.Brush();
const SCRIM_BRUSH: drawing.Brush = new drawing.Brush();
BG_BRUSH.setColor(Ink.BG);
BG_BRUSH.setAntiAlias(true);
SCRIM_BRUSH.setColor(Ink.BG);
SCRIM_BRUSH.setAntiAlias(true);
const FULL_RECT: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };
const SRC_RECT: common2D.Rect = { left: 0, top: 0, right: 0, bottom: 0 };
const SHADE_START: common2D.Point = { x: 0, y: 0 };
const SHADE_END: common2D.Point = { x: 0, y: 0 };
let shadeShader: drawing.ShaderEffect | null = null;
let shadeH = -1;

// PixelMap 尺寸缓存（getImageInfoSync 是跨运行时调用，每帧每层都调一次不划算）。
const DIM_CACHE: Map<image.PixelMap, number[]> = new Map<image.PixelMap, number[]>();

function npDims(pm: image.PixelMap): number[] {
  let d = DIM_CACHE.get(pm);
  if (d === undefined) {
    const size = pm.getImageInfoSync().size;
    d = [size.width, size.height];
    if (DIM_CACHE.size > 96) {
      DIM_CACHE.clear();
    }
    DIM_CACHE.set(pm, d);
  }
  return d;
}

/** Where the cover's interesting part sits, as a fraction of the image. */
export class NpFocus {
  readonly x: number;
  readonly y: number;

  constructor(x: number, y: number) {
    this.x = x;
    this.y = y;
  }

  static readonly Center: NpFocus = new NpFocus(HALF, HALF);
}

/**
 * A cover as the backdrop shows it.
 *
 * `whole` marks a frame produced by `freeze`, which already has the backdrop's
 * size and so must not be cropped again.
 */
export class NpPicture {
  readonly image: image.PixelMap | null;
  readonly focus: NpFocus;
  readonly whole: boolean;

  constructor(image: image.PixelMap | null, focus: NpFocus = NpFocus.Center, whole: boolean = false) {
    this.image = image;
    this.focus = focus;
    this.whole = whole;
  }
}

/** One picture and the alpha it is currently drawn at. */
export class NpLayer {
  readonly picture: NpPicture;
  readonly alpha: number;

  constructor(picture: NpPicture, alpha: number) {
    this.picture = picture;
    this.alpha = alpha;
  }
}

/** Receives the layers of one frame, back to front. */
export interface NpLayerTo {
  layer(p: NpPicture, alpha: number): void;
}

/** Collects the layers of one frame into a list, as `layers` needs. */
class LayerCollector implements NpLayerTo {
  private readonly out: NpLayer[];

  constructor(out: NpLayer[]) {
    this.out = out;
  }

  layer(p: NpPicture, alpha: number): void {
    this.out.push(new NpLayer(p, alpha));
  }
}

/** A crop rectangle: where it starts and how big it is. */
export class NpSource {
  readonly x: number;
  readonly y: number;
  readonly w: number;
  readonly h: number;

  constructor(x: number, y: number, w: number, h: number) {
    this.x = x;
    this.y = y;
    this.w = w;
    this.h = h;
  }
}

/**
 * The centre crop of a `srcW` x `srcH` image that fills a `dstW` x `dstH` box,
 * shifted toward `f` and clamped so it never leaves the image.
 *
 * `null` when either size is degenerate. The comparisons use 64-bit products in
 * the original; in double precision they are exact for any real image size.
 */
export function npCrop(srcW: number, srcH: number, dstW: number, dstH: number, f: NpFocus): NpSource | null {
  let w: number;
  let h: number;
  if (srcW * dstH >= srcH * dstW) {
    h = srcH;
    w = Math.trunc(srcH * dstW / dstH);
  } else {
    w = srcW;
    h = Math.trunc(srcW * dstH / dstW);
  }
  if (w <= 0 || h <= 0) {
    return null;
  }
  const x = Math.trunc(Math.fround(f.x * srcW) - Math.fround(w * HALF));
  const y = Math.trunc(Math.fround(f.y * srcH) - Math.fround(h * HALF));
  return new NpSource(Math.min(Math.max(x, 0), srcW - w), Math.min(Math.max(y, 0), srcH - h), w, h);
}

/**
 * The backdrop behind Now Playing.
 *
 * Holds the picture being shown, the one fading out, and the fade clock. The
 * layer list is rebuilt per frame, so a caller only has to advance the clock
 * with `stepTo` and read `layers`.
 */
export class NpBackdrop {
  private _shown: NpPicture | null = null;
  private _revision: number = 0;

  private was: NpLayer | null = null;
  private frame: image.PixelMap | null = null;
  private fadeAt: number = 0;
  private fade: boolean = false;
  private w: number = 0;
  private h: number = 0;
  private readonly dur: number = Tok.motion_backdropFade;
  // 静止背景烘焙缓存：淡入淡出结束后不再每帧重画三层 + 渐变，只贴一张整屏图。
  private surface: image.PixelMap | null = null;
  private surfaceRev: number = -1;
  private surfaceW: number = 0;
  private surfaceH: number = 0;

  get shown(): NpPicture | null {
    return this._shown;
  }

  get revision(): number {
    return this._revision;
  }

  /** How far the current fade has run, as 0..1. */
  private mix(now: number): number {
    if (!this.fade) {
      return 1;
    }
    return Math.min(Math.max(Math.fround(Math.fround(now - this.fadeAt) / this.dur), 0), 1);
  }

  size(w: number, h: number): void {
    this.w = w;
    this.h = h;
  }

  /** Whether a fade is still running at `now`. */
  fading(now: number): boolean {
    return this.fade && now - this.fadeAt < this.dur;
  }

  /** The layers to draw at `now`, back to front. */
  layers(now: number): NpLayer[] {
    const out: NpLayer[] = [];
    this.each(now, new LayerCollector(out));
    return out;
  }

  /**
   * 把当前背景画到画布上：静止时贴缓存的整屏 PixelMap（一层 drawImage），
   * 交叉淡化期间才走逐层合成。dim 始终单独叠在最上面，不进入缓存。
   */
  draw(canvas: drawing.Canvas, now: number, dim: number): void {
    const fading = this.fading(now);
    if (this._shown === null && !(fading && this.was !== null)) {
      return;
    }
    if (fading) {
      npBackdropDraw(canvas, this.layers(now), dim);
      return;
    }
    const w = canvas.getWidth();
    const h = canvas.getHeight();
    const rw = Math.round(w);
    const rh = Math.round(h);
    if (rw <= 0 || rh <= 0 || w !== rw || h !== rh) {
      npBackdropDraw(canvas, this.layers(now), dim);
      return;
    }
    if (this.surface === null || this.surfaceW !== rw || this.surfaceH !== rh) {
      this.surface = this.allocate(rw, rh);
      this.surfaceW = rw;
      this.surfaceH = rh;
      this.surfaceRev = -1;
    }
    if (this.surfaceRev !== this._revision) {
      const cur = this.layers(now).filter((l) => l.alpha > 0);
      npBackdropBody(new drawing.Canvas(this.surface), cur, rw, rh);
      this.surfaceRev = this._revision;
    }
    canvas.drawImage(this.surface, 0, 0);
    if (dim > 0) {
      npBackdropScrim(canvas, rw, rh, dim);
    }
  }

  /**
   * 切歌卡片转场专用：背景跟着同一份弹簧位移做交叉淡化 + 轻微反向视差，
   * mix 0=旧背景、1=新背景；比固定时长的背景淡入淡出更贴合卡片物理。
   */
  drawSwipe(canvas: drawing.Canvas, now: number, dim: number, mix: number, dxPx: number,
    zoom: number): void {
    if (this._shown === null && this.was === null) {
      return;
    }
    const w = canvas.getWidth();
    const h = canvas.getHeight();
    canvas.save();
    if (dxPx !== 0 || zoom !== 1) {
      canvas.translate(w / 2 + dxPx, h / 2);
      canvas.scale(zoom, zoom);
      canvas.translate(-w / 2, -h / 2);
    }
    const m = Math.min(1, Math.max(0, Math.fround(mix)));
    const layers: NpLayer[] = [];
    if (this.was !== null) {
      // 没有新图时旧图随转场淡出；有新图时旧图垫底、新图按 mix 叠上来。
      const oldA = this._shown === null ? Math.fround(this.was.alpha * Math.fround(1 - m)) : this.was.alpha;
      layers.push(new NpLayer(this.was.picture, oldA));
    }
    if (this._shown !== null) {
      layers.push(new NpLayer(this._shown, m));
    }
    npBackdropBody(canvas, layers, Math.round(w), Math.round(h));
    canvas.restore();
    if (dim > 0) {
      npBackdropScrim(canvas, w, h, dim);
    }
  }

  /** 滑动转场结束时把正在进行的背景淡入直接落定，避免下一帧退回半透明。 */
  snap(): void {
    if (!this.fade && this.was === null) {
      return;
    }
    this.fade = false;
    this.was = null;
    this._revision++;
  }

  each(now: number, to: NpLayerTo): void {
    const p = this._shown;
    const f = this.mix(now);
    const old = this.was !== null && this.fading(now) ? this.was : null;
    if (old !== null) {
      // With nothing to fade to, the old picture is what is on screen, so it
      // fades out; with a new picture it stays put under the incoming one.
      to.layer(old.picture, p === null ? Math.fround(old.alpha * Math.fround(1 - f)) : old.alpha);
    }
    if (p !== null) {
      to.layer(p, f);
    }
  }

  /**
   * Bakes the current layers into one opaque frame at the backdrop's size.
   *
   * `held` is the layer that was already in the frame; when the frame is reused
   * across calls the new layers are drawn over it (with the background filled
   * back in if `held` was translucent), otherwise the frame starts from the
   * background colour.
   */
  private freeze(cur: NpLayer[]): NpLayer | null {
    if (this.w <= 0 || this.h <= 0) {
      return null;
    }
    const reused = this.frame !== null && this.frame.getImageInfoSync().size.width === this.w &&
      this.frame.getImageInfoSync().size.height === this.h;
    const img = reused ? (this.frame as image.PixelMap) : this.allocate(this.w, this.h);
    this.frame = img;
    const held = cur[0];
    const over = held.picture.image === img;
    const canvas = new drawing.Canvas(img);
    if (over) {
      if (held.alpha < 1) {
        this.fill(canvas, Math.fround(1 - held.alpha));
      }
      this.drawLayers(canvas, cur.slice(1));
    } else {
      this.fill(canvas, 1);
      this.drawLayers(canvas, cur);
    }
    return new NpLayer(new NpPicture(img, NpFocus.Center, true), 1);
  }

  private allocate(w: number, h: number): image.PixelMap {
    const size: image.Size = { width: w, height: h };
    const opts: image.InitializationOptions = {
      editable: true,
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      size: size,
      alphaType: image.AlphaType.UNPREMUL,
    };
    return image.createPixelMapSync(opts);
  }

  private fill(canvas: drawing.Canvas, alpha: number): void {
    const brush = new drawing.Brush();
    brush.setColor(Ink.BG);
    brush.setAlpha(Math.round(Math.fround(alpha * 255)));
    canvas.attachBrush(brush);
    canvas.drawRect(0, 0, this.w, this.h);
    canvas.detachBrush();
  }

  private drawLayers(canvas: drawing.Canvas, layers: NpLayer[]): void {
    for (const l of layers) {
      const src = npSource(l.picture, this.w, this.h);
      if (src === null || l.picture.image === null) {
        continue;
      }
      const dst: common2D.Rect = { left: 0, top: 0, right: this.w, bottom: this.h };
      const from: common2D.Rect = { left: src.x, top: src.y, right: src.x + src.w, bottom: src.y + src.h };
      // `drawImageRectWithSrc` takes no paint, so a translucent layer is drawn
      // into a saveLayer whose brush carries the alpha — the whole layer is then
      // composited at that alpha, which is what Compose's `drawImage(alpha=)`
      // does to the image as a unit.
      const brush = new drawing.Brush();
      brush.setAlpha(Math.round(Math.fround(l.alpha * 255)));
      canvas.saveLayer(dst, brush);
      canvas.drawImageRectWithSrc(l.picture.image, from, dst, NP_SAMPLING);
      canvas.restore();
    }
  }

  /**
   * Shows `p`, cross-fading from whatever is on screen.
   *
   * `cut` skips the fade. Otherwise the visible layers are captured as the
   * outgoing picture — baked into a frame when more than one is translucent.
   */
  set(p: NpPicture | null, now: number, cut: boolean = false): void {
    if (p === this._shown) {
      return;
    }
    if (cut) {
      this.was = null;
      this.fade = false;
    } else {
      const cur = this.layers(now).filter((l) => l.alpha > 0);
      if (cur.length === 0) {
        this.was = null;
      } else if (cur.length === 1 && cur[0].alpha >= 1) {
        this.was = cur[0];
      } else {
        this.was = this.freeze(cur);
      }
      this.fade = this.was !== null || p !== null;
      this.fadeAt = now;
    }
    this._shown = p;
    this._revision++;
  }

  /** Replaces the picture without touching the fade. */
  swap(p: NpPicture | null): void {
    if (p === this._shown) {
      return;
    }
    this._shown = p;
    this._revision++;
  }

  /** Ends a finished fade and frees the baked frame once nothing shows. */
  stepTo(now: number): void {
    if (!this.fade || this.fading(now)) {
      return;
    }
    this.fade = false;
    this.was = null;
    if (this._shown === null) {
      this.frame = null;
    }
    this._revision++;
  }
}

/**
 * The rectangle to sample from `p` for a `w` x `h` backdrop: the whole image for
 * a baked frame, the focus crop otherwise.
 */
export function npSource(p: NpPicture, w: number, h: number): NpSource | null {
  if (p.image === null) {
    return null;
  }
  const size = npDims(p.image);
  if (p.whole) {
    return new NpSource(0, 0, size[0], size[1]);
  }
  return npCrop(size[0], size[1], w, h, p.focus);
}

/** The vertical shade drawn over the cover, as three stops and their alphas. */
export class NpShade {
  static readonly POS0: number = Tok.backdrop_stop0_pos;
  static readonly ALPHA0: number = Tok.backdrop_stop0_alpha;
  static readonly POS1: number = Tok.backdrop_stop1_pos;
  static readonly ALPHA1: number = Tok.backdrop_stop1_alpha;
  static readonly POS2: number = Tok.backdrop_stop2_pos;
  static readonly ALPHA2: number = Tok.backdrop_stop2_alpha;
}

/**
 * Draws one backdrop frame: the background, each layer cropped to the page, the
 * vertical shade over them, and an optional dim.
 *
 * `dim` is the lyric page's scrim (0..1), applied at `Tok.scrim_sheet_alpha`, so
 * the lyrics sit on a darker cover than the artwork does.
 */
function npBackdropScrim(canvas: drawing.Canvas, w: number, h: number, dim: number): void {
  SCRIM_BRUSH.setAlpha(Math.round(Math.fround(Math.fround(dim) * Math.fround(Tok.scrim_sheet_alpha) * 255)));
  canvas.attachBrush(SCRIM_BRUSH);
  canvas.drawRect(0, 0, w, h);
  canvas.detachBrush();
}

/** 背景本体：底色 + 各层封面裁剪 + 纵向渐变遮罩（不含 dim）。 */
function npBackdropBody(canvas: drawing.Canvas, layers: NpLayer[], w: number, h: number): void {
  if (layers.length === 0) {
    return;
  }
  BG_BRUSH.setAlpha(255);
  canvas.attachBrush(BG_BRUSH);
  canvas.drawRect(0, 0, w, h);
  canvas.detachBrush();

  FULL_RECT.left = 0;
  FULL_RECT.top = 0;
  FULL_RECT.right = w;
  FULL_RECT.bottom = h;
  for (const l of layers) {
    if (l.picture.image === null) {
      continue;
    }
    const src = npSource(l.picture, Math.round(w), Math.round(h));
    if (src === null) {
      continue;
    }
    const a = Math.round(Math.fround(Math.fround(l.alpha) * 255));
    if (a <= 0) {
      continue;
    }
    SRC_RECT.left = src.x;
    SRC_RECT.top = src.y;
    SRC_RECT.right = src.x + src.w;
    SRC_RECT.bottom = src.y + src.h;
    // 完全不透明时直接画，省掉整层 saveLayer 的离屏合成。
    if (a >= 255) {
      canvas.drawImageRectWithSrc(l.picture.image, SRC_RECT, FULL_RECT, NP_SAMPLING);
      continue;
    }
    LAYER_BRUSH.setAlpha(a);
    canvas.saveLayer(FULL_RECT, LAYER_BRUSH);
    canvas.drawImageRectWithSrc(l.picture.image, SRC_RECT, FULL_RECT, NP_SAMPLING);
    canvas.restore();
  }

  // 纵向渐变遮罩按高度缓存，避免每帧重建 ShaderEffect。
  if (shadeShader === null || shadeH !== h) {
    const a0 = Math.round(Math.fround(Math.fround(NpShade.ALPHA0) * 255));
    const a1 = Math.round(Math.fround(Math.fround(NpShade.ALPHA1) * 255));
    const a2 = Math.round(Math.fround(Math.fround(NpShade.ALPHA2) * 255));
    const rgb = Ink.BG & 0x00FFFFFF;
    SHADE_END.y = h;
    shadeShader = drawing.ShaderEffect.createLinearGradient(SHADE_START, SHADE_END,
      [(a0 << 24) | rgb, (a1 << 24) | rgb, (a2 << 24) | rgb], drawing.TileMode.CLAMP,
      [NpShade.POS0, NpShade.POS1, NpShade.POS2]);
    SHADE_BRUSH.setShaderEffect(shadeShader);
    shadeH = h;
  }
  canvas.attachBrush(SHADE_BRUSH);
  canvas.drawRect(0, 0, w, h);
  canvas.detachBrush();
}

export function npBackdropDraw(canvas: drawing.Canvas, layers: NpLayer[], dim: number): void {
  if (layers.length === 0) {
    return;
  }
  const w = canvas.getWidth();
  const h = canvas.getHeight();
  if (Math.round(w) <= 0 || Math.round(h) <= 0) {
    return;
  }
  npBackdropBody(canvas, layers, w, h);
  if (dim > 0) {
    npBackdropScrim(canvas, w, h, dim);
  }
}
