// Ported from kit/screens/.../saver/SaverGround.kt + SaverZoom.kt + SaverLegs.kt
// (GPL-3.0-or-later): the Now Playing interlude the saver cuts to between
// scenes — cover zoom (推近), content delay, hold, fade out, black, next scene.
//
// The stage clock is the original SaverScenes.stage(now) machine restricted to
// the interlude branch (`startAt >= 0`):
//
//   Cut   light not ready yet, pure black
//   In    npZoom() .. npZoom()+legsMs: cover wakes from `motion_npWakeScale`
//         down to 1.0 (easeOut over `motion_npWake`), alpha follows the content
//         leg (delay `motion_npWakeContentDelay`, then sine over
//         `motion_npWakeContent`)
//   Hold  until outAt() = holdAt + `motion_saverNpHold`
//   Out   `motion_saverFade` ms: cover fades to 0 while t16Scale zooms
//         1 -> `motion_saverZoom`
//   Black random `motion_saverNpBlackMin..Max` ms, then the next scene begins
//
// Durations are the same Tok tokens the Kotlin reads; ArkTS numbers are ms
// directly (the original wraps them in `msOf`).

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { Board } from '../../gen/TokBoard';
import { Tok } from '../../gen/Tok';
import { px } from '../Fonts';
import { Curves } from '../motion/Curves';
import { SaverStage } from './SaverSpecs';

const WHITE: common2D.Color = { alpha: 255, red: 255, green: 255, blue: 255 };
const NEVER: number = Number.MAX_SAFE_INTEGER;

/** SaverRun.kt HOLD_CAP_MS: how long Cut waits for a cover before lighting. */
const HOLD_CAP_MS: number = 500;

// SaverLegs.kt timings (ms), from the same Tok tokens.
const FADE: number = Tok.motion_saverFade;
const CONTENT_DELAY: number = Tok.motion_npWakeContentDelay;
const CONTENT_MS: number = Tok.motion_npWakeContent;
const WAKE: number = Tok.motion_npWake;
const LIGHT_LEAD: number = Tok.motion_npWakeLight;
const LINES_DELAY: number = Tok.motion_npWakeLinesDelay;
const BACK_DELAY: number = Tok.motion_npWakeBackDelay;
const BACK_MS: number = Tok.motion_npWakeBack;
const RINGS_DELAY: number = Tok.motion_npWakeRingsDelay;
const RINGS_MS: number = Tok.motion_npWakeRings;
const NEXT_DELAY: number = Tok.motion_npWakeNextDelay;
const NEXT_MS: number = Tok.motion_npWakeNext;

const NP_HOLD: number = Tok.motion_saverNpHold;
const BLACK_MIN: number = Tok.motion_saverNpBlackMin;
const BLACK_MAX: number = Tok.motion_saverNpBlackMax;
const ZOOM: number = Tok.motion_saverZoom;
const WAKE_SCALE: number = Tok.motion_npWakeScale;

/** SaverLegs.legsMs: the longest wake leg; In ends here. */
function legsMs(): number {
  const content = CONTENT_DELAY + CONTENT_MS;
  const lines = LINES_DELAY + CONTENT_MS;
  const back = BACK_DELAY + BACK_MS;
  const rings = RINGS_DELAY + RINGS_MS;
  const next = NEXT_DELAY + NEXT_MS;
  return Math.max(Math.max(content, lines), Math.max(Math.max(back, rings), next));
}

/** SaverLegs.wakeLeg(Content, e): alpha 0..1 for the content leg. */
function contentLeg(e: number): number {
  const t = e - CONTENT_DELAY;
  if (t <= 0) {
    return 0;
  }
  const k = CONTENT_MS <= 0 || t >= CONTENT_MS ? 1 : t / CONTENT_MS;
  return Curves.sine.at(k);
}

export class SaverGround {
  private readonly w: number;
  private readonly h: number;
  private readonly legs: number;
  private readonly artX: number;
  private readonly artY: number;
  private readonly artSide: number;

  /** SaverScenes.startAt: -1 when no interlude is running. */
  startAt: number = -1;
  /** SaverScenes.lightAt: -1 until the cover is ready (still Cut / black). */
  lightAt: number = -1;
  /** SaverScenes.holdAt: start of Hold; outAt() = holdAt + NP_HOLD. */
  holdAt: number = -1;
  /** SaverScenes.askFrom: when the cut was asked for. */
  askFrom: number = -1;
  /** SaverScenes.readyAt: when the cover was reported ready. */
  readyAt: number = -1;
  /** SaverScenes.black: random Black-stage duration in ms. */
  black: number = 0;

  constructor(b: Board, ppu: number, w: number, h: number) {
    this.w = w;
    this.h = h;
    this.legs = legsMs();
    this.artX = px(Tok.npArtX, ppu);
    this.artY = px(b.npArtTop, ppu);
    this.artSide = px(b.npArt, ppu);
  }

  /** SaverScenes.cut: arms the interlude; the cover wakes on npReady(). */
  begin(now: number, black: number): void {
    this.startAt = now;
    this.askFrom = now;
    this.readyAt = -1;
    this.lightAt = -1;
    this.holdAt = -1;
    this.black = black;
  }

  clear(): void {
    this.startAt = -1;
    this.lightAt = -1;
    this.holdAt = -1;
    this.askFrom = -1;
    this.readyAt = -1;
  }

