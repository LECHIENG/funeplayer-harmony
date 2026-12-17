// Ported 1:1 from kit/screens/.../music/nowplaying/NpPaint.kt (GPL-3.0-or-later),
// the `NpPaint` class (lines 423-589) that implements the transition painter's
// `PagePaint` for the now-playing page.
//
// Decision mirror (NpPaint.kt):
//   * chrome / header / item / grounded / kind / top / bottom / count are the
//     plain constants the original declares; rowY / ground / row are empty.
//   * `nowPlaying` is true; every other base PagePaint member stays at its
//     default.
//   * `npRing` reads the half holding the back ring and offsets its ringRect by
//     that half's origin; `npStillRing` translates to that half and clips the
//     back ring. `npPart` routes through `partAt` into the private `page` loop,
//     mirroring the NpOut / NpIn / NpRing part selection.
//   * `npLeaveBands` / `npArtTop` are the base defaults: the original NpPaint
//     does not override them (null / -1), and this port keeps that decision.
//
// Conventions follow MoveTypes.ets: the DrawScope receiver is an explicit
// `canvas: drawing.Canvas` first argument; `rec` / `name` are gone; alpha goes
// through kit/Alpha.ets. Drawing reuses the kit/np family already ported here
// (NpDraw / NpLayout / NpPaint / NpSplit / Track / NowPlayingModel) — no second
// draw layer.

import { drawing, common2D } from '@kit.ArkGraphics2D';
import { Edges } from '../Edges';
import { Chrome } from '../Chrome';
import { Word } from '../text/Words';
import { PageKind } from '../stack/PageStack';
import { Part } from '../motion/PageMove';
import { PagePaint, clipped, shifted } from '../stack/MoveTypes';
import { NpLayout, NpRect } from './NpLayout';
import { NpHalf, NpPart, halvesHolding, npHalf } from './NpSplit';
import { Inks, Ink, NpInks, NpMeasure, NpInk, npBackRing, npRings, npParts, npArt, npTop, npTitle, npMark, npTimeBand } from './NpDraw';
import { NpBackLook, NpFrame, npFrame, penPx } from './NpPaint';
import { NpShown } from './Track';
import { drawWord } from '../text/Draw';
import { NowPlayingModel } from './NowPlayingModel';
import { LyricTable, LyricRows } from './LyricTable';
import { LyricsInk, npLyricColumn, npLyricPlain, lyricPlain, lyricPlainBar, lyricAt } from './LyricsDraw';
import { LyricsModel, LYRIC_VIEW_COLUMN, LYRIC_VIEW_PLAIN } from './LyricsModel';
import { Role, Roles, fx, px } from '../Fonts';
import type { ArtImage } from '../art/Art';
import { StatusInk } from '../Status';
import { alpha255 } from '../Alpha';

function f(v: number): number {
  return Math.fround(v);
}

// 切歌滑动时 faded() 每帧会被封面/文字/控件调用十几次；按嵌套深度预分配
// Brush + Rect 槽位复用，避免逐帧 new。
const fadeBrushSlots: drawing.Brush[] = [];
const fadeRectSlots: common2D.Rect[] = [];
const fadeFullSlots: common2D.Rect[] = [];
let fadeDepth = 0;

/**
 * `npNanosAt(now)` under one wall clock.
 *
 * The original reads `SystemClock.elapsedRealtimeNanos()` and subtracts the
 * uptime that has passed since the frame's `now`; this port has a single
 * `Date.now()` clock for both, so the frame's own nanos are the answer.
 */
const NANOS_PER_MS = 1000000;

/**
 * One half of the split window and its per-half text-ink cache, as Kotlin's
 * `Pair<NpHalf, NpInks>`.
 */
export class NpHalfInk {
  readonly half: NpHalf;
  readonly inks: NpInks;

  constructor(half: NpHalf, inks: NpInks) {
    this.half = half;
    this.inks = inks;
  }
}

