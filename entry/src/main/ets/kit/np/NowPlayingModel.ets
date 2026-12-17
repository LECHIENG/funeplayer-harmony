// Ported 1:1 from kit/screens/.../nowplaying/NowPlaying.kt (GPL-3.0-or-later).
//
// Fidelity notes. This is the whole `NowPlayingModel` state machine plus
// `NpSlide` and `NpAct`; the `@Composable` layer (NowPlayingLayer.kt) and the
// drawing layer (NpPaint.kt) are separate stages. Kotlin's Float is 32-bit, so
// every Float boundary below is reproduced with Math.fround:
//   * `progress(e, d)` divides a Long by a Long in Float and coerces
//   * `idleAlpha` lerps in Float
//   * `slideOffset` multiplies `slide.from` by a Float curve value
//   * `seekX` / `slide.d` / `slide.from` / `slide.w` / `slide.lock` are Floats
//   * `Press` and `Curves` already return Floats from the motion port
// Kotlin's `Long` division truncates toward zero (`Math.trunc`), and
// `Math.abs` on a Long is reproduced directly.
//
// Not ported here, because they are coroutine / raster work belonging to a
// later stage: `readStarts` / `readEnds` / `noRead` (the queue read pipeline),
// `NpWarm`, and the `ImageBitmap` fields `art` / `artKey` / `shownArt`. The
// reference dump covers the first group so a later port can be checked against
// it. `artKey` / `artRef` / `artId` are kept as inert fields.

import { Tok } from '../../gen/Tok';
import { fx } from '../Fonts';
import { Edges } from '../Edges';
import { Glow } from '../Glow';
import { Curves } from '../motion/Curves';
import { Press } from '../motion/Motion';
import { Dir, Frame, VariantMotion } from '../motion/VariantMotion';
import { NP_BACK, NP_HEART, NP_MARK, NP_PRESSES, NP_RINGS, NpLayout } from './NpLayout';
import { Anchor, ArtRef, LibraryState, NpQueueRead, NpReadKey, NpShown, PhoneRepeat, PhoneTrack, PlayerState, Repeat } from './Track';
import type { ArtImage, Pic } from '../art/Art';
import type { NpWarm } from './NpArt';
import { LyricTable } from './LyricTable';
import { LyricsModel } from './LyricsModel';

function f(v: number): number {
  return Math.fround(v);
}

/** Kotlin's `Long` truncation of a Float: toward zero. */
function toLong(v: number): number {
  return v < 0 ? Math.ceil(v) : Math.floor(v);
}

/** `progress(e, d)`: Float division of two Longs, coerced to 0..1. */
function progress(e: number, d: number): number {
  if (d > 0) {
    const v = f(f(e) / f(d));
    return v < 0 ? 0 : (v > 1 ? 1 : v);
  }
  return 1.0;
}

function lerp(a: number, b: number, t: number): number {
  return f(f(a) + f(f(f(b) - f(a)) * f(t)));
}

/** `NpSlide`: the track-swipe gesture's mutable state. */
export class NpSlide {
  touch: boolean = false;
  armed: boolean = false;
  locked: boolean = false;
  live: boolean = false;
  up: boolean = false;
  lock: number = 0.0;
  d: number = 0.0;
  from: number = 0.0;
  w: number = 0.0;
  start: number | null = null;
  next: number | null = null;
  prev: number | null = null;
  target: number | null = null;
  dir: number = 0;
  upAt: number = -1;
  landAt: number = -1;
  landedAt: number = -1;
  shownAt: number = -1;
  cap: number = 0;
  /** 跟手切歌松手时的初速度（设计单位/ms）与弹簧落位开关。 */
  vel: number = 0.0;
  spring: boolean = false;
}

/** 松手落位的欠阻尼弹簧：先顺手指方向滑到位，再轻轻回弹一下收住（Q 弹感）。
   *  ω=27/s、阻尼比 0.60：约 145ms 到回弹峰值、约 380ms 内收住。 */
const SLIDE_SPRING_OMEGA: number = 0.028;
const SLIDE_SPRING_ZETA: number = 0.58;
const SLIDE_SPRING_DECAY: number = SLIDE_SPRING_OMEGA * SLIDE_SPRING_ZETA;
const SLIDE_SPRING_WD: number = SLIDE_SPRING_OMEGA * Math.sqrt(1.0 - SLIDE_SPRING_ZETA * SLIDE_SPRING_ZETA);
const SLIDE_SPRING_MIN_MS: number = 220;
const SLIDE_SPRING_SETTLE_MS: number = 480;
const SLIDE_EDGE_MAX: number = 0.32;

