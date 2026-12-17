// Ported from kit/screens/.../host/MusicHost.kt: the Now Playing half of the
// input path (GPL-3.0-or-later).
//
// On Android a finger reaches the model through three layers:
//
//   Arbiter (one finger, slop/swipe/turn)   -> kit/touch/Arbiter.ets
//   NpTouch (which half, press/tap/hold)    -> kit/np/NpLayer.ets
//   MusicHost.npTap / npPan / up / skip     -> this file
//
// The first two are already ported and differentially verified. This file is
// the third: what a resolved `NpAct` means, what a drag on the artwork does,
// and what a release does to the model. Upstream those are methods on
// `MusicHost`, tangled with the page stack, the overlays and the saver; here
// the parts that are decisions are ported 1:1 and the parts that are other
// pages are declared as seams on `NpHost`, so nothing is quietly invented.
//
// Upstream text each method is ported from is named at the method.

import { Tok } from '../../gen/Tok';
import { PlayerState } from './Track';
import { NP_ACT_NAMES, NpAct, NowPlayingModel } from './NowPlayingModel';
import { NpHalf, NpPart } from './NpSplit';
import { NpLayout } from './NpLayout';
import { npAct, npSkip } from './NpFeed';
import type { FeedToast } from './NpFeed';
import type { FeedSource, PhoneSession } from './NpFeed';
import { Swipe } from '../touch/Gesture';
import { LyricsForm, LyricsStyle } from './LyricsModel';

const MODE_ON: string = 'lyrics mode on';
const MODE_OFF: string = 'lyrics mode off';

/**
 * The parts of `MusicHost` this file calls into but does not own.
 *
 * Every one of these is a different page or overlay upstream — the page stack,
 * the queue sheet, the info sheet, the volume overlay, the lyrics offset sheet.
 * They are not ported yet, so they are named here and answered by the host.
 */
export interface NpHost {
  /** `stack.phase == Phase.Rest && stack.top` is now playing. */
  npLive(): boolean;
  /** `stack.back(popKind)`. */
  back(): void;
  /** `openQueue()`. */
  queue(): void;
  /** `npInfo()`. */
  info(): void;
  /** `openVolume(now)`. */
  controls(): void;
  /** `openOffset()`: the lyrics offset sheet. */
  lyricsSheet(): void;
  /** `app.mvOffered`: whether the MV lyric style is offered on this build. */
  mvOffered(): boolean;
  /** `app.lyricsModeChanged(on)`. */
  lyricsModeChanged(on: boolean): void;
  /** `app.phoneLyrics.setMode(phoneMode)` — the variant path's echo back. */
  phoneLyricsSetMode(on: boolean): void;
  /** `app.phoneLyrics.mode` — the value the echo is fed from. */
  phoneLyricsMode(): boolean;
  /** `app.lyricsView`: whether this build shows lyrics at all. */
  lyricsView(): boolean;
  /** `app.npArtHold()`: whether the artwork long-press is claimed by the app. */
  artHold(): boolean;
  /** `src.library.state.value.card == Card.Present`. */
  queued(): boolean;
  /** `seekTo(ms, src)`: only when `npSeekLive()`. */
  seekTo(ms: number): void;
  /** `env.poke()`: restart the idle timer. */
  poke(): void;
  /** `toast.show(now, line1, line2)`. */
  toast(now: number, line1: string, line2: string): void;
}

/** `pivotBy`: which way a horizontal swipe would turn a pivot page. */
export function pivotBy(s: number): number {
  if (s === Swipe.Left) {
    return 1;
  }
  return s === Swipe.Right ? -1 : 0;
}

/**
 * The Now Playing input semantics: everything `MusicHost` does for the page.
 *
 * `halves` is the split (one flat half on an unfolded device, two on a fold),
 * and `artHalf` / `seekHalf` are the halves that own the artwork and the
 * progress band — the same lookups the host does with `NpPart.Art` /
 * `NpPart.Times`.
 */
export class NpInput {
  private readonly m: NowPlayingModel;
  private readonly halves: NpHalf[];
  private readonly host: NpHost;
  private readonly src: FeedSource | null;
  private readonly phone: PhoneSession | null;
  private readonly now: () => number;

  readonly artHalf: NpHalf;
  readonly seekHalf: NpHalf;

  /**
   * A pure observer for the two places this file delegates to something that is
   * not ported yet — `npAct` (whose player side is the live player, not a fake)
   * and `npSkip`. It is called *after* the delegate, never instead of it, so
   * the only thing it can do is record. The differential driver uses it to see
   * which delegate ran with which argument.
   */
  note: ((line: string) => void) | null = null;

  constructor(m: NowPlayingModel, halves: NpHalf[], host: NpHost, src: FeedSource | null,
    phone: PhoneSession | null, now: () => number) {
    this.m = m;
    this.halves = halves;
    this.host = host;
    this.src = src;
    this.phone = phone;
    this.now = now;
    this.artHalf = holding(halves, NpPart.Art);
    this.seekHalf = holding(halves, NpPart.Times);
  }