/** `NpPaint` from NpPaint.kt, the now-playing page's `PagePaint` adapter. */
export class NpPagePaint extends PagePaint {
  private readonly g: NpLayout;
  private readonly m: NowPlayingModel;
  private readonly halves: NpHalfInk[];
  private readonly art: () => ArtImage | null;
  private readonly artOf: (track: number | null) => ArtImage | null;
  private readonly accent: drawing.Brush;
  private readonly hideFocus: () => boolean;
  private readonly status: () => StatusInk | null;
  private readonly accentOff: boolean;
  private readonly inks: Inks;
  // `NpLyrics`'s `remember(m.gen, shown.title, shown.next, t, g)` ink cache
  // (LyricsPaint.kt:270): rebuilt only when the lyric text, the title or the
  // next line changes, so a frame does not re-wrap the plain list.
  private lyricInk: LyricsInk | null = null;
  private lyricInkKey: string = '';
  // 统一切歌转场的文字排版缓存：旧曲目卡片和新曲目卡片各保留一份，避免每帧重排。
  private readonly measure: NpMeasure;
  private swKeys: NpShown[] = [];
  private swInks: NpInk[] = [];
  private swVariant: boolean = false;

  constructor(g: NpLayout, m: NowPlayingModel, halves: NpHalfInk[],
    art: () => ArtImage | null, accent: drawing.Brush,
    hideFocus: () => boolean = () => true,
    status: () => StatusInk | null = () => null,
    accentOff: boolean = false,
    artOf: (track: number | null) => ArtImage | null = (): ArtImage | null => null) {
    super();
    this.g = g;
    this.m = m;
    this.halves = halves;
    this.art = art;
    this.artOf = artOf;
    this.accent = accent;
    this.hideFocus = hideFocus;
    this.status = status;
    this.accentOff = accentOff;
    this.inks = new Inks(Ink.WHITE);
    this.measure = new NpMeasure(g);
  }

  private swipeInk(n: NpShown): NpInk {
    if (this.swVariant !== this.m.variant) {
      this.swVariant = this.m.variant;
      this.swKeys = [];
      this.swInks = [];
    }
    for (let i = 0; i < this.swKeys.length; i++) {
      if (this.swKeys[i].equals(n)) {
        return this.swInks[i];
      }
    }
    const made = this.measure.ink(n, this.m.variant);
    if (this.swKeys.length >= 3) {
      this.swKeys.shift();
      this.swInks.shift();
    }
    this.swKeys.push(n);
    this.swInks.push(made);
    return made;
  }

  /**
   * 统一切歌转场（C 方案）：封面、标题/歌手/专辑、标记、时间、控件、背景
   * 全部由同一个 slideOffset 弹簧位移驱动，旧卡片与新卡片位置/透明度连续，
   * 不再出现封面在滑、文字突然硬切或背景跳变。
   */
  private drawSwipePage(canvas: drawing.Canvas, h: NpHalf, now: number, k: NpInks,
    parts: number): void {
    const m = this.m;
    const g = h.g;
    const inks = this.inks;
    const fr = npFrame(m, g, now, this.hideFocus());
    const sl = m.slide;
    const wPx = Math.max(1, px(g.s.w, g.p));
    const oPx = f(f(m.slideOffset(now)) * f(g.p));
    const t = Math.min(1, Math.abs(oPx) / wPx);
    // 控件/进度/返回环是常驻框架：随拖动轻微呼吸，首尾回到精确 1.0，切换零跳变。
    const chromeA = 1 - 0.22 * Math.sin(t * Math.PI);
    const outN = m.heldShown();
    const inN = m.shown;
    const dual = sl.target !== null && outN.track !== null && inN.track !== null
      && outN.track !== inN.track;
    const inkOut = this.swipeInk(dual ? outN : inN);
    const inkIn = dual ? this.swipeInk(inN) : inkOut;
    const offOut = dual ? oPx - sl.dir * wPx : oPx;
    const offIn = dual ? oPx : oPx;
    const drawTop = (): void => {
      if ((parts & (1 << NpPart.Top)) === 0) {
        return;
      }
      if (dual) {
        this.swipeTop(canvas, g, inkOut, offOut, wPx);
        this.swipeTop(canvas, g, inkIn, offIn, wPx);
      } else {
        this.swipeTop(canvas, g, inkOut, offOut, wPx);
      }
    };
    const drawTitle = (): void => {
      if ((parts & (1 << NpPart.Title)) === 0) {
        return;
      }
      if (dual) {
        this.swipeTitle(canvas, g, inkOut, offOut, wPx);
        this.swipeTitle(canvas, g, inkIn, offIn, wPx);
      } else {
        this.swipeTitle(canvas, g, inkOut, offOut, wPx);
      }
    };
    if ((parts & (1 << NpPart.Back)) !== 0) {
      npBackRing(canvas, inks, g, fr.back, chromeA, false);
    }
    drawTop();
    if ((parts & (1 << NpPart.Art)) !== 0) {
      npArt(canvas, inks, g, this.art(), m.variant, 1.0, fr.art, fr.text.covers, this.artOf);
    }
    if ((parts & (1 << NpPart.Mark)) !== 0) {
      // 麦克风标记跟随封面卡片（透明度随离中心距离淡出）。
      const ma = f(1 - t);
      if (ma > 0.01) {
        const dx = f(oPx * 0.34);
        canvas.save();
        canvas.translate(dx, 0);
        npMark(canvas, inks, g, fr.mark, ma);
        canvas.restore();
      }
    }
    if ((parts & (1 << NpPart.Times)) !== 0) {
      npTimeBand(canvas, inks, this.accent, g, k.shownTime(now, now * NANOS_PER_MS),
        fr.text.shown.durationMs, 1.0);
    }
    drawTitle();
    if ((parts & (1 << NpPart.Rings)) !== 0) {
      npRings(canvas, inks, g, fr.rings, chromeA);
    }
  }