/**
 * `NpAct`, as a constant set.
 *
 * An enum would be the natural shape, but this file also runs under Node's
 * strip-only TypeScript, which does not lower enums — and ArkTS rejects an
 * untyped object literal. Static fields keep `Object.keys` working, which the
 * verifier uses for the action names.
 */
export class NpAct {
  static readonly None: number = 0;
  static readonly Back: number = 1;
  static readonly Queue: number = 2;
  static readonly Favorite: number = 3;
  static readonly Lyrics: number = 4;
  static readonly LyricsSheet: number = 5;
  static readonly Controls: number = 6;
  static readonly Shuffle: number = 7;
  static readonly Repeat: number = 8;
  static readonly Toggle: number = 9;
  static readonly Info: number = 10;
  static readonly LyricsOther: number = 11;
}

/** `NpAct`'s names, indexed by value, as `NpAct.entries` in Kotlin. */
export const NP_ACT_NAMES: string[] = ['None', 'Back', 'Queue', 'Favorite', 'Lyrics', 'LyricsSheet',
  'Controls', 'Shuffle', 'Repeat', 'Toggle', 'Info', 'LyricsOther'];

/** `NowPlayingModel.IDLE` etc. are `Tok` reads, so they are getters here. */
export class NowPlayingModel {
  static get IDLE(): number {
    return toLong(Tok.motion_idle);
  }

  static get IDLE_FADE(): number {
    return toLong(Tok.motion_idleFade);
  }

  static get TICK(): number {
    return toLong(Tok.motion_progress);
  }

  static get SLIDE_LAND(): number {
    return toLong(Tok.motion_npSlideLand);
  }

  static get SLIDE_TEXT_DELAY(): number {
    return toLong(Tok.motion_npSlideTextDelay);
  }

  static readonly SLIDE_REST: number = 1.0;
  static readonly HOLD_CAP: number = 500;
  static readonly NANOS_MS: number = 1000000;
  static readonly SHUFFLE: string = 'shuffle';
  static readonly REPEAT: string = 'repeat';
  static readonly REPEAT_ONE: string = 'repeatOne';
  static readonly HEART: string = 'heart';
  static readonly PLAY: string = 'play';
  static readonly PAUSE: string = 'pause';

  shown: NpShown = NpShown.NONE;
  state: PlayerState = PlayerState.NONE;
  phone: PhoneTrack | null = null;
  favorite: boolean = false;
  mark: boolean = false;
  artKey: object | null = null;
  artFor: number | null = null;
  bare: number | null = null;
  private artLate: number | null = null;
  private artFrom: number = -1;
  artPhone: boolean = false;
  artPic: Pic | null = null;
  artRef: ArtRef | null = null;
  artId: object | null = null;
  artSide: number = 0;
  /** The decoded cover the page draws, or null while it is missing. */
  art: ArtImage | null = null;
  /** A cover decoded ahead of the page (the quickplay warm path). */
  warm: NpWarm | null = null;
  ring: number = 0;
  titleFocus: boolean = false;
  revision: number = 0;
  seeking: boolean = false;
  seekX: number = 0.0;
  phoneShuffle: boolean = false;
  phoneRepeat: boolean = false;
  seekBand: Edges | null = null;
  private bandOwner: object | null = null;

  readonly lyrics: LyricsModel = new LyricsModel();
  lyricsView: boolean = false;

  readonly press: Press[] = [];
  readonly titleGlow: Glow = new Glow();

  private held: NpShown = NpShown.NONE;
  private heldMark: boolean = false;
  private varEdge: boolean = false;
  private varIn: boolean = false;
  private varAt: number = -1;
  heldPos: number = 0;
  bottomBand: boolean = true;
  private heldNout: boolean = false;
  keySeekPos: number = -1;
  keySeekDur: number = 0;
  private inputAt: number = 0;
  private idle: boolean = false;
  private idleAt: number = -1;
  private idleFrom: number = 1.0;
  private idleTo: number = 1.0;
  private touchDown: boolean = false;
  private markDown: boolean = false;
  mvHost: boolean = false;
  private downX: number = 0.0;
  private downY: number = 0.0;
  private seekTrack: number | null = null;
  private geoSeek: number = 0;
  private cancelled: boolean = false;

  slide: NpSlide = new NpSlide();
  prevId: number | null = null;
  nextId: number | null = null;

  // The queue read pipeline (NowPlaying.kt): `readKey` is what the current read
  // was asked for, `queueRead` is how the last one ended, `starts` is the
  // monotonic serial handed to each key.
  readKey: NpReadKey | null = null;
  queueRead: NpQueueRead | null = null;
  private starts: number = 0;

