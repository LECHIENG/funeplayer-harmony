// Ported from kit/kit/.../kit/saver/mv/SaverMv.kt (GPL-3.0-or-later), core
// slice: when the saver session runs in the MV lyric style, the cover fills
// the screen as a cover-pixel wall (slow push-in, roll and pan over a pixel
// grid) and the current timed lyric line is drawn large over it. Uses the
// MvClock dead-reckoned position and the MvPlan line plan.

import { common2D, drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { Tok } from '../../../gen/Tok';
import { SaverWords, saverPlain, saverStripped } from '../SaverWords';
import { MvClock } from './MvClock';
import { MvExpo, MvMixAt, mvExpo } from './MvExpo';
import { MvFx } from './MvFx';
import { MvCamera, MvPose } from './MvPose';
import { MvPlan, MvKind, mvLineAt, mvPlan, mvSmallInMs, mvWordFadeMs, mvOutMs } from './MvPlan';

const MV_BLACK: common2D.Color = { alpha: 255, red: 0, green: 0, blue: 0 };
const MV_WHITE: common2D.Color = { alpha: 255, red: 255, green: 255, blue: 255 };

export class MvView {
  text: string = '';
  alpha: number = 0;
  scale: number = 1;
  big: boolean = false;
  at: number = 0;
}

export class SaverMv {
  on: boolean = false;
  pos: (() => number) | null = null;
  private wantWords: SaverWords | null = null;
  words: SaverWords | null = null;
  plan: MvPlan | null = null;
  private readonly clock: MvClock = new MvClock();
  inAt: number = -1;
  private posNow: number = -1;
  private readonly view: MvView = new MvView();
  private camera: MvCamera | null = null;
  private fx: MvFx | null = null;
  private readonly pose: MvPose = new MvPose();
  private readonly expo: MvExpo = new MvExpo();
  private readonly mix: MvMixAt = new MvMixAt();

  setWords(w: SaverWords | null): void {
    this.wantWords = w;
  }

  begin(now: number): void {
    this.on = true;
    this.plan = null;
    this.words = null;
    this.inAt = now;
    this.posNow = -1;
    this.clock.reset();
  }

  drop(): void {
    this.on = false;
    this.plan = null;
    this.words = null;
  }

  track(now: number): void {
    this.inAt = now;
    this.posNow = -1;
    this.plan = null;
    this.words = null;
    this.clock.reset();
  }

  step(now: number): void {
    if (!this.on) {
      return;
    }
    this.clock.stepAt(this.pos, now);
    if (this.wantWords !== this.words) {
      this.words = this.wantWords;
      this.plan = null;
    }
    if (this.plan === null && this.words !== null && this.words.lines.length > 0
      && this.words.ms.length === this.words.lines.length) {
      this.plan = mvPlan(this.words);
    }
    this.posNow = this.clock.posAt(this.pos, now);
  }

  position(now: number): number {
    return this.clock.posAt(this.pos, now);
  }

  /** The lyric line the wall is showing at `now`, with its fade/scale. */
  current(now: number): MvView {
    this.view.text = '';
    this.view.alpha = 0;
    this.view.scale = 1;
    this.view.big = false;
    this.view.at = -1;
    const p = this.plan;
    const w = this.words;
    if (p === null || w === null || p.lines.length === 0) {
      return this.view;
    }
    const pos = this.posNow >= 0 ? this.posNow : this.position(now);
    let i = mvLineAt(p, pos);
    if (i < 0 && p.first >= 0 && pos >= p.lines[p.first].ms) {
      i = p.first;
    }
    if (i < 0 || i >= p.lines.length) {
      return this.view;
    }
    const l = p.lines[i];
    if (l.blank || l.main < 0 || l.main >= w.lines.length) {
      return this.view;
    }
    const text = saverPlain(saverStripped(w.lines[l.main]));
    if (text.length === 0) {
      return this.view;
    }
    const enter = l.kind === MvKind.Big ? mvWordFadeMs : mvSmallInMs;
    const age = Math.max(0, pos - l.ms);
    const aIn = Math.min(1, age / Math.max(1, enter));
    const off = l.ms + l.sung;
    const aOut = pos > off ? Math.max(0, 1 - (pos - off) / Math.max(1, mvOutMs)) : 1;
    const alpha = Math.min(aIn, aOut);
    if (alpha <= 0) {
      return this.view;
    }
    this.view.text = text;
    this.view.alpha = alpha;
    this.view.scale = 0.94 + 0.06 * aIn;
    this.view.big = l.kind === MvKind.Big;
    this.view.at = i;
    return this.view;
  }

  /** The cover-pixel wall: cover at MV zoom/roll over a pixel grid. */
  drawBackground(canvas: drawing.Canvas, now: number, art: image.PixelMap | null,
    w: number, h: number, brush: drawing.Brush): void {
    brush.setColor(MV_BLACK);
    brush.setAlpha(255);
    canvas.attachBrush(brush);
    canvas.drawRect({ left: 0, top: 0, right: w, bottom: h });
    canvas.detachBrush();
    if (art === null) {
      return;
    }
    if (this.camera === null || this.camera.w !== w || this.camera.h !== h) {
      this.camera = new MvCamera(w, h);
      this.fx = new MvFx(w, h);
      this.camera.reset();
    }
    const pos = this.posNow >= 0 ? this.posNow : this.position(now);
    if (this.plan !== null) {
      this.camera.pose(this.plan, pos, now, this.pose);
      mvExpo(this.plan, pos, 256, this.expo);
    } else {
      this.camera.pose(null, pos, now, this.pose);
      this.expo.set(256, 0);
    }
    const z = this.pose.scale;
    const panX = this.pose.sx;
    const panY = this.pose.sy;
    const roll = this.pose.roll;
    const dw = w * z;
    const dh = h * z;
    canvas.save();
    canvas.translate(w / 2, h / 2);
    canvas.rotate(roll, 0, 0);
    brush.setColor(MV_WHITE);
    brush.setAlpha(255);
    canvas.attachBrush(brush);
    canvas.drawImageRect(art, { left: -dw / 2 + panX, top: -dh / 2 + panY,
      right: dw / 2 + panX, bottom: dh / 2 + panY });
    canvas.detachBrush();
    canvas.restore();
    // 原版的像素网格在软件画布上会变成明显的黑色矩形网格，这里不再绘制，
    // 只保留封面墙本身的缩放/平移/滚动。
    // MvExpo gain/lift 在原版是像素着色器的曝光/提亮参数，不是往画面上盖白色蒙版。
    // 这里只做轻量压暗；gain>1 和正 lift 直接忽略，避免整屏白色闪块。
    if (this.expo.gain < 256) {
      const ga = Math.min(120, Math.round((256 - this.expo.gain) * 0.45));
      if (ga > 0) {
        brush.setColor(MV_BLACK);
        brush.setAlpha(ga);
        canvas.attachBrush(brush);
        canvas.drawRect({ left: 0, top: 0, right: w, bottom: h });
        canvas.detachBrush();
      }
    }
    if (this.expo.lift < 0) {
      const la = Math.min(80, Math.round(-this.expo.lift / 4));
      if (la > 0) {
        brush.setColor(MV_BLACK);
        brush.setAlpha(la);
        canvas.attachBrush(brush);
        canvas.drawRect({ left: 0, top: 0, right: w, bottom: h });
        canvas.detachBrush();
      }
    }
    if (this.fx !== null) {
      this.fx.ops(canvas, brush, pos, 1);
    }
    void this.mix;
  }

  /** Shared entry for any host (saver, artist page): ground at the given fade. */
  drawShared(canvas: drawing.Canvas, now: number, art: image.PixelMap | null,
    w: number, h: number, brush: drawing.Brush, alpha: number): void {
    if (alpha <= 0.001) {
      return;
    }
    this.drawBackground(canvas, now, art, w, h, brush);
  }
}