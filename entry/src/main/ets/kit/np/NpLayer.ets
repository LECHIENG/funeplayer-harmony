// Ported 1:1 from kit/screens/.../nowplaying/NowPlayingLayer.kt (GPL-3.0-or-later).
//
// The platform-independent core of the Now Playing layer: `seekEdges` (the
// screen rectangle a seek drag claims) and `NpTouch` (the gesture state machine
// that turns press / move / tap / long-press into model calls and NpAct results).
//
// `NpTouch` is what decides what a finger does, so it is what has to match the
// original exactly — the differential test drives every branch (tap on each hit
// region, seek drag, cancel, long-press, the MV mark hold, a press outside every
// half, and two halves competing for one press).
//
// The @Composable around it is ArkUI rather than Compose; it lives in
// `pages/Index.ets` and calls into this file unchanged.

import { Edges } from '../Edges';
import { NpAct, NowPlayingModel } from './NowPlayingModel';
import { NpHalf, NpPart, halvesAt } from './NpSplit';

/**
 * The screen rectangle a seek drag claims on `h`.
 *
 * `top` is the half's content origin (its `y` minus the scroll offset `dy`), so
 * the band is positioned in content space and then clamped to the part of the
 * half that is actually on screen.
 */
export function seekEdges(h: NpHalf): Edges {
  const r = h.g.seekBand;
  const top = h.y - h.dy;
  return new Edges(h.x + r.x0, Math.max(h.y, top + r.y0), h.x + r.x1, Math.min(h.y + h.clip, top + r.y1));
}

/** Receives the action a gesture resolved to. */
export interface NpOnAct {
  act(a: number): void;
}

/** Receives the position a seek drag ended at. */
export interface NpOnSeek {
  seek(ms: number): void;
}

/** Answers whether the host treats a long press on the artwork as its own. */
export interface NpArtHold {
  artHold(): boolean;
}

/** The default: the host does not claim the artwork long-press. */
export class NoArtHold implements NpArtHold {
  artHold(): boolean {
    return false;
  }
}

/**
 * Turns raw touch events into NowPlayingModel calls and actions.
 *
 * `press` arms the next `at` as the gesture's start; `at` then feeds the model
 * for the half under the finger and, while seeking, moves the seek position.
 * `tap` resolves a press-and-release, `hold` a long press, `cancel` abandons
 * both. A completed gesture clears `cur`, so a stray move afterwards is ignored.
 */
export class NpTouch {
  private readonly m: NowPlayingModel;
  private readonly halves: NpHalf[];
  private readonly act: NpOnAct;
  private readonly seek: NpOnSeek;
  private readonly artHold: NpArtHold;

  private fresh: boolean = false;
  private cur: NpHalf | null = null;

  constructor(m: NowPlayingModel, halves: NpHalf[], act: NpOnAct, seek: NpOnSeek,
    artHold: NpArtHold = new NoArtHold()) {
    this.m = m;
    this.halves = halves;
    this.act = act;
    this.seek = seek;
    this.artHold = artHold;
  }

  press(): void {
    this.fresh = true;
  }

  at(x: number, y: number, now: number): void {
    if (this.fresh) {
      this.fresh = false;
      const h = halvesAt(this.halves, x, y);
      this.cur = h;
      if (h !== null) {
        this.m.down(h.g, h.ux(x), h.uy(y), now);
      } else {
        this.m.wake(now);
      }
      return;
    }
    const h = this.cur;
    if (h === null) {
      return;
    }
    if (this.m.seeking) {
      this.m.seekMove(h.g, h.ux(x));
    }
  }

  cancel(now: number): void {
    this.fresh = false;
    this.cur = null;
    this.m.cancel(now);
  }

  /** A long press. Returns whether the gesture was consumed. */
  hold(): boolean {
    const h = this.cur;
    if (h === null) {
      return false;
    }
    if (this.m.mvHost && this.m.markHold()) {
      this.cur = null;
      this.fresh = false;
      this.act.act(NpAct.LyricsOther);
      return true;
    }
    if (!this.m.hold(h.g)) {
      return this.m.artHit(h.g, (h.parts & (1 << NpPart.Art)) !== 0) && this.artHold.artHold();
    }
    this.cur = null;
    this.fresh = false;
    this.act.act(NpAct.Info);
    return true;
  }

  tap(now: number): void {
    this.fresh = false;
    const h = this.cur;
    if (h === null) {
      return;
    }
    this.cur = null;
    if (this.m.seeking) {
      const ms = this.m.seekUp(h.g, this.m.seekX);
      if (ms !== null) {
        this.seek.seek(ms);
      }
      return;
    }
    const a = this.m.tap(h.g, now);
    if (a !== NpAct.None) {
      this.act.act(a);
    }
  }
}