  /** `npSeekLive`: the stack is at rest and the top page is now playing. */
  npSeekLive(): boolean {
    return this.host.npLive();
  }

  /** `npLyricsShown`. */
  get npLyricsShown(): boolean {
    return this.m.lyricsShown();
  }

  /**
   * `MusicHost.npTap`: what each resolved action does.
   *
   * The transport / mark actions go straight to `npAct`; the rest open another
   * page or overlay, which the host owns.
   */
  tap(a: number): void {
    if (!this.host.npLive()) {
      return;
    }
    if (a === NpAct.Back) {
      this.host.back();
    } else if (a === NpAct.Lyrics) {
      if (this.host.lyricsView()) {
        this.lyricsOpen(false);
      }
    } else if (a === NpAct.LyricsOther) {
      if (this.host.lyricsView()) {
        this.m.cancelTouch();
        this.lyricsOpen(true);
      }
    } else if (a === NpAct.LyricsSheet) {
      this.host.lyricsSheet();
    } else if (a === NpAct.Queue) {
      this.host.queue();
    } else if (a === NpAct.Info) {
      this.host.info();
    } else if (a === NpAct.Controls) {
      this.host.controls();
    } else {
      npAct(a, this.m, this.src, this.phone, toastOf(this.host), this.now);
      if (this.note !== null) {
        this.note(`act=${NP_ACT_NAMES[a]}`);
      }
    }
  }

  /**
   * `lyricsOpen(other)`.
   *
   * `other` asks for the MV style. It is only granted when the app offers MV and
   * the page is not already showing lyrics; otherwise the style is put back and
   * the plain toggle runs, which is what upstream does.
   */
  private lyricsOpen(other: boolean): void {
    const l = this.m.lyrics;
    if (this.m.variant || l.mode) {
      this.lyricsToggle(-1);
      return;
    }
    if (!l.any(this.m.shown.track, false)) {
      return;
    }
    const was = l.other;
    l.other = other && this.host.mvOffered();
    if (l.styleNow() === LyricsStyle.Mv && l.lyricsOn()) {
      l.other = was;
      return;
    }
    this.lyricsToggle(-1);
    if (!l.lyricsOn()) {
      l.other = false;
    }
  }

  /**
   * `lyricsToggle(to)`.
   *
   * `to` is `boolean | null` upstream; `-1` is the null here. The MV branch is
   * live on this build (`mvOffered` is true in the app), so it is ported in
   * full rather than short-circuited.
   */
  private lyricsToggle(to: number): void {
    const l = this.m.lyrics;
    const t = this.now();
    this.m.keyed(t);
    if (this.m.variant && l.phoneLyrics) {
      if (l.fading(t)) {
        l.reverse(t, true);
      } else {
        l.toggle(t, true);
      }
      this.syncMode(l.want);
      return;
    }
    const shown = this.m.shown.track;
    if (l.fading(t) && !l.mode && !l.has(shown)) {
      l.land();
    }
    if (l.styleNow() === LyricsStyle.Mv && !l.mode && !l.fading(t)
      && !this.m.variantFading(t)) {
      const was = l.form(shown, false);
      const on = to === -1 ? !l.lyricsOn() : to === 1;
      this.syncMode(on);
      if (was === LyricsForm.Normal && l.form(shown, false) === LyricsForm.Normal) {
        this.host.toast(t, on ? MODE_ON : MODE_OFF, '');
      }
      return;
    }
    let want = to === -1 ? !l.want : to === 1;
    if (l.fading(t)) {
      l.reverse(t, false);
      want = l.mode;
      if (want) {
        l.hand = l.timed(shown, false) ? null : l.track;
      }
    } else if (l.mode) {
      l.toggle(t, false);
      l.hand = null;
      want = false;
    } else if (l.has(shown)) {
      l.toggle(t, false);
      l.hand = l.timed(shown, false) ? null : l.track;
      want = true;
    } else {
      this.host.toast(t, want ? MODE_ON : MODE_OFF, '');
    }
    this.syncMode(want);
  }

  /** `syncMode(want)`. */
  private syncMode(want: boolean): void {
    if (this.m.variant && this.phone !== null) {
      this.host.phoneLyricsSetMode(this.m.lyrics.phoneMode);
      this.m.lyrics.echo(this.host.phoneLyricsMode(), true);
      return;
    }
    if (this.m.lyrics.wanted(want)) {
      this.host.lyricsModeChanged(want);
    }
  }

  /** `npArtHold`: the artwork long-press only counts on a live seek page. */
  artHold(): boolean {
    return this.npSeekLive() && this.host.artHold();
  }

