// Ported 1:1 from kit/screens/.../nowplaying/LyricsModel.kt and LyricsForm.kt
// (GPL-3.0-or-later).
//
// Fidelity notes. Every counter is a Long or Int in Kotlin; here they are
// doubles, which is exact for the ranges involved (ms stamps are capped at
// 3.6e8 and fx values at 2^16 * a small fraction). The `Dim` mirror uses
// `2 * back - now`, which stays exact. `fxMul` shifts right arithmetically, so
// the port uses Math.floor on the division rather than truncation.

import { Tok } from '../../gen/Tok';
import { Curves } from '../motion/Curves';
import { Dir, Frame, VariantMotion } from '../motion/VariantMotion';
import { LrcLine, LrcParsed, lrcParse, lrcShift, utf8Bytes } from './Lrc';
import type { PhoneLyrics } from './PhoneLyrics';
import { RowSpec, RowTrack, ThumbFade } from './ThumbFade';
// Type-only: `Track.ets` imports `NpLayout`, so a value import here would close
// a cycle and leave module-scope constants half-initialised.
import type { PhoneTrack } from './Track';

export const LYRIC_NONE = -2;
export const LYRIC_TITLE = -1;
const MIRROR = 2;
const WAKE_SLACK_MS = 25;
const SPEED_PCT = 100;
const ONE = 65536;

/**
 * `LyricsStyle`, `NoSynced` and `LyricsForm` as constant sets.
 *
 * An enum would be the natural shape, but these files also run under Node's
 * strip-only TypeScript, which does not lower enums — and ArkTS rejects an
 * untyped object literal, so each set declares its own shape.
 */
export class LyricsStyle {
  static readonly Text: number = 0;
  static readonly Mv: number = 1;
}

export class NoSynced {
  static readonly Saver: number = 0;
  static readonly Text: number = 1;
}

export class LyricsForm {
  static readonly Normal: number = 0;
  static readonly Text: number = 1;
  static readonly Mv: number = 2;
  static readonly Zune: number = 3;
}

export function lyricsForm(style: number, noSynced: number, on: boolean, timed: boolean,
  any: boolean): number {
  if (style === LyricsStyle.Text) {
    return (on && timed) ? LyricsForm.Text : LyricsForm.Normal;
  }
  if (!on) {
    return LyricsForm.Normal;
  }
  if (timed) {
    return LyricsForm.Mv;
  }
  if (noSynced === NoSynced.Saver) {
    return LyricsForm.Zune;
  }
  return any ? LyricsForm.Text : LyricsForm.Normal;
}

/** `LyricAt`. */
export class LyricAt {
  readonly shown: number | null;
  readonly playing: number | null;
  readonly pos: number;
  readonly variant: boolean;
  readonly running: boolean;
  readonly speedPct: number;

  constructor(shown: number | null, playing: number | null, pos: number, variant: boolean,
    running: boolean, speedPct: number = SPEED_PCT) {
    this.shown = shown;
    this.playing = playing;
    this.pos = pos;
    this.variant = variant;
    this.running = running;
    this.speedPct = speedPct;
  }
}

/** `LyricView`, as a tag plus the Column fields. */
export const LYRIC_VIEW_BLANK = 0;
export const LYRIC_VIEW_PLAIN = 1;
export const LYRIC_VIEW_COLUMN = 2;

export class LyricView {
  readonly kind: number;
  readonly from: number;
  readonly to: number;
  readonly p: number;

  constructor(kind: number, from: number = 0, to: number = 0, p: number = 0) {
    this.kind = kind;
    this.from = from;
    this.to = to;
    this.p = p;
  }
}

function fxMul(a: number, b: number): number {
  return Math.floor((a * b) / 65536);
}

function fxProgress(e: number, d: number): number {
  if (d > 0) {
    return Math.min(Math.max(Math.floor((e * 65536) / d), 0), ONE);
  }
  return ONE;
}