  private swipeTop(canvas: drawing.Canvas, g: NpLayout, ink: NpInk, offset: number, wPx: number): void {
    const t = Math.min(1, Math.abs(offset) / wPx);
    const a = 1 - t;
    if (a <= 0.01) {
      return;
    }
    canvas.save();
    canvas.translate(Math.round(offset * 0.34), Math.round(-8 * t * (offset < 0 ? 1 : -1)));
    npTop(canvas, this.inks, g, ink, this.m.variant, a, g.s.heightPx);
    canvas.restore();
  }

  private swipeTitle(canvas: drawing.Canvas, g: NpLayout, ink: NpInk, offset: number, wPx: number): void {
    const t = Math.min(1, Math.abs(offset) / wPx);
    const a = 1 - t;
    if (a <= 0.01) {
      return;
    }
    canvas.save();
    canvas.translate(Math.round(offset * 0.34), Math.round(-8 * t * (offset < 0 ? 1 : -1)));
    npTitle(canvas, this.inks, g, ink, this.m.variant, a, g.s.heightPx);
    canvas.restore();
  }

  // ------------------------------------------------------------- base facts

  chrome(): Chrome | null {
    return null;
  }

  header(): Word | null {
    return null;
  }

  item(): number {
    return -1;
  }

  grounded(): boolean {
    return false;
  }

  kind(): PageKind {
    return PageKind.Plain;
  }

  top(): number {
    return 0;
  }

  bottom(): number {
    return this.g.s.heightPx;
  }

  count(): number {
    return 0;
  }

  rowY(i: number): number {
    return 0;
  }

  ground(canvas: drawing.Canvas, leave: number, arrive: number): void {
  }

  row(canvas: drawing.Canvas, i: number, y: number, now: number): void {
  }

  nowPlaying(): boolean {
    return true;
  }

  // ------------------------------------------------------------- np ring

  npRing(): Edges | null {
    const h = halvesHolding(this.halfList(), NpPart.Back);
    const r = h.g.ringRect;
    const y = h.y - h.dy;
    return new Edges(r.x0 + h.x, r.y0 + y, r.x1 + h.x, r.y1 + y);
  }

  npStillRing(canvas: drawing.Canvas, now: number): void {
    const h = halvesHolding(this.halfList(), NpPart.Back);
    const r = h.g.ringRect;
    shifted(canvas, f(h.x), f(h.y - h.dy), () => {
      clipped(canvas, r.x0, r.y0, r.x1, r.y1, () => {
        npBackRing(canvas, this.inks, h.g, new NpBackLook(false, 0.0), 1.0, false);
      });
    });
  }

  // ------------------------------------------------------------ np parts

  npPart(canvas: drawing.Canvas, part: Part, now: number): void {
    this.partAt(canvas, part, now, 1.0);
  }

  rest(canvas: drawing.Canvas, now: number): void {
    this.page(canvas, now, null, (shown: number): number => shown, 1.0);
  }