  /**
   * `MusicHost.up`: the release.
   *
   * A seek that is still open commits the position, then `gestureUp` clears the
   * cancelled flag; the rest is the press-state release.
   */
  up(upX: number | null): void {
    const m = this.m;
    if (m.seeking) {
      const ms = m.seekUp(this.seekHalf.g, upX === null ? m.seekX : this.seekHalf.ux(upX));
      if (ms !== null && this.npSeekLive()) {
        this.host.seekTo(ms);
      }
    }
    m.gestureUp();
  }

  /**
   * `MusicHost.skip`: an up-swipe opens the queue, a horizontal swipe skips.
   *
   * A horizontal swipe is refused while the artwork slide owns the touch —
   * `!np.slide.touch` — which is what stops a skip and a slide from firing for
   * the same finger.
   */
  skip(s: number): void {
    if (s === Swipe.Up) {
      if (!this.npLyricsShown) {
        this.host.queue();
      }
      return;
    }
    if (!this.m.slide.touch && (s === Swipe.Left || s === Swipe.Right)) {
      this.skipBy(pivotBy(s));
    }
  }

  private skipBy(d: number): void {
    npSkip(d, this.m, this.src, this.phone);
    if (this.note !== null) {
      this.note(`skip=${d}`);
    }
  }

  // --------------------------------------------------------------- the pan

  /**
   * `npPan.begin`: the artwork drag.
   *
   * Refused when the page is not at rest or the press came from a screen edge.
   * A live seek is accepted as-is (the drag continues the seek). Otherwise the
   * slide has to lock, and `poke` restarts the idle timer when it does.
   */
  panBegin(x: number, edge: number): boolean {
    if (!this.npSeekLive() || edge !== 0) {
      return false;
    }
    if (this.m.seeking) {
      return true;
    }
    const ok = this.m.slideLock(this.artHalf.ux(x));
    if (ok) {
      this.host.poke();
    }
    return ok;
  }

  /** `npPan.drag`. */
  panDrag(x: number): void {
    if (this.m.seeking) {
      this.m.seekMove(this.seekHalf.g, this.seekHalf.ux(x));
    } else {
      this.m.slideDrag(this.artHalf.ux(x), this.artHalf.g.s.w);
    }
  }

  /**
   * `npPan.end`.
   *
   * A live seek commits and returns. Otherwise the swipe direction becomes the
   * skip direction, and the slide only fires the skip when the library is
   * present — `slideUp` is still called either way, so the page settles.
   */
  panEnd(s: number): void {
    const m = this.m;
    if (m.seeking) {
      const ms = m.seekUp(this.seekHalf.g, m.seekX);
      if (ms !== null && this.npSeekLive()) {
        this.host.seekTo(ms);
      }
      return;
    }
    const d = s === Swipe.Left ? 1 : (s === Swipe.Right ? -1 : 0);
    const t = this.now();
    const queued = this.host.queued();
    if (m.slideUp(t, queued ? d : 0, this.artHalf.g.s.w, t * NANOS_MS)) {
      if (d > 0) {
        this.skipBy(1);
      } else {
        this.skipBy(-1);
      }
    }
  }

  /** `npPan.cancel`. */
  panCancel(): void {
    this.m.cancelTouch();
  }
}

const NANOS_MS = 1000000;

/** `List<NpHalf>.holding(part)`: the first half that owns `part`. */
export function holding(halves: NpHalf[], part: number): NpHalf {
  for (let i = 0; i < halves.length; i++) {
    if ((halves[i].parts & (1 << part)) !== 0) {
      return halves[i];
    }
  }
  throw new Error(`no half holds part ${part}`);
}

/** `FeedToast` over `NpHost.toast`. */
function toastOf(host: NpHost): FeedToast {
  return new FeedToastLike(host);
}

/** `FeedToast` backed by the host. */
export class FeedToastLike implements FeedToast {
  private readonly host: NpHost;

  constructor(host: NpHost) {
    this.host = host;
  }

  show(now: number, line: string, title: string): void {
    this.host.toast(now, line, title);
  }
}

/** `nowPlayingModel().bottomBand = app.bottomBand` — the band the rings test. */
export function bottomBandFor(nav: number, lookGestures: boolean): boolean {
  // `(armBand && bottomBar) || look.gestures`; `armBand` is true on a device
  // whose raw nav is Buttons while the page scaled to Nav.None, which a phone
  // never is, so only the gesture part can be true here.
  return lookGestures;
}

/** `Tok` re-export so a host can size the slop without importing it twice. */
export function slopTokens(): number[] {
  return [Tok.touchSlop, Tok.gesture_swipe, Tok.gesture_edge, Tok.gesture_edgeRight,
    Tok.gesture_bottom];
}

/** `PlayerState` re-export, so a driver can build one from this module. */
export type NpState = PlayerState;

/**
 * `Card.Present`, as the queued test reads it.
 *
 * `LibraryState.card` is carried as the enum's ordinal in this port (the port
 * only ever compares it), so `Present` — declared first upstream — is 0.
 */
export const CARD_PRESENT: number = 0;

export function isQueued(card: number): boolean {
  return card === CARD_PRESENT;
}