/** `Dim`: a fixed-point 0..1 fade that can be mirrored mid-flight. */
class Dim {
  from: number = 0;
  to: number = 0;
  start: number = 0;
  dur: number = 0;
  back: number = -1;

  private value(t: number): number {
    const e = t - this.start;
    if (this.dur <= 0 || e >= this.dur) {
      return this.to;
    }
    if (e <= 0) {
      return this.from;
    }
    return this.from + fxMul(this.to - this.from, Curves.decel.fx(fxProgress(e, this.dur)));
  }

  at(now: number): number {
    return this.value(this.back < 0 ? now : MIRROR * this.back - now);
  }

  run(now: number, target: number, ms: number): void {
    this.from = this.at(now);
    this.to = target;
    this.start = now;
    this.dur = ms;
    this.back = -1;
  }

  set(v: number): void {
    this.from = v;
    this.to = v;
    this.dur = 0;
    this.back = -1;
  }

  moving(now: number): boolean {
    const t = this.back < 0 ? now : MIRROR * this.back - now;
    return this.dur > 0 && t >= this.start && t - this.start < this.dur;
  }

  mirror(now: number): void {
    if (this.back >= 0) {
      this.start += MIRROR * (now - this.back);
    }
    this.back = this.back < 0 ? now : -1;
  }
}

/** `LyricsModel` from LyricsModel.kt. */
export class LyricsModel {
  track: number | null = null;
  pending: boolean = false;
  lines: LrcLine[] = [];
  plain: string[] = [];
  offsetMs: number = 0;
  gen: number = 0;
  mode: boolean = false;
  want: boolean = false;
  quiet: boolean = false;
  hand: number | null = null;
  style: number = LyricsStyle.Text;
  noSynced: number = NoSynced.Saver;
  offered: boolean = true;
  private otherOn: boolean = false;
  private carry: boolean = false;
  phoneLyrics: boolean = false;
  phoneMode: boolean = false;
  revision: number = 0;
  lineShown: number = LYRIC_NONE;
  slideFrom: number = LYRIC_NONE;
  slideAt: number = 0;
  slideD: number = 0;
  nextDue: number = -1;
  slideEnd: number = -1;
  private slide: boolean = false;

  readonly plainTrack: RowTrack = new RowTrack(1, 0);
  readonly plainFade: ThumbFade = new ThumbFade();

  held: (t: number) => number | null = () => null;

  private src: LrcLine[] = [];
  private carried: number = 0;
  private lineTrack: number | null = null;
  private slideTrack: number | null = null;
  private slideGen: number = -1;
  private fadeAt: number = -1;
  private backAt: number = -1;
  private dimValue: Dim = new Dim();
  private seeded: boolean = false;

  private bump(): void {
    this.revision++;
  }

  private cut(): void {
    this.slide = false;
    this.slideEnd = -1;
  }

  private changed(): void {
    this.gen++;
    this.cut();
    this.plainTrack.countTo(0, 0);
    this.bump();
  }

  /** `other` from LyricsModel.kt: clearing it also drops `carry`. */
  get other(): boolean {
    return this.otherOn;
  }

  set other(v: boolean) {
    this.otherOn = v;
    if (!v) {
      this.carry = false;
    }
  }

  begin(track: number): void {
    this.track = track;
    this.pending = true;
    this.src = [];
    this.lines = [];
    this.plain = [];
    this.changed();
  }

  load(track: number, text: string | null, offsetMs: number, carries: boolean = false): void {
    const p = text === null ? new LrcParsed([], []) : lrcParse(utf8Bytes(text));
    this.loaded(track, p, offsetMs, carries ? offsetMs : 0);
  }

