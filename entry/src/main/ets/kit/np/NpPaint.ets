// Ported 1:1 from kit/screens/.../nowplaying/NpPaint.kt (GPL-3.0-or-later).
//
// This file carries the platform-independent half of NpPaint.kt: the role
// pickers, the "look" functions that turn the model into per-frame numbers,
// and the frame/ink types. The DrawScope half (npBackRing / npTop / npArt /
// npMark / npTimeBand / npTitle / npRings / npParts / NpPaint) lives in
// NpDraw.ets, because it draws and therefore needs a Painter.
//
// Fidelity notes. Kotlin's Float is 32-bit, so every Float boundary below is
// reproduced with Math.fround:
//   * `pen(w)` multiplies a Float by 64 and rounds, ties toward +Infinity
//   * `npCovers` rounds `slideOffset(now) * g.p`, a Float product
//   * `timeRight64` adds Int pen widths, so the whole sum stays exact
//   * `Press.at(now)` and `Glow.level(now)` already return Float from the
//     motion / glow ports
// `px(g.s.w, g.p)` rounds ties toward +Infinity, as Fonts.ets's roundToInt.

import { Tok } from '../../gen/Tok';
import { Role, Roles, px, roundToInt } from '../Fonts';
import { NP_BACK, NP_MARK, NpLayout } from './NpLayout';
import { NP_HOUR_MS, NpShown, npRemaining, npTime } from './Track';
import { NowPlayingModel } from './NowPlayingModel';

function f(v: number): number {
  return Math.fround(v);
}

const HALF = 2;
const HALF_TURN = 180.0;
const PEN = 64.0;
const NANOS_PER_MS = 1000000;

export const NO_AUDIO_OUTPUT = 'NO AUDIO OUTPUT';

/** `npFromRole`. */
export function npFromRole(s: NpLayout): Role {
  return Roles.sectionLabel;
}

/** `npNextRole`: the phone variant shows a track count instead of the next line. */
export function npNextRole(s: NpLayout, variant: boolean): Role {
  return variant ? Roles.npCount : Roles.npViewNext(s.s.board);
}

/** `npTimeRole`. */
export function npTimeRole(s: NpLayout): Role {
  return Roles.npViewTime;
}

/** `penPx(x64)`: the pixel position a 1/64 pen coordinate sits at. */
export function penPx(x64: number): number {
  return f(f(x64) / f(PEN));
}

/** `pen(w)`: a pixel width as a 1/64 pen coordinate. */
function pen(w: number): number {
  return roundToInt(f(f(w) * f(PEN)));
}

/** `NpTimes`. */
export class NpTimes {
  readonly left: string;
  readonly right: string | null;
  readonly fill: number;
  readonly shown: boolean;

  constructor(left: string, right: string | null, fill: number, shown: boolean) {
    this.left = left;
    this.right = right;
    this.fill = fill;
    this.shown = shown;
  }
}

/** `npTimes`: the two time labels and the progress-bar fill. */
export function npTimes(g: NpLayout, m: NowPlayingModel, now: number, nanos: number): NpTimes {
  const n = m.shownAt(now);
  const dur = (m.keySeeking && !m.seeking) ? m.keySeekDur : n.durationMs;
  const nout = m.noOutAt(now);
  if (m.variant && dur <= 0 && !nout) {
    return new NpTimes('', null, 0, false);
  }
  // Kotlin's `Math.floorMod(now, TICK)`: floor modulus, so it stays in
  // 0..TICK-1 for negative `now` too.
  const rem = ((now % NowPlayingModel.TICK) + NowPlayingModel.TICK) % NowPlayingModel.TICK;
  const tick = now - rem;
  const pos = m.slideHeld(now) ? m.heldPos : m.position(tick, nanos - (now - tick) * NANOS_PER_MS);
  const w = g.bar.w;
  const fill = dur > 0 ? Math.trunc(Math.min(Math.max(pos, 0), dur) * w / dur) : 0;
  if (nout) {
    return new NpTimes(NO_AUDIO_OUTPUT, null, fill, true);
  }
  return new NpTimes(npTime(pos), dur > 0 ? npRemaining(dur, pos) : null, fill, true);
}

/** `timeRight64`: the right-hand time label's pen x. */
export function timeRight64(g: NpLayout, left: number, right: number, durationMs: number): number {
  const pair = pen(left) + g.timePair64 + pen(right);
  const edge = (durationMs >= NP_HOUR_MS || pair > g.art64) ? g.timeWideRight64 : g.timeRight64;
  return edge - pen(right);
}

/** `NpRingLook`. */
export class NpRingLook {
  readonly glyph: string;
  readonly lit: boolean;
  readonly focused: boolean;
  readonly press: number;
  readonly idle: number;

  constructor(glyph: string, lit: boolean, focused: boolean, press: number, idle: number) {
    this.glyph = glyph;
    this.lit = lit;
    this.focused = focused;
    this.press = press;
    this.idle = idle;
  }
}

/** `NpRingsLook`. */
export class NpRingsLook {
  readonly rings: NpRingLook[];