  constructor() {
    for (let i = 0; i < NP_PRESSES; i++) {
      const p = new Press();
      p.scaled = i === NP_MARK;
      this.press.push(p);
    }
  }

  get variant(): boolean {
    return this.phone !== null;
  }

  lyricsShown(): boolean {
    return this.lyricsView && this.lyrics.shown(this.variant);
  }

  get keySeeking(): boolean {
    return this.keySeekPos >= 0;
  }

  get variantHeld(): boolean {
    return this.varEdge;
  }

  get artStart(): number {
    return this.artFrom;
  }

  get artPending(): boolean {
    return this.artLate !== null;
  }

  /**
   * `shownArt`: the cover to draw, or null while it does not belong to the row
   * on screen.
   *
   * The original filters on `artFor == shown.track` so a decode that lands after
   * a track change never paints over the new row; in the variant it takes the
   * phone's cover instead, and `artPhone` says which of the two is in `art`.
   */
  get shownArt(): ArtImage | null {
    if (this.art === null) {
      return null;
    }
    return this.variant ? (this.artPhone ? this.art : null)
      : (!this.artPhone && this.artFor === this.shown.track ? this.art : null);
  }

  private bump(): void {
    this.revision++;
  }

  /**
   * `readStarts`: hands out the next serial and records the key.
   *
   * Kotlin does `key(++starts).also { readKey = it }` — the pre-increment means
   * the first serial is 1, and `readKey` is set only after the key is built, so
   * a key builder that reads `readKey` sees the previous one.
   */
  readStarts(key: (serial: number) => NpReadKey): NpReadKey {
    this.starts++;
    const k = key(this.starts);
    this.readKey = k;
    return k;
  }

  noRead(): void {
    this.readKey = null;
  }

  readEnds(r: NpQueueRead): void {
    this.queueRead = r;
  }

  private phoneIs(p: PhoneTrack | null): void {
    const edge = (p === null) !== (this.phone === null);
    this.phone = p;
    if (!edge) {
      return;
    }
    this.lyrics.land(p !== null);
    this.varEdge = true;
  }

  variantRuns(now: number, gate: boolean, held: boolean): boolean {
    if (!this.varEdge) {
      return false;
    }
    this.varEdge = false;
    const fr = this.variantFade(now);
    const run = gate && (fr !== null || held);
    this.varIn = this.variant;
    this.varAt = run ? now : -1;
    this.bump();
    return run && (fr === null || !fr.from);
  }

  variantLand(): void {
    if (!this.varEdge && this.varAt < 0) {
      return;
    }
    this.varEdge = false;
    this.varAt = -1;
    this.bump();
  }

  variantFade(now: number): Frame | null {
    if (this.varAt < 0) {
      return null;
    }
    const d = this.varIn ? Dir.In : Dir.Out;
    const e = now - this.varAt;
    return e < VariantMotion.total(d) ? VariantMotion.frame(d, e) : null;
  }

  variantFading(now: number): boolean {
    return this.varEdge || this.variantFade(now) !== null;
  }

  feedState(s: PlayerState): void {
    if (s.equals(this.state) && this.phone === null) {
      return;
    }
    this.state = s;
    this.phoneIs(null);
    this.bump();
  }

  feedPhone(p: PhoneTrack): void {
    if (p.equals(this.phone)) {
      return;
    }
    this.phoneIs(p);
    this.bump();
  }

  sync(n: NpShown, now: number): void {
    this.shown = n;
    const tg = this.slide.target;
    if (tg !== null && n.track === tg && this.slide.shownAt < 0) {
      this.slide.shownAt = now;
    } else if (tg !== null && n.track !== tg && n.track !== this.slide.start) {
      this.slide = new NpSlide();
    }
    this.bump();
    this.stepTo(now);
  }

  changed(n: NpShown, now: number): void {
    const tg = this.slide.target;
    if (tg !== null && n.track === tg) {
      this.shown = n;
      if (this.slide.shownAt < 0) {
        this.slide.shownAt = now;
      }
      this.bump();
      return;
    }
    if (tg !== null) {
      // 成功切歌时 player 会同步换到下一首：如果队列顺序和快照 nextId 不一致
      // （随机播放/队列重排），这里绝不能把正在落位的 slide 丢掉，否则新封面
      // 会直接瞬移到位。把落位目标改成真实的新曲目，弹簧继续把卡片滑进来。
      const inFlight = this.slide.landAt >= 0 && this.slide.landedAt < 0;
      if (inFlight && n.track !== null) {
        this.slide.target = n.track;
        if (this.slide.shownAt < 0) {
          this.slide.shownAt = now;
        }
      } else {
        this.slide = new NpSlide();
      }
    }
    if (this.slide.armed && n.track !== this.slide.start) {
      if (this.slide.live || f(this.slide.d) !== 0) {
        this.slide.up = true;
        this.slide.upAt = now;
        this.slide.landAt = now;
        this.slide.from = this.slide.d;
      }
      this.slide.armed = false;
      this.slide.live = false;
      this.slide.start = null;
      this.slide.next = null;
      this.slide.prev = null;
    }
    if (!n.equals(this.shown)) {
      this.shown = n;
    }
    this.bump();
  }