  private partAt(canvas: drawing.Canvas, part: Part, now: number, a: number): void {
    if (part === Part.NpOut) {
      this.page(canvas, now, null, (shown: number): number =>
        shown & ~(1 << NpPart.Back) & ~(1 << NpPart.Status), a);
      return;
    }
    const clipOf = (h: NpHalf): NpRect | null => {
      if (part === Part.NpRing) {
        return h.g.ringRect;
      }
      const r = h.g.partRects(this.m.variant, false).get(part);
      return r === undefined ? null : r;
    };
    const partsOf = (shown: number): number => {
      if (part === Part.NpRing) {
        return shown & (1 << NpPart.Back);
      }
      return shown & ~(1 << NpPart.Back);
    };
    this.page(canvas, now, clipOf, partsOf, a);
  }

  /**
   * `page`: walk the halves, clip each to its part rect, draw the frame's
   * owned parts. A half that holds the back ring draws that ring in its own
   * translated pass (`whole`); the rest of its parts draw through `npHalf`.
   */
  private page(canvas: drawing.Canvas, now: number,
    clipOf: ((h: NpHalf) => NpRect | null) | null,
    partsOf: (shown: number) => number, a: number): void {
    for (let i = 0; i < this.halves.length; i++) {
      const h = this.halves[i].half;
      const k = this.halves[i].inks;
      const shown = partsOf(h.parts);
      if (shown === 0) {
        continue;
      }
      let r: NpRect | null = null;
      if (clipOf !== null) {
        r = clipOf(h);
        if (r !== null && (r.w <= 0 || r.h <= 0)) {
          continue;
        }
      }
      const whole = !h.flat && (shown & (1 << NpPart.Back)) !== 0;
      const inHalf = whole ? shown & ~(1 << NpPart.Back) : shown;
      const body = (ring: boolean): void => {
        const draw = (): void => {
          const art = this.art();
          const fr: NpFrame = npFrame(this.m, h.g, now, this.hideFocus());
          if (ring) {
            npBackRing(canvas, this.inks, h.g, fr.back, 1.0, false);
          } else if (this.lyricsNow(now) && (inHalf & (1 << NpPart.Top)) !== 0) {
            // `NowPlayingLayer.kt:242-256`: when the lyrics page is on, the back
            // ring and the transport rings stay, and the top / art / title /
            // mark / times band is replaced by `NpLyrics`.
            if ((inHalf & (1 << NpPart.Back)) !== 0) {
              npBackRing(canvas, this.inks, h.g, fr.back, 1.0, false);
            }
            this.drawLyrics(canvas, h, now);
            if ((inHalf & (1 << NpPart.Rings)) !== 0) {
              npRings(canvas, this.inks, h.g, fr.rings, 1.0);
            }
          } else if (clipOf === null && this.m.slideBusy()) {
            this.drawSwipePage(canvas, h, now, k, inHalf);
          } else {
            npParts(canvas, this.inks, this.accent, h.g, fr, k.shownInk(now),
              k.shownTime(now, now * NANOS_PER_MS), art, this.m.variant, inHalf, this.artOf);
          }
        };
        const c: NpRect | null = ring && r !== null
          ? new NpRect(
            r.x0 > 0 ? r.x0 : Math.min(r.x0, h.g.ringRect.x0),
            r.y0 > 0 ? r.y0 : Math.min(r.y0, h.g.ringRect.y0),
            r.x1, r.y1)
          : r;
        if (c === null) {
          this.faded(canvas, a, null, draw);
        } else {
          clipped(canvas, c.x0, c.y0, c.x1, c.y1, () => {
            this.faded(canvas, a, c, draw);
          });
        }
      };
      if (whole) {
        shifted(canvas, f(h.x), f(h.y - h.dy), () => body(true));
      }
      if (inHalf !== 0) {
        npHalf(canvas, h, () => body(false));
      }
    }
  }

  /**
   * `faded`: draw `body` inside a layer faded by `a`. A full alpha skips the
   * layer, exactly as the original's `faded` does.
   */
  private faded(canvas: drawing.Canvas, a: number, r: NpRect | null,
    body: () => void): void {
    if (a >= 1) {
      body();
      return;
    }
    const idx = fadeDepth;
    fadeDepth = idx + 1;
    while (fadeBrushSlots.length <= idx) {
      fadeBrushSlots.push(new drawing.Brush());
      fadeRectSlots.push({ left: 0, top: 0, right: 0, bottom: 0 });
      fadeFullSlots.push({ left: 0, top: 0, right: 0, bottom: 0 });
    }
    const brush = fadeBrushSlots[idx];
    brush.setAlpha(alpha255(a));
    let rect: common2D.Rect;
    if (r === null) {
      rect = fadeFullSlots[idx];
      rect.left = 0;
      rect.top = 0;
      rect.right = canvas.getWidth();
      rect.bottom = canvas.getHeight();
    } else {
      rect = fadeRectSlots[idx];
      rect.left = r.x0;
      rect.top = r.y0;
      rect.right = r.x1;
      rect.bottom = r.y1;
    }
    canvas.saveLayer(rect, brush);
    try {
      body();
    } finally {
      fadeDepth = idx;
      canvas.restore();
    }
  }