  constructor(rings: NpRingLook[]) {
    this.rings = rings;
  }
}

/** `NpBackLook`. */
export class NpBackLook {
  readonly hidden: boolean;
  readonly press: number;

  constructor(hidden: boolean, press: number) {
    this.hidden = hidden;
    this.press = press;
  }
}

/** `NpMarkLook`. */
export class NpMarkLook {
  readonly shown: boolean;
  readonly press: number;

  constructor(shown: boolean, press: number) {
    this.shown = shown;
    this.press = press;
  }
}

/** `NpCover`: a cover's x offset during a swipe, and whether it shows the art. */
export class NpCover {
  readonly dx: number;
  readonly shown: boolean;
  readonly track: number | null;

  constructor(dx: number, shown: boolean, track: number | null = null) {
    this.dx = dx;
    this.shown = shown;
    this.track = track;
  }
}

/** `NpTextLook`. */
export class NpTextLook {
  readonly shown: NpShown;
  readonly covers: NpCover[];

  constructor(shown: NpShown, covers: NpCover[]) {
    this.shown = shown;
    this.covers = covers;
  }
}

/** `npRingsLook`: every ring's glyph, lit state, focus, press glow and idle alpha. */
export function npRingsLook(m: NowPlayingModel, now: number, hideFocus: boolean): NpRingsLook {
  // Reading `revision` is what makes Compose recompose; the port is a plain
  // call, so the read is a no-op kept for the side-effect's sake.
  m.revision;
  const idle = m.idleAlpha(now);
  const rings: NpRingLook[] = [];
  const n = m.rings();
  for (let i = 0; i < n; i++) {
    const dead = m.variant && ((i === 1 && !m.phoneShuffle) || (i > 1 && !m.phoneRepeat));
    const focused = !dead && !hideFocus && !m.titleFocus && m.ring === i;
    const lit = dead ? false : (m.variant && i === 0 ? focused : m.on(i));
    rings.push(new NpRingLook(m.glyph(i), lit, focused, m.press[i].at(now).lit,
      focused ? 1.0 : idle));
  }
  return new NpRingsLook(rings);
}

/** `npBackLook`. */
export function npBackLook(m: NowPlayingModel, now: number, hideFocus: boolean): NpBackLook {
  m.revision;
  return new NpBackLook(hideFocus, m.press[NP_BACK].at(now).lit);
}

/** `npMarkLook`. */
export function npMarkLook(m: NowPlayingModel, now: number): NpMarkLook {
  m.revision;
  return new NpMarkLook(m.markAt(now) && (!m.variant || m.lyrics.phoneLyrics),
    m.press[NP_MARK].at(now).factor);
}

/** `npTextLook`. */
export function npTextLook(m: NowPlayingModel, g: NpLayout, now: number): NpTextLook {
  m.revision;
  return new NpTextLook(m.shownAt(now), npCovers(m, g, now));
}

/** `npCovers`: the covers on screen during a track swipe. */
export function npCovers(m: NowPlayingModel, g: NpLayout, now: number): NpCover[] {
  if (!m.slideBusy()) {
    return [];
  }
  const sl = m.slide;
  const o = Math.round(f(f(m.slideOffset(now)) * f(g.p)));
  const w = px(g.s.w, g.p);
  const t = sl.target;
  if (t !== null) {
    return [new NpCover(o, m.shown.track === t, t),
      new NpCover(o - sl.dir * w, m.shown.track === sl.start, sl.start)];
  }
  const out: NpCover[] = [new NpCover(o, true, m.shown.track)];
  if (sl.next !== null) {
    out.push(new NpCover(o + w, false, sl.next));
  }
  if (sl.prev !== null) {
    out.push(new NpCover(o - w, false, sl.prev));
  }
  return out;
}

/** `npStatusAlpha`. */
export function npStatusAlpha(m: NowPlayingModel, now: number): number {
  m.revision;
  return m.idleAlpha(now);
}

/** `npTitleGlow`: the title's press-glow level, or null when it is not lit. */
export function npTitleGlow(m: NowPlayingModel, now: number): number | null {
  const v = m.titleGlow.level(now);
  return v > 0 ? v : null;
}

/** `NpFrame`: everything one frame of the page draws from. */
export class NpFrame {
  readonly text: NpTextLook;
  readonly back: NpBackLook;
  readonly mark: NpMarkLook;
  readonly rings: NpRingsLook;
  readonly status: number;
  readonly art: number;

  constructor(text: NpTextLook, back: NpBackLook, mark: NpMarkLook, rings: NpRingsLook,
    status: number, art: number = 1.0) {
    this.text = text;
    this.back = back;
    this.mark = mark;
    this.rings = rings;
    this.status = status;
    this.art = art;
  }
}

/** `npFrame`. */
export function npFrame(m: NowPlayingModel, g: NpLayout, now: number, hideFocus: boolean): NpFrame {
  return new NpFrame(npTextLook(m, g, now), npBackLook(m, now, hideFocus), npMarkLook(m, now),
    npRingsLook(m, now, hideFocus), npStatusAlpha(m, now), m.artIn(now));
}