  /** 切歌动画期间的旧曲目快照（NpPagePaint 的统一转场取旧标题/歌手/时长）。 */
  heldShown(): NpShown {
    return this.held;
  }

  shownAt(now: number): NpShown {
    return this.slideHeld(now) ? this.held : this.shown;
  }

  markAt(now: number): boolean {
    return this.slideHeld(now) ? this.heldMark : this.mark;
  }

  stepTo(now: number): void {
    if (!this.idle && now - this.inputAt >= NowPlayingModel.IDLE) {
      this.idle = true;
      this.fadeIdle(now, Tok.motion_idleAlpha);
    }
    for (let k = 0; k < NP_PRESSES; k++) {
      this.press[k].draw(now);
    }
    this.slideStep(now);
    this.lyrics.stepTo(now);
    if (this.artLate !== null) {
      this.artIn(now);
    }
    if (this.varAt >= 0 && this.variantFade(now) === null) {
      this.varAt = -1;
      this.bump();
    }
  }

  touching(): boolean {
    return this.touchDown;
  }

  private fadeIdle(now: number, to: number): void {
    this.idleFrom = this.idleAlpha(now);
    this.idleTo = f(to);
    this.idleAt = now;
    this.bump();
  }

  idleAlpha(now: number): number {
    if (this.idleAt < 0) {
      return this.idleTo;
    }
    return lerp(this.idleFrom, this.idleTo,
      Curves.decel.at(progress(now - this.idleAt, NowPlayingModel.IDLE_FADE)));
  }

  idleDone(now: number): boolean {
    return this.idleAt < 0 || now - this.idleAt >= NowPlayingModel.IDLE_FADE;
  }

  idleWake(): number {
    return this.inputAt + NowPlayingModel.IDLE;
  }

  resetFocus(now: number): void {
    this.ring = 0;
    this.titleFocus = false;
    this.idle = false;
    this.idleAt = -1;
    this.idleFrom = 1.0;
    this.idleTo = 1.0;
    this.inputAt = now;
    this.bump();
  }

  touched(now: number): void {
    this.inputAt = now;
    if (this.idle) {
      this.idle = false;
      this.fadeIdle(now, 1.0);
    }
  }

  unidle(now: number): void {
    this.inputAt = now;
    this.idle = false;
    this.idleAt = -1;
    this.idleTo = 1.0;
    this.bump();
  }

  wake(now: number): void {
    this.touched(now);
    this.bump();
  }

  clearTitleFocus(): void {
    if (!this.titleFocus) {
      return;
    }
    this.titleFocus = false;
    this.bump();
  }

  cancelTouch(): void {
    for (let i = 0; i < this.press.length; i++) {
      this.press[i].drop();
    }
    this.titleGlow.off();
    this.touchDown = false;
    this.seeking = false;
    if (this.slide.target !== null) {
      this.slide.touch = false;
      this.slide.armed = false;
      this.slide.live = false;
      this.slide.locked = false;
    } else {
      this.slide = new NpSlide();
    }
    this.bump();
  }

  keyed(now: number): void {
    this.touched(now);
    this.cancelTouch();
    this.clearTitleFocus();
  }

  clear(): void {
    this.phoneIs(null);
    this.state = PlayerState.NONE;
    this.shown = NpShown.NONE;
    this.slide = new NpSlide();
    this.favorite = false;
    this.mark = false;
    this.bump();
  }

  ticking(): boolean {
    const p = this.phone;
    if (p !== null) {
      return p.playing && p.durationMs > 0;
    }
    return this.state.playing;
  }

  wakeAt(now: number): number | null {
    let best: number | null = null;
    const add = (v: number): void => {
      if (v > now && (best === null || v < best)) {
        best = v;
      }
    };
    if (this.ticking()) {
      // Kotlin's `Math.floorMod(now, TICK)`: floor modulus, so it stays in
      // 0..TICK-1 for negative `now` too.
      const m = ((now % NowPlayingModel.TICK) + NowPlayingModel.TICK) % NowPlayingModel.TICK;
      add(now - m + NowPlayingModel.TICK);
    }
    if (!this.idle) {
      add(this.idleWake());
    }
    for (let i = 0; i < this.press.length; i++) {
      const d = this.press[i].due(now);
      if (d !== null) {
        add(Math.ceil(d));
      }
    }
    return best;
  }