  private loaded(track: number, p: LrcParsed, served: number, carried: number): void {
    if (this.track !== track) {
      return;
    }
    const same = !this.pending && p.lines.map(l => l.text).join('\u0000') === this.src.map(l => l.text).join('\u0000')
      && p.plain.join('\u0000') === this.plain.join('\u0000');
    const off = this.held(track) ?? served;
    const shifted = lrcShift(p.lines, off - carried);
    this.src = p.lines;
    this.carried = carried;
    this.offsetMs = off;
    if (same && sameLines(shifted, this.lines)) {
      return;
    }
    this.lines = shifted;
    this.plain = p.plain;
    this.pending = false;
    if (track === this.hand && this.lines.length === 0 && this.plain.length === 0) {
      this.hand = null;
    }
    if (same) {
      this.retimed();
    } else {
      this.changed();
    }
  }

  private keeps(track: number): boolean {
    return track === this.track && !this.pending;
  }

  /**
   * `readPhone`: the lyric source is an external session, not the library.
   *
   * Three differences from `read(Lyrics, ...)`, all of them load-bearing: the
   * track key is `shown` (the session's track number, not the lyric source's
   * own id), the served offset is `pl.offsetMs(t)` with `carried` left at 0,
   * so the shift is the absolute offset rather than a delta.
   *
   * The original is `suspend` only because `parsed` hops to an IO dispatcher;
   * parsing is pure, so the port does it inline and returns the same result.
   */
  readPhone(pl: PhoneLyrics, t: PhoneTrack, shown: number): void {
    if (!this.keeps(shown)) {
      this.begin(shown);
    }
    const text = pl.lyrics(t);
    const off = pl.offsetMs(t);
    const p = text === null ? new LrcParsed([], []) : lrcParse(utf8Bytes(text));
    this.loaded(shown, p, off, 0);
  }

  read(shown: number | null, phone: boolean): boolean {
    return !phone && shown !== null && this.keeps(shown);
  }

  timed(shown: number | null, phone: boolean): boolean {
    return this.read(shown, phone) && this.lines.length > 0;
  }

  target(shown: number | null, phone: boolean): boolean {
    return this.form(shown, phone) === LyricsForm.Text;
  }

  lyricsOn(): boolean {
    return this.want && !this.quiet;
  }

  styleNow(): number {
    if (!this.offered) {
      return LyricsStyle.Text;
    }
    if (!this.other) {
      return this.style;
    }
    return this.style === LyricsStyle.Mv ? LyricsStyle.Text : LyricsStyle.Mv;
  }

  any(shown: number | null, phone: boolean): boolean {
    return this.read(shown, phone) && (this.lines.length > 0 || this.plain.length > 0);
  }

  form(shown: number | null, phone: boolean): number {
    return lyricsForm(this.styleNow(), this.noSynced, this.lyricsOn(),
      this.timed(shown, phone), this.any(shown, phone));
  }

  wanted(on: boolean): boolean {
    if (on) {
      this.quiet = false;
    } else {
      this.other = false;
    }
    if (this.want === on) {
      return false;
    }
    this.want = on;
    return true;
  }

  open(shown: number | null, variant: boolean, quiet: boolean = false): void {
    this.quiet = quiet && !(this.carry && this.other);
    this.carry = false;
    this.hand = null;
    this.mode = this.target(shown, variant);
    this.lineTrack = null;
    this.cut();
    this.land(variant);
  }

  retime(track: number, ms: number): void {
    if (track !== this.track || this.pending || ms === this.offsetMs) {
      return;
    }
    this.offsetMs = ms;
    this.lines = lrcShift(this.src, ms - this.carried);
    this.retimed();
  }

  private retimed(): void {
    this.lineTrack = null;
    this.cut();
    this.gen++;
    this.bump();
  }

  has(shown: number | null): boolean {
    return shown !== null && this.track === shown && !this.pending
      && (this.lines.length > 0 || this.plain.length > 0);
  }

  on(variant: boolean): boolean {
    return (variant && this.phoneLyrics) ? this.phoneMode : this.mode;
  }