  active(): boolean {
    return this.startAt >= 0;
  }

  /** SaverScenes.npReady: the cover is on stage; Cut ends and light is on. */
  npReady(now: number): void {
    if (this.startAt < 0 || this.readyAt >= 0) {
      return;
    }
    this.readyAt = now;
    this.lightAt = now;
    this.holdAt = now;
  }

  /** SaverRun.npReady: light when the art is there, else after HOLD_CAP_MS. */
  tick(now: number, hasArt: boolean): void {
    if (this.startAt >= 0 && this.lightAt < 0 && (hasArt || now >= this.askFrom + HOLD_CAP_MS)) {
      this.npReady(now);
    }
  }

  /** SaverScenes.npZoom: when the cover zoom clock started. */
  npZoom(): number {
    if (this.startAt < 0) {
      return -1;
    }
    return this.lightAt >= 0 && this.lightAt - LIGHT_LEAD > this.startAt
      ? this.lightAt - LIGHT_LEAD : this.startAt;
  }

  /** SaverScenes.outAt. */
  outAt(): number {
    return this.holdAt < 0 ? NEVER : this.holdAt + NP_HOLD;
  }

  /** SaverScenes.nextAt: next scene starts after Out + Black. */
  nextAt(): number {
    if (this.startAt < 0 || this.holdAt < 0) {
      return NEVER;
    }
    return this.outAt() + FADE + this.black;
  }

  /** SaverScenes.stage(now), interlude branch; null when done / not armed. */
  stage(now: number): SaverStage | null {
    if (this.startAt < 0) {
      return null;
    }
    if (this.lightAt < 0 || now < this.lightAt) {
      return SaverStage.Cut;
    }
    if (now < this.npZoom() + this.legs) {
      return SaverStage.In;
    }
    if (now < this.outAt()) {
      return SaverStage.Hold;
    }
    if (now < this.outAt() + FADE) {
      return SaverStage.Out;
    }
    if (now < this.nextAt()) {
      return SaverStage.Black;
    }
    return null;
  }

  /** SaverZoom.alpha for the cover: content leg in, t16Parts ramp out. */
  alpha(now: number): number {
    const st = this.stage(now);
    if (st === SaverStage.In || st === SaverStage.Hold) {
      return contentLeg(now - this.npZoom());
    }
    if (st === SaverStage.Out) {
      const k = FADE > 0 ? Math.min(1, Math.max(0, (now - this.outAt()) / FADE)) : 1;
      return 1 - k;
    }
    return 0;
  }

  /** SaverZoom.scale for the cover: wake zoom in, t16 zoom out. */
  scale(now: number): number {
    const st = this.stage(now);
    if (st === SaverStage.In || st === SaverStage.Hold) {
      const at = this.npZoom();
      const p = at < 0 ? 0 : (now <= at ? 0 : Math.min(1, (now - at) / WAKE));
      const e = Curves.easeOut.at(p);
      return WAKE_SCALE - (WAKE_SCALE - 1) * e;
    }
    if (st === SaverStage.Out) {
      const k = FADE > 0 ? Math.min(1, Math.max(0, (now - this.outAt()) / FADE)) : 1;
      return 1 + (ZOOM - 1) * k;
    }
    return 1;
  }

  /**
   * Paints the interlude frame: black, then (In/Hold/Out) the cover scaled
   * about its centre by `scale(now)` at `alpha(now)`. `fade` is the saver's
   * own show/hide fade (SaverScenes.progress).
   */
  draw(canvas: drawing.Canvas, now: number, art: image.PixelMap | null, brush: drawing.Brush,
    fade: number, backdrop: image.PixelMap | null = null): void {
    canvas.save();
    canvas.clipRect({ left: 0, top: 0, right: this.w, bottom: this.h });
    if (backdrop !== null) {
      const info = backdrop.getImageInfoSync().size;
      const src: common2D.Rect = { left: 0, top: 0, right: info.width, bottom: info.height };
      const dst: common2D.Rect = { left: 0, top: 0, right: this.w, bottom: this.h };
      brush.setColor(WHITE);
      brush.setAlpha(Math.max(0, Math.min(255, Math.round(255 * fade))));
      canvas.saveLayer(dst, brush);
      canvas.drawImageRectWithSrc(backdrop, src, dst,
        new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR));
      canvas.restore();
    } else {
      brush.setColor({ alpha: 255, red: 0, green: 0, blue: 0 });
      brush.setAlpha(Math.round(255 * fade));
      canvas.attachBrush(brush);
      canvas.drawRect({ left: 0, top: 0, right: this.w, bottom: this.h });
      canvas.detachBrush();
    }

    const a = this.alpha(now) * fade;
    if (art !== null && a > 0.002) {
      const s = this.scale(now);
      const cx = this.artX + this.artSide / 2;
      const cy = this.artY + this.artSide / 2;
      canvas.save();
      canvas.translate(cx, cy);
      canvas.scale(s, s);
      canvas.translate(-cx, -cy);
      brush.setColor(WHITE);
      brush.setAlpha(Math.max(0, Math.min(255, Math.round(255 * a))));
      canvas.attachBrush(brush);
      canvas.drawImageRect(art, {
        left: this.artX, top: this.artY,
        right: this.artX + this.artSide, bottom: this.artY + this.artSide,
      });
      canvas.detachBrush();
      canvas.restore();
    }
    canvas.restore();
  }
}