  gestureUp(): void {
    if (!this.cancelled) {
      return;
    }
    this.cancelled = false;
    this.clearTitleFocus();
  }

  ringAt(g: NpLayout, x: number, y: number): number {
    const i = g.ringHit(x, y, this.rings(), this.bottomBand);
    if (this.variant && ((i === 1 && !this.phoneShuffle) || (i > 1 && !this.phoneRepeat))) {
      return -1;
    }
    return i;
  }

  heartShown(): boolean {
    return this.variant || (this.shown.track !== null && this.state.service === null);
  }

  rings(): number {
    return this.heartShown() ? NP_RINGS : NP_RINGS - 1;
  }

  ringFocus(): number {
    return this.titleFocus ? -1 : this.ring;
  }

  on(i: number): boolean {
    const p = this.phone;
    if (p !== null) {
      if (i === 0) {
        return false;
      }
      return i === 1 ? p.shuffle : p.repeat !== PhoneRepeat.Off;
    }
    if (i === 0) {
      return this.state.shuffle;
    }
    return i === 1 ? this.state.repeat !== Repeat.Off : this.favorite;
  }

  glyph(i: number): string {
    const p = this.phone;
    if (p !== null) {
      if (i === 0) {
        return p.playing ? NowPlayingModel.PAUSE : NowPlayingModel.PLAY;
      }
      return i === 1 ? NowPlayingModel.SHUFFLE
        : (p.repeat === PhoneRepeat.One ? NowPlayingModel.REPEAT_ONE : NowPlayingModel.REPEAT);
    }
    if (i === 0) {
      return NowPlayingModel.SHUFFLE;
    }
    return i === 1
      ? (this.state.repeat === Repeat.One ? NowPlayingModel.REPEAT_ONE : NowPlayingModel.REPEAT)
      : NowPlayingModel.HEART;
  }

  position(now: number, elapsedNanos: number): number {
    const p = this.phone;
    if (p !== null) {
      return p.position(Math.trunc(elapsedNanos / NowPlayingModel.NANOS_MS));
    }
    if (this.seeking) {
      return this.geoSeek;
    }
    if (this.keySeeking) {
      return this.keySeekPos;
    }
    return this.state.anchor.ms(elapsedNanos);
  }

  keySeek(dir: number, pos: number, dur: number): void {
    this.keySeekPos = dir === 0 ? -1 : pos;
    this.keySeekDur = dir === 0 ? 0 : dur;
  }

  down(g: NpLayout, x: number, y: number, now: number): void {
    this.touched(now);
    this.seeking = false;
    const holding = this.slide.target !== null;
    if (holding) {
      if (this.slide.landedAt < 0) {
        this.slide.landedAt = now;
      }
      this.slide.touch = false;
      this.slide.armed = false;
      this.slide.live = false;
    } else {
      this.slide = new NpSlide();
    }
    const lyr = this.lyricsShown();
    if (!lyr && this.seekable(g, x, y)) {
      this.seeking = true;
      this.seekX = f(x);
      this.seekTrack = this.shown.track;
      this.geoSeek = g.seekAt(x, this.shown.durationMs);
      this.bump();
      return;
    }
    this.touchDown = true;
    this.downX = f(x);
    this.downY = f(y);
    this.slide.armed = !lyr && !holding && !this.variant && this.shown.track !== null
      && (!this.bottomBand || f(y) < sub(g.s.stdH, Tok.gesture_bottom));
    this.slide.touch = this.slide.armed;
    if (!holding) {
      this.slide.start = this.slide.armed ? this.shown.track : null;
    }
    this.markDown = this.markLive(now) && g.markHit(x, y);
    // The presses' clock stays the port's own `Date.now()`: `Tw.run` keeps its
    // start as a double for exactly this reason (a float32 epoch ms steps in
    // 131 s, which froze every press tween at its `from`).
    const t = now;
    if (g.backHit(x, y)) {
      this.press[NP_BACK].down(t);
    } else if (this.markDown) {
      this.press[NP_MARK].down(t);
    } else {
      const i = this.ringAt(g, x, y);
      if (i >= 0) {
        this.press[i].down(t);
        this.ring = i;
        this.titleFocus = false;
      }
    }
    if (!lyr && g.titleHit(x, y) && !this.titleFocus) {
      this.titleFocus = true;
    }
    if (this.titleHeld(g)) {
      this.titleGlow.down(0, now);
    }
    this.bump();
  }

