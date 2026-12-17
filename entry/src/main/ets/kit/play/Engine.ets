// Ported 1:1 from kit/api/.../engine/Output.kt, kit/api/.../EngineEvent.kt,
// kit/api/.../PlayerState.kt and the Track shape of kit/fake/.../Fixture.kt
// (GPL-3.0-or-later).
//
// The player's vocabulary: what a decode format is, which output it goes to,
// what the engine reports, and the full state the transport publishes. The
// now-playing page only reads a narrowed view of `PlayState` (Track.ets's
// `PlayerState`); this file carries the rest because the state machine needs it.

import { Anchor, PlayerState, Repeat } from '../np/Track';

/** `Output` from engine/Output.kt. */
export class Output {
  static readonly SYSTEM: number = 0;
  static readonly BIT_PERFECT: number = 1;
  static readonly USB: number = 2;

  static nameOf(v: number): string {
    switch (v) {
      case Output.BIT_PERFECT:
        return 'BitPerfect';
      case Output.USB:
        return 'Usb';
      default:
        return 'System';
    }
  }
}

/** `Format` from engine/Output.kt. */
export class Format {
  readonly rate: number;
  readonly bits: number;
  readonly channels: number;

  constructor(rate: number, bits: number, channels: number) {
    this.rate = rate;
    this.bits = bits;
    this.channels = channels;
  }

  withChannels(channels: number): Format {
    return new Format(this.rate, this.bits, channels);
  }

  equals(o: Format | null): boolean {
    return o !== null && this.rate === o.rate && this.bits === o.bits
      && this.channels === o.channels;
  }

  toString(): string {
    return `${this.rate}/${this.bits}/${this.channels}`;
  }
}

/** `Codec` from fake/Fixture.kt, as the ordinal of the enum. */
export class Codec {
  static readonly FLAC: number = 0;
  static readonly MP3: number = 1;
  static readonly AAC: number = 2;
  static readonly WAV: number = 3;
  static readonly DSF: number = 4;
}

/** The `Track` fields the player reads, from fake/Fixture.kt. */
export class Track {
  readonly id: number;
  readonly title: string;
  readonly file: string;
  readonly ms: number;
  readonly format: Format;
  readonly codec: number;
  readonly broken: boolean;
  readonly book: boolean;

  constructor(id: number, title: string, file: string, ms: number, format: Format,
    codec: number = Codec.FLAC, broken: boolean = false, book: boolean = false) {
    this.id = id;
    this.title = title;
    this.file = file;
    this.ms = ms;
    this.format = format;
    this.codec = codec;
    this.broken = broken;
    this.book = book;
  }
}

/** `PlayFails` from PlayerState.kt. */
export class PlayFails {
  readonly seq: number;
  readonly cardSeq: number;
  readonly run: number;
  readonly runN: number;
  readonly title: string;
  readonly card: boolean;

  constructor(seq: number = 0, cardSeq: number = 0, run: number = 0, runN: number = 0,
    title: string = '', card: boolean = false) {
    this.seq = seq;
    this.cardSeq = cardSeq;
    this.run = run;
    this.runN = runN;
    this.title = title;
    this.card = card;
  }

  static readonly NONE: PlayFails = new PlayFails();
}

/** `EngineEvent` from EngineEvent.kt, as a tag plus payload fields. */
export class EngineEvent {
  static readonly STARTED: number = 0;
  static readonly ENDED: number = 1;
  static readonly FAILED: number = 2;
  static readonly OUTPUT_LOST: number = 3;
  static readonly ROUTE_TIMEOUT: number = 4;
  static readonly FORMAT_CHANGED: number = 5;
  static readonly ROUTE_CHANGED: number = 6;
  static readonly XRUNS: number = 7;
  static readonly QUEUE_CHANGED: number = 8;

  readonly kind: number;
  readonly track: number;
  readonly message: string;
  readonly input: Format | null;
  readonly output: Format | null;
  readonly route: number;
  readonly resampled: boolean;
  readonly count: number;

  constructor(kind: number, track: number = 0, message: string = '',
    input: Format | null = null, output: Format | null = null, route: number = 0,
    resampled: boolean = false, count: number = 0) {
    this.kind = kind;
    this.track = track;
    this.message = message;
    this.input = input;
    this.output = output;
    this.route = route;
    this.resampled = resampled;
    this.count = count;
  }

  static started(track: number): EngineEvent {
    return new EngineEvent(EngineEvent.STARTED, track);
  }

  static ended(track: number): EngineEvent {
    return new EngineEvent(EngineEvent.ENDED, track);
  }

  static failed(track: number, message: string): EngineEvent {
    return new EngineEvent(EngineEvent.FAILED, track, message);
  }

  static outputLost(): EngineEvent {
    return new EngineEvent(EngineEvent.OUTPUT_LOST);
  }

  static routeTimeout(): EngineEvent {
    return new EngineEvent(EngineEvent.ROUTE_TIMEOUT);
  }

  static formatChanged(input: Format, output: Format): EngineEvent {
    return new EngineEvent(EngineEvent.FORMAT_CHANGED, 0, '', input, output);
  }

  static routeChanged(route: number, resampled: boolean): EngineEvent {
    return new EngineEvent(EngineEvent.ROUTE_CHANGED, 0, '', null, null, route, resampled);
  }

  static xruns(count: number): EngineEvent {
    return new EngineEvent(EngineEvent.XRUNS, 0, '', null, null, 0, false, count);
  }