  /** `photoCredit`: the attribution line under the artist backdrop. */
  drawPhotoCredit(canvas: drawing.Canvas, text: string): void {
    if (text.length === 0) {
      return;
    }
    const word = new NpMeasure(this.g).word(text, Roles.npViewAlbum);
    this.inks.brush.setColor(Ink.WHITE);
    this.inks.brush.setAlpha(alpha255(0.72));
    drawWord(canvas, this.inks.brush, word, penPx(this.g.textX64),
      this.g.s.heightPx - 56);
  }

  /**
   * `lyricsNow` (NowPlayingLayer.kt:190): the lyrics page is on, taking the
   * two-stage fade into account — the page still draws while it fades out, and
   * only the NP parts draw while it fades in.
   */
  private lyricsNow(now: number): boolean {
    if (!this.m.lyricsView) {
      return false;
    }
    const l = this.m.lyrics;
    const fade = l.fade(now);
    const on = l.on(this.m.variant);
    return fade !== null && fade.from ? !on : on;
  }

  /**
   * `NpLyrics` (LyricsPaint.kt:262-310): one frame of the lyrics page. The
   * original's `LaunchedEffect` loop runs `stepTo` + `view` every frame and
   * draws Blank / Plain / Column; this port draws synchronously from the page's
   * own frame, so the same calls run here once per frame.
   */
  private drawLyrics(canvas: drawing.Canvas, h: NpHalf, now: number): void {
    const m = this.m;
    const l = m.lyrics;
    const ink = this.lyricInkOf(l, h.g);
    const at = lyricAt(m, now, now * NANOS_PER_MS);
    l.stepTo(now);
    const v = l.view(now, at);
    // `roleStyle(..., Ink.white, ...)` (LyricsPaint.kt): the lyric words draw
    // white, so the shared brush is re-inked before the rows drive its alpha.
    this.inks.brush.setColor(Ink.WHITE);
    if (v.kind === LYRIC_VIEW_PLAIN) {
      const plain = lyricPlain(h.g, ink.t);
      l.plainRows(plain.spec, ink.plain.length);
      // `touch.moving || touch.scroll.dragging` is the plain list's drag; the
      // list touch is not wired into this page yet, so it is `false`.
      l.plainFade.track(lyricPlainBar(h.g, plain, l) !== null, false, now);
      npLyricPlain(canvas, this.inks.brush, h.g, l, ink, now, 1.0);
    } else if (v.kind === LYRIC_VIEW_COLUMN) {
      const c = LyricRows.column(ink.t, v.from, v.to, v.p, fx(h.g.p), ink.lines, ink.next, ink);
      npLyricColumn(canvas, this.inks.brush, h.g, c, ink, 1.0);
    }
  }

  /**
   * `remember(m.gen, shown.title, shown.next, t, g) { LyricsInk(...) }`
   * (LyricsPaint.kt:270-273): the lyric ink, rebuilt when its inputs change.
   */
  private lyricInkOf(l: LyricsModel, g: NpLayout): LyricsInk {
    const shown = this.m.shown;
    const key = `${l.gen}|${shown.title}|${shown.next}`;
    if (this.lyricInk === null || this.lyricInkKey !== key) {
      const t = LyricTable.of(g.s);
      const lines = l.lines.map((x) => x.text);
      this.lyricInk = new LyricsInk(t, g, lines, shown.title, shown.next, l.plain);
      this.lyricInkKey = key;
    }
    return this.lyricInk;
  }

  private halfList(): NpHalf[] {
    const out: NpHalf[] = [];
    for (let i = 0; i < this.halves.length; i++) {
      out.push(this.halves[i].half);
    }
    return out;
  }
}