  private titleHeld(g: NpLayout): boolean {
    return this.touchDown && !this.seeking && !this.variant && !this.lyricsShown()
      && this.shown.track !== null && g.titleHit(this.downX, this.downY);
  }

  private markLive(now: number): boolean {
    return !this.lyricsShown() && !this.lyrics.fading(now) && !this.variantFading(now)
      && this.markAt(now) && (!this.variant || this.lyrics.phoneLyrics);
  }

  seekShown(): boolean {
    return !this.variant && this.shown.track !== null && this.shown.durationMs > 0;
  }

  private seekable(g: NpLayout, x: number, y: number): boolean {
    return this.seekShown() && g.seekHit(x, y);
  }

  band(owner: object, e: Edges | null): void {
    if (e !== null) {
      this.bandOwner = owner;
    } else if (owner !== this.bandOwner) {
      return;
    }
    this.seekBand = e;
  }

  seekMove(g: NpLayout, x: number): void {
    if (!this.seeking) {
      return;
    }
    this.seekX = f(x);
    this.geoSeek = g.seekAt(x, this.shown.durationMs);
    this.bump();
  }

  seekUp(g: NpLayout, x: number): number | null {
    if (!this.seeking) {
      return null;
    }
    this.seekMove(g, x);
    this.seeking = false;
    this.bump();
    return this.state.track === this.seekTrack ? this.geoSeek : null;
  }

  seekCancel(): void {
    if (!this.seeking) {
      return;
    }
    this.seeking = false;
    this.bump();
  }

  cancel(now: number): void {
    if (this.seeking) {
      return;
    }
    if (!this.touchDown) {
      return;
    }
    this.touchDown = false;
    this.titleGlow.off();
    const t = now;
    for (let i = 0; i < this.press.length; i++) {
      this.press[i].cancel(t);
    }
    this.cancelled = true;
    this.bump();
  }

  tap(g: NpLayout, now: number): number {
    if (this.seeking) {
      return NpAct.None;
    }
    if (!this.touchDown) {
      return NpAct.None;
    }
    this.touchDown = false;
    this.titleGlow.off();
    const t = now;
    for (let i = 0; i < this.press.length; i++) {
      this.press[i].tap(t);
    }
    this.bump();
    const x = this.downX;
    const y = this.downY;
    if (g.backHit(x, y)) {
      return NpAct.Back;
    }
    if (this.markDown && this.markLive(now) && g.markHit(x, y)) {
      return NpAct.Lyrics;
    }
    const i = this.ringAt(g, x, y);
    if (i >= 0) {
      this.ring = i;
      this.titleFocus = false;
      this.bump();
      if (this.variant) {
        return i === 0 ? NpAct.Toggle : (i === 1 ? NpAct.Shuffle : NpAct.Repeat);
      }
      if (i === NP_HEART) {
        return NpAct.Favorite;
      }
      return i === 0 ? NpAct.Shuffle : NpAct.Repeat;
    }
    if (this.lyricsShown()) {
      return NpAct.LyricsSheet;
    }
    if (g.titleHit(x, y)) {
      return NpAct.Queue;
    }
    if (g.artHit(x, y)) {
      return NpAct.Controls;
    }
    return NpAct.None;
  }

  markHold(): boolean {
    if (!this.touchDown || this.seeking || !this.markDown) {
      return false;
    }
    this.markDown = false;
    return true;
  }

  hold(g: NpLayout): boolean {
    if (!this.titleHeld(g)) {
      return false;
    }
    this.touchDown = false;
    this.titleFocus = false;
    this.titleGlow.off();
    this.slide.armed = false;
    this.slide.touch = false;
    this.bump();
    return true;
  }

  artHit(g: NpLayout, column: boolean): boolean {
    if (!this.touchDown || this.seeking) {
      return false;
    }
    const x = this.downX;
    const y = this.downY;
    if (g.backHit(x, y) || g.seekHit(x, y) || this.ringAt(g, x, y) >= 0) {
      return false;
    }
    if (!this.lyricsShown()) {
      return !g.titleHit(x, y);
    }
    if (!column) {
      return true;
    }
    const t = LyricTable.of(g.s);
    const u = fx(f(y));
    return u < t.top || u >= t.end(t.ap);
  }

  pressing(now: number): boolean {
    for (let i = 0; i < this.press.length; i++) {
      if (this.press[i].stale(now)) {
        return true;
      }
    }
    return false;
  }