  shown(variant: boolean): boolean {
    return this.on(variant) && (!variant || this.phoneLyrics);
  }

  index(at: LyricAt): number {
    if ((at.variant && !this.phoneLyrics) || at.shown === null || this.track !== at.shown
      || at.playing !== at.shown) {
      return LYRIC_NONE;
    }
    if (this.pending) {
      return LYRIC_TITLE;
    }
    if (this.lines.length === 0) {
      return LYRIC_NONE;
    }
    return this.lineAt(at.pos);
  }

  private lineAt(ms: number): number {
    let lo = 0;
    let hi = this.lines.length;
    while (lo < hi) {
      const mid = Math.floor((lo + hi) / 2);
      if (ms < this.lines[mid].ms) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    return lo - 1;
  }

  due(at: LyricAt, seenAt: number, now: number): number {
    return this.shown(at.variant) ? this.lineDue(at, seenAt, now) : -1;
  }

  lineDue(at: LyricAt, seenAt: number, now: number): number {
    if (!at.running || this.index(at) === LYRIC_NONE) {
      return -1;
    }
    const i = this.lineAt(at.pos);
    if (i + 1 >= this.lines.length) {
      return -1;
    }
    const due = seenAt + Math.max(1, Math.trunc(((this.lines[i + 1].ms - at.pos) * SPEED_PCT) / at.speedPct));
    if (due > now) {
      return due;
    }
    return due + WAKE_SLACK_MS > now ? due + WAKE_SLACK_MS : -1;
  }

  step(now: number, at: LyricAt): void {
    if (this.slide && now - this.slideAt >= this.slideD) {
      this.cut();
    }
    const fresh = at.shown !== this.lineTrack;
    const line = this.index(at);
    if (!fresh && line === this.lineShown) {
      return;
    }
    this.cut();
    const drawn = !fresh && !this.pending && this.track !== null && this.track === this.slideTrack
      && this.gen === this.slideGen;
    if (drawn && line >= 0 && line === this.lineShown + 1) {
      const stamp = this.lines[line].ms;
      const late = Math.max(0, at.pos - stamp);
      let d = Math.trunc(Tok.motion_lyricSlide);
      if (line + 1 < this.lines.length) {
        d = Math.min(d, this.lines[line + 1].ms - stamp);
      }
      if (d - late >= Math.trunc(Tok.motion_scroll)) {
        this.slideFrom = this.lineShown;
        this.slideAt = now - late;
        this.slideD = d;
        this.slide = true;
        this.slideEnd = this.slideAt + this.slideD;
      }
    }
    this.lineTrack = at.shown;
    this.lineShown = line;
    this.nextDue = this.due(at, now, now);
    this.bump();
  }

  view(now: number, at: LyricAt): LyricView {
    this.step(now, at);
    this.slideTrack = null;
    if (at.shown !== null && this.track === at.shown && this.pending) {
      return new LyricView(LYRIC_VIEW_BLANK);
    }
    const line = this.lineShown;
    if (line === LYRIC_NONE && this.has(at.shown)) {
      return new LyricView(LYRIC_VIEW_PLAIN);
    }
    if (line !== LYRIC_NONE && (this.track !== at.shown || line >= this.lines.length)) {
      return new LyricView(LYRIC_VIEW_BLANK);
    }
    if (line !== LYRIC_NONE) {
      this.slideTrack = this.track;
      this.slideGen = this.gen;
    }
    const moving = this.slide && line >= 0;
    const p = moving ? Curves.expOut6.fx(fxProgress(now - this.slideAt, this.slideD)) : ONE;
    return new LyricView(LYRIC_VIEW_COLUMN, moving ? this.slideFrom : line, line, p);
  }

  sliding(now: number): boolean {
    return this.slide && now - this.slideAt < this.slideD;
  }

  turn(on: boolean, variant: boolean): void {
    if (variant && this.phoneLyrics) {
      this.phoneMode = on;
    } else {
      this.mode = on;
    }
    this.lineTrack = null;
    this.cut();
    this.bump();
  }

  echo(on: boolean, variant: boolean): void {
    if (on === this.phoneMode) {
      return;
    }
    this.phoneMode = on;
    this.lineTrack = null;
    this.cut();
    if (variant) {
      this.land(true);
    } else {
      this.bump();
    }
  }

  toggle(now: number, variant: boolean = false): void {
    this.turn(!this.on(variant), variant);
    this.dimValue.run(now, this.shown(variant) ? ONE : 0, Math.trunc(Tok.motion_variantFade));
    this.fadeAt = now;
    this.backAt = -1;
  }

  reverse(now: number, variant: boolean = false): void {
    this.turn(!this.on(variant), variant);
    this.dimValue.mirror(now);
    if (this.backAt < 0) {
      this.backAt = now;
    } else {
      this.fadeAt += MIRROR * (now - this.backAt);
      this.backAt = -1;
    }
  }

  close(): void {
    this.quiet = false;
    this.hand = null;
    this.mode = false;
    this.lineTrack = null;
    this.cut();
    this.land();
  }

  seed(on: boolean): void {
    if (this.seeded) {
      return;
    }
    this.seeded = true;
    this.want = on;
    this.open(this.track, false);
  }

  land(variant: boolean = false): void {
    this.dimValue.set(this.shown(variant) ? ONE : 0);
    this.fadeAt = -1;
    this.backAt = -1;
    this.bump();
  }

  private fadeE(now: number): number {
    return this.backAt < 0 ? now - this.fadeAt : MIRROR * this.backAt - this.fadeAt - now;
  }

  fading(now: number): boolean {
    if (this.fadeAt < 0) {
      return false;
    }
    const e = this.fadeE(now);
    return this.backAt < 0 ? e < VariantMotion.total(Dir.Out) : e > 0;
  }

  fade(now: number): Frame | null {
    return this.fading(now) ? VariantMotion.frame(Dir.Out, this.fadeE(now)) : null;
  }

  stepTo(now: number): void {
    if (this.fadeAt < 0 || this.fading(now)) {
      return;
    }
    this.fadeAt = -1;
    this.backAt = -1;
    this.bump();
  }

  dim(now: number): number {
    return this.dimValue.at(now);
  }

  dimming(now: number): boolean {
    return this.dimValue.moving(now);
  }

  plainRows(spec: RowSpec, rows: number): void {
    this.plainTrack.resizeSpec(spec);
    if (this.plainTrack.count !== rows) {
      this.plainTrack.countTo(rows, this.plainTrack.first);
    }
  }

  scrolled(): void {
    this.bump();
  }

  moving(now: number): boolean {
    return this.sliding(now) || this.fading(now) || this.plainFade.fading(now);
  }

  wakeAt(at: LyricAt, now: number): number {
    const d = this.due(at, now, now);
    const fd = this.plainFade.wakeAt(now);
    if (d < 0) {
      return fd;
    }
    return fd < 0 ? d : Math.min(d, fd);
  }

  rest(at: LyricAt, now: number): number {
    this.nextDue = this.due(at, now, now);
    return this.wakeAt(at, now);
  }

  unseen(): void {
    this.nextDue = -1;
    this.cut();
  }
}

/** Structural equality of two line lists, as Kotlin's `List<Line> ==` sees it. */
function sameLines(a: LrcLine[], b: LrcLine[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    const x = a[i];
    const y = b[i];
    if (x.ms !== y.ms || x.text !== y.text || x.endMs !== y.endMs || x.words.length !== y.words.length) {
      return false;
    }
    for (let k = 0; k < x.words.length; k++) {
      if (x.words[k].byte !== y.words[k].byte || x.words[k].ms !== y.words[k].ms) {
        return false;
      }
    }
  }
  return true;
}