  static queueChanged(): EngineEvent {
    return new EngineEvent(EngineEvent.QUEUE_CHANGED);
  }

  /** The dump form the reference prints, so a difference names the event. */
  toString(): string {
    switch (this.kind) {
      case EngineEvent.STARTED:
        return `Started(${this.track})`;
      case EngineEvent.ENDED:
        return `Ended(${this.track})`;
      case EngineEvent.FAILED:
        return `Failed(${this.track},${this.message})`;
      case EngineEvent.OUTPUT_LOST:
        return 'OutputLost';
      case EngineEvent.ROUTE_TIMEOUT:
        return 'RouteTimeout';
      case EngineEvent.FORMAT_CHANGED:
        return `FormatChanged(${this.input === null ? '' : this.input.toString()}`
          + `->${this.output === null ? '' : this.output.toString()})`;
      case EngineEvent.ROUTE_CHANGED:
        return `RouteChanged(${Output.nameOf(this.route)},${this.resampled})`;
      case EngineEvent.XRUNS:
        return `Xruns(${this.count})`;
      default:
        return 'QueueChanged';
    }
  }
}

/**
 * `PlayerState` from PlayerState.kt, complete.
 *
 * The now-playing page reads a narrowed `PlayerState` (Track.ets); this one adds
 * the engine fields the state machine sets. `view()` is the projection the page
 * consumes, so there is exactly one source of truth for the numbers.
 */
export class PlayState {
  queueSize: number;
  queueRevision: number;
  index: number;
  track: number | null;
  playing: boolean;
  anchor: Anchor;
  shuffle: boolean;
  repeat: Repeat;
  route: number;
  resampled: boolean;
  input: Format | null;
  output: Format | null;
  xruns: number;
  book: boolean;
  sleepAtNanos: number | null;
  sleepEnd: boolean;
  service: number | null;
  fails: PlayFails;
  noOutput: boolean;

  constructor(queueSize: number = 0, queueRevision: number = 0, index: number = -1,
    track: number | null = null, playing: boolean = false, anchor: Anchor = Anchor.NONE,
    shuffle: boolean = false, repeat: Repeat = Repeat.Off, route: number = Output.SYSTEM,
    resampled: boolean = false, input: Format | null = null, output: Format | null = null,
    xruns: number = 0, book: boolean = false, sleepAtNanos: number | null = null,
    sleepEnd: boolean = false, service: number | null = null,
    fails: PlayFails = PlayFails.NONE, noOutput: boolean = false) {
    this.queueSize = queueSize;
    this.queueRevision = queueRevision;
    this.index = index;
    this.track = track;
    this.playing = playing;
    this.anchor = anchor;
    this.shuffle = shuffle;
    this.repeat = repeat;
    this.route = route;
    this.resampled = resampled;
    this.input = input;
    this.output = output;
    this.xruns = xruns;
    this.book = book;
    this.sleepAtNanos = sleepAtNanos;
    this.sleepEnd = sleepEnd;
    this.service = service;
    this.fails = fails;
    this.noOutput = noOutput;
  }

  static readonly NONE: PlayState = new PlayState();

  get durationMs(): number {
    return this.anchor.durationMs;
  }

  /**
   * `copy()` from PlayerState.kt: a new value with every field the same, so the
   * caller can set the two or three fields a command changes. Kotlin's copy is
   * one call with named arguments; ArkTS has neither, so this is a clone plus
   * assignment at the call site.
   */
  clone(): PlayState {
    return new PlayState(this.queueSize, this.queueRevision, this.index, this.track,
      this.playing, this.anchor, this.shuffle, this.repeat, this.route, this.resampled,
      this.input, this.output, this.xruns, this.book, this.sleepAtNanos, this.sleepEnd,
      this.service, this.fails, this.noOutput);
  }

  /** `sleepLeftMs` from PlayerState.kt. */
  sleepLeftMs(nowElapsedNanos: number): number {
    const MILLI = 1000000;
    const PERCENT = 100;
    if (this.sleepAtNanos !== null) {
      return Math.max(Math.trunc((this.sleepAtNanos - nowElapsedNanos) / MILLI), 0);
    }
    if (this.sleepEnd) {
      return Math.trunc(Math.max(this.durationMs - this.anchor.ms(nowElapsedNanos), 0)
        * PERCENT / this.anchor.speedPct);
    }
    return 0;
  }

  /** The projection `NowPlayingModel.feedState` consumes. */
  view(): PlayerState {
    return new PlayerState(this.queueSize, this.queueRevision, this.index, this.track,
      this.playing, this.anchor, this.shuffle, this.repeat, this.service, this.noOutput);
  }

  /** The dump form the reference prints. */
  toString(): string {
    const a = this.anchor;
    return `q=${this.queueSize} rev=${this.queueRevision} i=${this.index} t=${this.track}`
      + ` playing=${this.playing} frame=${a.frame} rate=${a.rate} dur=${a.durationMs}`
      + ` running=${a.running} speed=${a.speedPct} shuffle=${this.shuffle}`
      + ` repeat=${repeatName(this.repeat)} book=${this.book} service=${this.service}`
      + ` noOut=${this.noOutput}`;
  }
}

export function repeatName(r: Repeat): string {
  switch (r) {
    case Repeat.All:
      return 'All';
    case Repeat.One:
      return 'One';
    default:
      return 'Off';
  }
}