  animating(now: number): boolean {
    return !this.idleDone(now) || this.pressing(now) || this.slideBusy()
      || this.lyrics.fading(now) || this.titleGlow.moving(now) || this.artFading(now)
      || this.variantFading(now);
  }

  lateArt(track: number | null): void {
    this.artLate = track;
    this.artFrom = -1;
    this.bump();
  }

  artIn(now: number): number {
    const t = this.artLate;
    if (t === null) {
      return 1.0;
    }
    if (t !== this.shown.track || this.variant) {
      this.artLate = null;
      return 1.0;
    }
    if (this.artFrom < 0) {
      this.artFrom = now;
    }
    const d = toLong(Tok.motion_t7Fade);
    if (now - this.artFrom >= d) {
      this.artLate = null;
      return 1.0;
    }
    return Curves.easeOut.at(progress(now - this.artFrom, d));
  }

  artFading(now: number): boolean {
    return this.artLate !== null && this.artLate === this.shown.track && !this.variant
      && this.artFrom >= 0 && now - this.artFrom < toLong(Tok.motion_t7Fade);
  }

  slideBusy(): boolean {
    return this.slide.live || this.slide.up || this.slide.landAt >= 0 || this.slide.target !== null;
  }

  slideLock(x: number): boolean {
    if (!this.slide.armed) {
      return false;
    }
    this.slide.live = true;
    this.slide.locked = true;
    this.slide.lock = f(x);
    this.slide.d = 0.0;
    this.slide.next = this.nextId !== null ? this.nextId : this.shown.nextId;
    this.slide.prev = this.prevId;
    this.titleFocus = false;
    this.bump();
    return true;
  }

  slideDrag(x: number, w: number): void {
    if (!this.slide.live) {
      return;
    }
    // Kotlin evaluates `x - slide.lock` in Float (so the difference is rounded
    // to 32-bit) and only then coerces it into -w..w.
    const raw = f(f(x) - this.slide.lock);
    let d = Math.min(Math.max(raw, f(-w)), f(w));
    // 首曲右滑 / 末曲左滑没有相邻卡片：渐进橡皮筋阻尼，只给少量行程，
    // 松手回弹更自然，不会整张滑出屏幕露出黑块。
    if (raw < 0 && this.slide.next === null) {
      const lim = Math.max(1, f(w) * SLIDE_EDGE_MAX);
      d = f(-lim * Math.tanh(f(-raw) / lim));
    } else if (raw > 0 && this.slide.prev === null) {
      const lim = Math.max(1, f(w) * SLIDE_EDGE_MAX);
      d = f(lim * Math.tanh(f(raw) / lim));
    }
    this.slide.d = d;
    this.bump();
  }

  slideUp(now: number, dir: number, w: number, nanos: number): boolean {
    this.touchDown = false;
    if (this.slide.armed && this.slide.live) {
      this.slide.up = true;
      this.slide.upAt = now;
    }
    this.slide.armed = false;
    this.slide.live = false;
    this.slide.w = f(w);
    this.bump();
    if (dir === 0 || !this.slide.touch || this.state.track !== this.slide.start) {
      return false;
    }
    return this.slideCommit(dir, w, NowPlayingModel.HOLD_CAP, this.position(now, nanos));
  }

  /**
   * 真机跟手切歌的松手入口：带上手指离开时的速度，用临界阻尼弹簧落位，
   * 位置和速度都连续，不再在松手瞬间跳到 cubicOut 的最大初速。
   */
  slideUpSmooth(now: number, dir: number, w: number, nanos: number, vel: number): boolean {
    let v = Math.max(-1.8, Math.min(1.8, vel));
    const ok = this.slideUp(now, dir, w, nanos);
    const sl = this.slide;
    if (sl !== null) {
      // 成功切歌给一个温和的内向初速度兜底：哪怕手指慢慢松开，落位也会
      // 先顺畅滑过中心再回弹一次，每一张都有 Q 弹感，而不是停在中途。
      if (ok) {
        if (dir > 0 && v > -0.28) {
          v = -0.28;
        } else if (dir < 0 && v < 0.28) {
          v = 0.28;
        }
      }
      sl.vel = f(v);
      sl.spring = true;
    }
    return ok;
  }

  slideLand(now: number, w: number): void {
    if (this.slide.live) {
      this.slide.touch = false;
    }
    if (this.slide.armed || this.slide.live) {
      this.slideUp(now, 0, w, 0);
    }
  }

  private slideCommit(dir: number, w: number, cap: number, pos: number): boolean {
    if (!this.slide.up || this.slide.target !== null || this.slide.landAt >= 0) {
      return false;
    }
    const to = dir > 0 ? this.slide.next : this.slide.prev;
    if (to === null) {
      return false;
    }
    this.slide.target = to;
    this.slide.dir = dir > 0 ? 1 : -1;
    this.slide.from = f(f(this.slide.d) + (dir > 0 ? f(w) : f(-w)));
    this.slide.landAt = this.slide.upAt;
    this.slide.landedAt = -1;
    this.slide.cap = cap;
    this.slide.shownAt = this.shown.track === to ? this.slide.upAt : -1;
    this.held = this.shown;
    this.heldMark = this.mark;
    this.heldPos = pos;
    this.heldNout = this.noOutputShown();
    this.bump();
    return true;
  }

  slideOffset(now: number): number {
    if (this.slide.landAt >= 0) {
      if (this.slide.landedAt >= 0) {
        return 0.0;
      }
      if (this.slide.spring) {
        // 欠阻尼弹簧：x(t)=e^(-ζωt)[x0 cos(ωd t)+((v0+ζωx0)/ωd)sin(ωd t)]。
        // x(0)=x0、x'(0)=v0，松手速度连续，越过后回弹一次再收住。
        const t = Math.max(0, now - this.slide.landAt);
        const x0 = this.slide.from;
        const v0 = this.slide.vel;
        const decay = Math.exp(-SLIDE_SPRING_DECAY * t);
        const c = Math.cos(SLIDE_SPRING_WD * t);
        const sn = Math.sin(SLIDE_SPRING_WD * t);
        const x = decay * (x0 * c + ((v0 + SLIDE_SPRING_DECAY * x0) / SLIDE_SPRING_WD) * sn);
        return f(x);
      }
      // 跟手松手的落位曲线：cubicOut 前中段线性感更强、末段柔和收住，
      // 不会像 expOut6 那样前 100ms 冲完 70% 再长时间爬尾。
      const t = progress(now - this.slide.landAt, NowPlayingModel.SLIDE_LAND);
      return f(this.slide.from * f(1.0 - Curves.cubicOut.at(t)));
    }
    return this.slide.live || this.slide.up ? this.slide.d : 0.0;
  }

  noOutputShown(): boolean {
    return !this.seeking && !this.keySeeking && this.state.noOutput;
  }

  noOutAt(now: number): boolean {
    return this.slideHeld(now) ? this.heldNout : this.noOutputShown();
  }

  slideHeld(now: number): boolean {
    const tg = this.slide.target;
    if (tg === null) {
      return false;
    }
    return this.slide.shownAt < 0 || this.shown.track !== tg
      || now < Math.max(this.slide.upAt + NowPlayingModel.SLIDE_TEXT_DELAY, this.slide.shownAt);
  }

  private slideStep(now: number): void {
    const sl = this.slide;
    if (sl.up && sl.target === null && sl.landAt < 0) {
      sl.landAt = sl.upAt;
      sl.from = sl.d;
    }
    if (sl.landAt >= 0 && sl.landedAt < 0) {
      if (sl.spring) {
        // 弹簧在第一次过零时也会短暂小于 1，不能在那里就截断，否则回弹被吃掉。
        // 过了回弹峰值后再按阈值/最长时间收住。
        const age = now - sl.landAt;
        if (age >= SLIDE_SPRING_SETTLE_MS
          || (age >= SLIDE_SPRING_MIN_MS && Math.abs(this.slideOffset(now)) < NowPlayingModel.SLIDE_REST)) {
          sl.landedAt = now;
        }
      } else if (Math.abs(this.slideOffset(now)) < NowPlayingModel.SLIDE_REST) {
        sl.landedAt = now;
      }
    }
    if (sl.landedAt < 0) {
      return;
    }
    const tg = sl.target;
    if (tg !== null) {
      if (this.shown.track === tg && sl.shownAt >= 0) {
        if (!this.slideHeld(now)) {
          this.slide = new NpSlide();
        }
        this.bump();
        return;
      }
      if (now >= sl.landedAt + sl.cap) {
        const back = new NpSlide();
        back.up = true;
        back.upAt = now;
        back.landAt = now;
        back.from = sl.dir > 0 ? f(-sl.w) : f(sl.w);
        if (sl.dir > 0) {
          back.next = tg;
        } else {
          back.prev = tg;
        }
        this.slide = back;
        this.bump();
      }
      return;
    }
    const keep = this.touchDown && sl.touch;
    const start = sl.start;
    this.slide = new NpSlide();
    if (keep) {
      this.slide.touch = true;
      this.slide.start = start;
    }
    this.bump();
  }
}

/** Float subtraction, matching Kotlin's 32-bit rounding. */
function sub(a: number, b: number): number {
  return f(f(a) - f(b));
}
