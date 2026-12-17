// Ported 1:1 from kit/fake/.../FakePlayer.kt (GPL-3.0-or-later).
//
// The player's state machine: the queue, what is loaded, what the anchor says,
// and every command's effect on the published state. The original is a
// `FakePlayer` — the reference implementation the app ships in its demo build —
// and it is the only complete `Player` in the tree, so it is the thing to match.
//
// Fidelity notes.
//   * Kotlin's `suspend` becomes an ordinary call here: the only suspension
//     points are `delay()` for the end-of-track timer and the sleep timer, and
//     both go through the injected `PlayerTimer`. The verifier drives a manual
//     timer, so the whole machine runs deterministically with no coroutines.
//   * `clock()` returns NANOSECONDS, as the original does (it multiplies the ms
//     counter by 1e6). Every `Anchor` computation therefore stays exact.
//   * `Mutex.withLock` is dropped: the original's lock exists to serialise
//     coroutines, and the port has no concurrency, so it cannot change state.
//   * `data class copy(...)` is a `clone()` plus the fields the command sets;
//     Kotlin's named arguments have no ArkTS equivalent.

import { KotlinRandom, FakeQueue } from '../queue/Queue';
import { PlayPrefs, PlayThrough } from '../api/Library';
import { Anchor, PlayerState, Repeat } from '../np/Track';
import {
  Codec, EngineEvent, Format, Output, PlayFails, PlayState, Track, repeatName,
} from './Engine';

const SEED = 7;
const RESTART_MS = 3000;
const NANOS = 1000000000;
const SYSTEM_CEILING = 96000;
const USB_CEILING = 384000;
const STEREO = 2;
const DSD_441 = 2822400;
const DSD_PCM_441 = 352800;
const DSD_PCM_48 = 384000;
const DSD_PCM_BITS = 24;
const PERCENT = 100;
const MILLI = 1000000;
const MINUTE = 60000;
const MAX_SLEEP = 24 * 60;
const MAX_SKIP = 24 * 60 * MINUTE;
const STANDARD_RATES: number[] = [32000, 44100, 48000, 64000, 88200, 96000, 176400, 192000,
  352800, 384000];
const SPEEDS: number[] = [50, 100, 150, 200];
const MISSING = 'missing';
const UNREADABLE = 'unreadable';
const ABOVE_CEILING = 'rate above the ceiling';

/** A timer the machine can arm and cancel, standing in for `scope.launch/delay`. */
export interface PlayerTimer {
  after(ms: number, run: () => void): number;

  cancel(id: number): void;
}

/** What the player needs from the library: presence, tracks, listing ids. */
export interface PlayerLibrary {
  /** Throws `NoCardError` when no card is present, as `FakeLibrary.present` does. */
  present(): void;

  track(id: number): Track | null;

  idsOfListing(listing: string, generation: number): number[];

  service(id: number): boolean;
}

/** What the player writes back to the store. */
export interface PlayerStore {
  queueRevision(): number;

  queued(ids: number[], revision: number): void;

  played(id: number): void;
}

/** `Refused` from Library.kt. */
export class RefusedError extends Error {
  constructor(text: string = '') {
    super(text.length > 0 ? text : 'refused');
    this.name = 'Refused';
  }
}

/** `Stale` from Library.kt. */
export class StaleError extends Error {
  constructor(revision: number) {
    super(`revision ${revision} stale`);
    this.name = 'Stale';
  }
}

/** `NoCard` from Library.kt. */
export class NoCardError extends Error {
  constructor() {
    super('card not available');
    this.name = 'NoCard';
  }
}

/** `PlayRequest` from Player.kt. */
export class PlayRequest {
  readonly id: number;
  readonly track: number;

  constructor(id: number, track: number) {
    this.id = id;
    this.track = track;
  }
}

/** The `FakeRequest` the original holds between `request` and `commit`. */
class HeldRequest {
  readonly id: number;
  readonly ids: number[];
  readonly at: number;
  readonly from: string | null;
  readonly shuffle: boolean;

  constructor(id: number, ids: number[], at: number, from: string | null, shuffle: boolean) {
    this.id = id;
    this.ids = ids;
    this.at = at;
    this.from = from;
    this.shuffle = shuffle;
  }
}

/** `failTitle` from FakePlayer.kt. */
export function failTitle(title: string, file: string, card: boolean): string {
  if (title.length > 0) {
    return title;
  }
  if (!card) {
    return '';
  }
  const slash = file.lastIndexOf('/');
  const name = slash >= 0 ? file.substring(slash + 1) : file;
  const dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

/** `FakePlayer`: the player state machine, with no coroutines and no lock. */
export class Player {
  private readonly clock: () => number;
  private readonly timer: PlayerTimer;
  private readonly library: PlayerLibrary;
  private readonly store: PlayerStore;
  private readonly emit: (e: EngineEvent) => void;

  private readonly queue: FakeQueue;
  private state: PlayState = new PlayState();
  private endTimer: number = -1;
  /** `PlayPrefs` (core.cpp `play_`): through / resume. */
  private prefs: PlayPrefs = new PlayPrefs();
  /** Extra ids the through setting adds when the queue runs out. */
  private throughFn: ((through: number, current: number | null, queued: number[]) => number[]) | null = null;

  setPrefs(p: PlayPrefs): void {
    this.prefs = p;
  }

  setThroughFn(fn: (through: number, current: number | null, queued: number[]) => number[]): void {
    this.throughFn = fn;
  }

  /** `Core::restore`: put the saved queue back, paused, at `posMs`. */
  restore(ids: number[], index: number, posMs: number, shuffle: boolean,
    repeat: Repeat): void {
    this.library.present();
    this.held = null;
    this.start(ids, index, posMs, null, shuffle, null, false);
    this.setRepeat(repeat);
  }
  private origin: string | null = null;
  private stopped: boolean = true;
  private bookSpeed: number = PERCENT;
  private sleepAt: number | null = null;
  private sleepTimer: number = -1;
  private sleepEnd: boolean = false;
  private streamed: number | null = null;
  private fails: PlayFails = PlayFails.NONE;
  private failEdge: boolean = true;
  private readonly picks: KotlinRandom;
  private held: HeldRequest | null = null;
  private requests: number = 0;
  private readonly sinks: ((s: PlayState) => void)[] = [];

  /**
   * `Fixture.SERVICE_TRACK`: what a streamed service track loads as. The
   * original reads it off the fixture object; the port takes it from the caller
   * so the machine can be driven without the whole fixture shelf.
   */
  serviceTrack: Track = new Track(0, '', '', 0, new Format(44100, 16, 2));

  constructor(clock: () => number, timer: PlayerTimer, library: PlayerLibrary,
    store: PlayerStore, emit: (e: EngineEvent) => void) {
    this.clock = clock;
    this.timer = timer;
    this.library = library;
    this.store = store;
    this.emit = emit;
    this.queue = new FakeQueue(new KotlinRandom(SEED));
    this.picks = new KotlinRandom(SEED);
  }

  /** The published state, as `state.value` is. */
  get current(): PlayState {
    return this.state;
  }

  /**
   * Follows every published state.
   *
   * The original exposes `state: StateFlow<PlayerState>` and everything
   * downstream — the now-playing page, the audio sink — collects it. This is
   * the same edge, made explicit: `publish` is the only writer, so a sink sees
   * exactly the sequence a collector would.
   */
  subscribe(sink: (s: PlayState) => void): void {
    this.sinks.push(sink);
  }

  get queueSize(): number {
    return this.queue.size;
  }

  get queueSlot(): number {
    return this.queue.slot;
  }

  get queueRevision(): number {
    return this.queue.revision;
  }

  ids(): number[] {
    return this.queue.ids();
  }

  // ------------------------------------------------------------- commands

  play(ids: number[], index: number, posMs: number, shuffle: boolean = false): void {
    this.library.present();
    this.held = null;
    this.start(ids, index, posMs, null, shuffle, null, true);
  }

  playListing(listing: string, generation: number, index: number, posMs: number,
    shuffle: boolean = false): void {
    this.library.present();
    this.held = null;
    this.start(this.library.idsOfListing(listing, generation), index, posMs, listing, shuffle,
      null, true);
  }

  request(ids: number[], index: number, shuffle: boolean, from: string | null): PlayRequest | null {
    this.library.present();
    this.held = null;
    if (ids.length === 0) {
      return null;
    }
    let at: number;
    if (index >= 0 && index < ids.length) {
      at = index;
    } else if (shuffle || this.queue.shuffle) {
      at = this.picks.nextIntUntil(ids.length);
    } else {
      at = 0;
    }
    const h = new HeldRequest(++this.requests, ids, at, from, shuffle);
    this.held = h;
    return new PlayRequest(h.id, ids[at]);
  }

  commit(request: number): boolean {
    const h = this.held;
    if (h === null || h.id !== request) {
      return false;
    }
    this.held = null;
    this.start(h.ids, h.at, 0, h.from, h.shuffle, null, true);
    return true;
  }

  veto(request: number): void {
    const h = this.held;
    if (h !== null && h.id === request) {
      this.held = null;
    }
  }

  toggle(): void {
    if (this.state.playing) {
      this.halt();
    } else {
      this.proceed();
    }
  }

  pause(): void {
    this.halt();
  }

  resume(): void {
    this.proceed();
  }

  next(): void {
    const s = this.state;
    const to = this.queue.slot + 1 < this.queue.size ? this.queue.slot + 1
      : (s.repeat === Repeat.All && this.queue.size > 0 ? 0 : -1);
    if (to >= 0) {
      this.queue.select(to);
      this.load(0, this.stopped || s.playing);
    }
  }

  prev(): void {
    if (this.queue.size === 0) {
      return;
    }
    const s = this.state;
    if (!this.stopped && s.anchor.ms(this.clock()) >= RESTART_MS) {
      this.seekTo(0);
      return;
    }
    const to = this.queue.slot > 0 ? this.queue.slot - 1
      : (s.repeat === Repeat.All ? this.queue.size - 1 : -1);
    if (to < 0) {
      this.seekTo(0);
      return;
    }
    this.queue.select(to);
    this.load(0, this.stopped || s.playing);
  }

  /** 左右切歌卡片的下一首/上一首目标（按真实队列顺序，含随机播放）。 */
  nextTrackId(): number | null {
    const ids = this.queue.ids();
    if (ids.length === 0) {
      return null;
    }
    if (this.queue.slot + 1 < ids.length) {
      return ids[this.queue.slot + 1];
    }
    return this.state.repeat === Repeat.All ? ids[0] : null;
  }

  prevTrackId(): number | null {
    const ids = this.queue.ids();
    if (ids.length === 0) {
      return null;
    }
    if (this.queue.slot > 0) {
      return ids[this.queue.slot - 1];
    }
    return this.state.repeat === Repeat.All ? ids[ids.length - 1] : null;
  }

  /**
   * 滑动手势专用的上一首：不管当前播放到几秒，都切到队列里的上一首，
   * 与卡片预览的上一首封面保持一致（原来的 prev() 超过 3 秒只重播当前曲目）。
   */
  previousTrack(): void {
    const size = this.queue.size;
    if (size === 0) {
      return;
    }
    const s = this.state;
    const to = this.queue.slot > 0 ? this.queue.slot - 1
      : (s.repeat === Repeat.All ? size - 1 : -1);
    if (to < 0) {
      return;
    }
    this.queue.select(to);
    this.load(0, this.stopped || s.playing);
  }

  seek(ms: number): void {
    this.seekTo(ms);
  }

  stop(): void {
    this.cancelEnd();
    const s = this.state;
    if (s.input === null || this.stopped) {
      return;
    }
    const next = s.clone();
    next.playing = false;
    next.anchor = new Anchor(0, s.anchor.rate, this.clock(), false, s.anchor.durationMs,
      s.anchor.speedPct);
    this.publish(next);
  }

  enqueue(ids: number[]): number {
    this.library.present();
    return this.add(ids, null, () => this.queue.enqueue(ids));
  }

  enqueueListing(listing: string, generation: number): number {
    this.library.present();
    const ids = this.library.idsOfListing(listing, generation);
    return this.add(ids, listing, () => this.queue.enqueue(ids));
  }

  playNext(ids: number[]): number {
    this.library.present();
    return this.add(ids, null, () => this.queue.playNext(ids));
  }

  playNextListing(listing: string, generation: number): number {
    this.library.present();
    const ids = this.library.idsOfListing(listing, generation);
    return this.add(ids, listing, () => this.queue.playNext(ids));
  }

  move(from: number, to: number, revision: number): void {
    this.fresh(revision);
    if (this.queue.move(from, to)) {
      this.edited();
    }
  }

  remove(index: number, revision: number): void {
    this.fresh(revision);
    const wasCurrent = index === this.queue.slot;
    if (!this.queue.remove(index)) {
      return;
    }
    if (this.queue.size === 0) {
      this.reset();
    } else if (wasCurrent && this.stopped) {
      this.load(0, false);
      this.stopped = true;
      this.fire(EngineEvent.queueChanged());
    } else if (wasCurrent) {
      this.load(0, this.state.playing);
      this.fire(EngineEvent.queueChanged());
    } else {
      this.edited();
    }
  }

  playAt(index: number, revision: number): void {
    this.library.present();
    this.fresh(revision);
    this.held = null;
    if (index < 0 || index >= this.queue.size) {
      return;
    }
    this.queue.select(index);
    this.load(0, true);
  }

  playNextAt(slot: number, revision: number): void {
    this.fresh(revision);
    const cur = this.queue.slot;
    if (slot < 0 || slot >= this.queue.size || slot === cur || slot === cur + 1) {
      return;
    }
    if (this.queue.move(slot, slot < cur ? cur : cur + 1)) {
      this.edited();
    }
  }

  clear(): void {
    this.reset();
  }

  shuffle(on: boolean): void {
    const r = this.queue.revision;
    this.queue.shuffleOn(on);
    this.publish(this.state);
    if (this.queue.revision !== r) {
      this.fire(EngineEvent.queueChanged());
    }
  }

  setRepeat(mode: Repeat): void {
    const s = this.state.clone();
    s.repeat = mode;
    this.publish(s);
  }

  skip(ms: number): void {
    if (ms < -MAX_SKIP || ms > MAX_SKIP) {
      throw new RangeError(`skip ${ms}`);
    }
    const s = this.state;
    if (s.input === null || this.stopped || !s.book) {
      throw new RefusedError();
    }
    const to = s.anchor.ms(this.clock()) + ms;
    if (to < s.durationMs) {
      this.seekTo(Math.max(to, 0));
    } else if (this.queue.slot + 1 < this.queue.size) {
      this.queue.select(this.queue.slot + 1);
      this.load(0, s.playing);
    } else {
      throw new RefusedError();
    }
  }

  setSpeed(pct: number): void {
    if (SPEEDS.indexOf(pct) < 0) {
      throw new RangeError(`speed ${pct}`);
    }
    const s = this.state;
    if (s.input === null || this.stopped || !s.book) {
      throw new RefusedError();
    }
    this.bookSpeed = pct;
    const f = this.frozen(s);
    const next = s.clone();
    next.anchor = new Anchor(f.frame, f.rate, f.elapsedNanos, s.anchor.running, f.durationMs, pct);
    this.publish(next);
    this.schedule();
  }

  sleep(minutes: number): void {
    if (minutes < 0 || minutes > MAX_SLEEP) {
      throw new RangeError(`sleep ${minutes}`);
    }
    this.cancelSleep();
    this.sleepEnd = false;
    this.sleepAt = minutes === 0 ? null : this.clock() + minutes * MINUTE * MILLI;
    if (this.sleepAt !== null) {
      this.sleepTimer = this.timer.after(minutes * MINUTE, () => this.slept());
    }
    this.publish(this.state);
  }

  playService(id: number): void {
    if (!this.library.service(id)) {
      throw new RefusedError();
    }
    this.start([id], 0, 0, null, false, id, true);
  }

  endOfTrack(): void {
    if (this.queue.current === null) {
      throw new RefusedError();
    }
    this.cancelSleep();
    this.sleepAt = null;
    this.sleepEnd = true;
    this.publish(this.state);
  }

  route(output: number): void {
    const s = this.state;
    if (s.route === output) {
      return;
    }
    const input = s.input;
    const out = input !== null ? this.outputOf(input, output) : null;
    if (input !== null && out === null) {
      const noOut = s.clone();
      noOut.route = output;
      this.publish(noOut);
      this.load(0, s.playing);
      if (this.state.input === null) {
        this.fire(EngineEvent.routeChanged(output, false));
      }
      return;
    }
    const resampled = input !== null && out !== null && out.rate !== input.rate;
    const next = s.clone();
    next.route = output;
    next.resampled = resampled;
    next.input = input;
    next.output = out;
    this.publish(next);
    this.fire(EngineEvent.routeChanged(output, resampled));
    if (input !== null && out !== null) {
      this.fire(EngineEvent.formatChanged(input, out));
    }
  }

  loseOutput(): void {
    const s = this.state;
    if (s.input === null) {
      return;
    }
    this.cancelEnd();
    const next = s.clone();
    next.playing = false;
    next.anchor = this.frozen(s);
    next.noOutput = true;
    this.publish(next);
    this.fire(EngineEvent.outputLost());
  }

  routeTimeout(): void {
    this.cancelEnd();
    const s = this.state;
    this.fire(EngineEvent.routeTimeout());
    if (s.input !== null) {
      const next = s.clone();
      next.playing = false;
      next.anchor = this.frozen(s);
      this.publish(next);
    }
  }

  xrun(): void {
    const s = this.state;
    const next = s.clone();
    next.xruns = s.xruns + 1;
    this.publish(next);
    this.fire(EngineEvent.xruns(next.xruns));
  }

  drop(ids: Set<number>): void {
    const current = this.queue.current;
    if (!this.queue.drop(ids)) {
      return;
    }
    if (this.queue.size === 0) {
      this.reset();
    } else if (this.queue.current !== current) {
      this.load(0, false);
      this.fire(EngineEvent.queueChanged());
    } else {
      this.edited();
    }
  }

  unorigin(listing: string): void {
    if (this.origin !== listing) {
      return;
    }
    this.origin = null;
    this.publish(this.state);
  }

  // ------------------------------------------------------------- internals

  private fresh(revision: number): void {
    if (revision !== this.queue.revision) {
      throw new StaleError(revision);
    }
  }

  private start(ids: number[], index: number, posMs: number, from: string | null,
    shuffle: boolean, service: number | null, play: boolean): void {
    this.origin = from;
    this.streamed = service;
    this.sleepEnd = false;
    this.queue.set(ids, index, shuffle);
    this.load(posMs, play);
    this.fire(EngineEvent.queueChanged());
  }

  private seekTo(ms: number): void {
    const s = this.state;
    if (s.input === null || this.stopped) {
      return;
    }
    const at = Math.min(Math.max(ms, 0), s.durationMs);
    // `at * rate / 1000` in Long: both factors are exact, so the product is too.
    const frame = Math.trunc(at * s.anchor.rate / 1000);
    const next = s.clone();
    next.anchor = new Anchor(frame, s.anchor.rate, this.clock(), s.playing,
      s.anchor.durationMs, s.anchor.speedPct);
    this.publish(next);
    this.schedule();
  }

  private halt(): void {
    this.cancelEnd();
    const s = this.state;
    if (s.input === null || this.stopped) {
      return;
    }
    const next = s.clone();
    next.playing = false;
    next.anchor = this.frozen(s);
    this.publish(next);
  }

  private proceed(): void {
    const s = this.state;
    if (this.queue.current === null) {
      return;
    }
    if (s.input === null || this.stopped || s.anchor.ms(this.clock()) >= s.durationMs) {
      this.load(0, true);
      return;
    }
    this.stopped = false;
    const next = s.clone();
    next.playing = true;
    next.anchor = new Anchor(s.anchor.frame, s.anchor.rate, this.clock(), true,
      s.anchor.durationMs, s.anchor.speedPct);
    next.noOutput = false;
    this.publish(next);
    this.schedule();
  }

  private add(ids: number[], from: string | null, edit: () => void): number {
    if (ids.length === 0) {
      return 0;
    }
    if (this.stopped) {
      this.start(ids, 0, 0, from, false, null, false);
    } else {
      edit();
      this.edited();
    }
    return ids.length;
  }

  private edited(): void {
    this.publish(this.state);
    this.fire(EngineEvent.queueChanged());
  }

  private reset(): void {
    this.cancelEnd();
    this.stopped = true;
    this.origin = null;
    this.sleepEnd = false;
    this.streamed = null;
    this.queue.clear();
    const next = this.state.clone();
    next.playing = false;
    next.anchor = Anchor.NONE;
    next.input = null;
    next.output = null;
    next.resampled = false;
    next.fails = PlayFails.NONE;
    next.service = null;
    next.book = false;
    this.publish(next);
    this.fire(EngineEvent.queueChanged());
  }

  private countFail(t: Track): void {
    const run = this.failEdge ? this.fails.run + 1 : this.fails.run;
    const runN = this.failEdge ? 1 : this.fails.runN + 1;
    this.failEdge = false;
    this.fails = new PlayFails(this.fails.seq + 1, this.fails.cardSeq + 1, run, runN,
      failTitle(t.title, t.file, true), true);
  }

  private fire(e: EngineEvent): void {
    this.emit(e);
  }

  /**
   * `publish`: the queue's own facts are read back into the state, so every
   * command reports the queue as it actually is rather than as it was asked to be.
   */
  private publish(s: PlayState): void {
    if (this.store.queueRevision() !== this.queue.revision) {
      this.store.queued(this.queue.ids(), this.queue.revision);
    }
    const current = this.queue.current;
    const service = current !== null && current === this.streamed ? current : null;
    let book = false;
    if (service === null && current !== null) {
      const t = this.library.track(current);
      book = t !== null && t.book;
    }
    this.state = new PlayState(this.queue.size, this.queue.revision, this.queue.slot,
      service === null ? current : null, s.playing, s.anchor, this.queue.shuffle, s.repeat,
      s.route, s.resampled, s.input, s.output, s.xruns, book, this.sleepAt, this.sleepEnd,
      service, this.fails, s.noOutput);
    for (let i = 0; i < this.sinks.length; i++) {
      this.sinks[i](this.state);
    }
  }

  /** `frame(s)`: the anchor's frame advanced by the wall clock, capped at the end. */
  private frame(s: PlayState): number {
    const a = s.anchor;
    if (!a.running || a.rate <= 0) {
      return a.frame;
    }
    const wall = Math.max(this.clock() - a.elapsedNanos, 0);
    const t = Math.trunc(wall / PERCENT) * a.speedPct
      + Math.trunc((wall % PERCENT) * a.speedPct / PERCENT);
    const f = a.frame + Math.trunc(t / NANOS) * a.rate
      + Math.trunc((t % NANOS) * a.rate / NANOS);
    return Math.min(f, Math.trunc(a.durationMs * a.rate / 1000));
  }

  private frozen(s: PlayState): Anchor {
    return new Anchor(this.frame(s), s.anchor.rate, this.clock(), false, s.anchor.durationMs,
      s.anchor.speedPct);
  }

  outputOf(input: Format, route: number): Format | null {
    let ceiling: number;
    if (route === Output.SYSTEM) {
      ceiling = SYSTEM_CEILING;
    } else if (route === Output.USB) {
      ceiling = USB_CEILING;
    } else {
      return input;
    }
    if (input.rate <= ceiling) {
      return input.withChannels(Math.max(input.channels, STEREO));
    }
    if (input.channels > STEREO) {
      return null;
    }
    for (let shift = 1; shift <= 2; shift++) {
      const rate = input.rate >> shift;
      if (rate << shift !== input.rate || rate > ceiling) {
        continue;
      }
      return STANDARD_RATES.indexOf(rate) >= 0 ? new Format(rate, input.bits, STEREO) : null;
    }
    return null;
  }

  private inputOf(t: Track): Format {
    if (t.codec === Codec.DSF) {
      return new Format(t.format.rate % DSD_441 === 0 ? DSD_PCM_441 : DSD_PCM_48,
        DSD_PCM_BITS, t.format.channels);
    }
    return t.format;
  }

  private load(posMs: number, playing: boolean): void {
    this.cancelEnd();
    const route = this.state.route;
    let t: Track | null = null;
    let out: Format | null = null;
    for (;;) {
      const id = this.queue.current;
      if (id === null) {
        break;
      }
      const found = this.entry(id);
      const o = found !== null && !found.broken ? this.outputOf(this.inputOf(found), route) : null;
      if (found !== null && o !== null) {
        t = found;
        out = o;
        break;
      }
      if (found !== null && found.broken) {
        this.countFail(found);
      }
      this.fire(EngineEvent.failed(id, found === null ? MISSING
        : (found.broken ? UNREADABLE : ABOVE_CEILING)));
      if (this.queue.slot + 1 >= this.queue.size) {
        break;
      }
      this.queue.select(this.queue.slot + 1);
    }
    const s = this.state;
    if (t === null || out === null) {
      this.stopped = true;
      const dead = s.clone();
      dead.playing = false;
      dead.anchor = Anchor.NONE;
      dead.input = null;
      dead.output = null;
      dead.resampled = false;
      dead.book = false;
      this.publish(dead);
      return;
    }
    this.stopped = false;
    const input = this.inputOf(t);
    const resampled = out.rate !== input.rate;
    const at = Math.min(Math.max(posMs, 0), t.ms);
    const anchor = new Anchor(Math.trunc(at * input.rate / 1000), input.rate, this.clock(),
      playing, t.ms, t.book ? this.bookSpeed : PERCENT);
    const next = s.clone();
    next.playing = playing;
    next.anchor = anchor;
    next.resampled = resampled;
    next.input = input;
    next.output = out;
    next.book = t.book;
    next.noOutput = s.noOutput && !playing;
    this.publish(next);
    this.fire(EngineEvent.formatChanged(input, out));
    this.fire(EngineEvent.routeChanged(this.state.route, resampled));
    if (playing) {
      this.store.played(t.id);
      if (t.id !== this.streamed) {
        this.failEdge = true;
        this.fire(EngineEvent.started(t.id));
      }
    }
    this.schedule();
  }

  private schedule(): void {
    this.cancelEnd();
    const s = this.state;
    if (!s.playing || !s.anchor.running) {
      return;
    }
    const left = Math.max(s.durationMs - s.anchor.ms(this.clock()), 0);
    const ms = Math.trunc((left * PERCENT + s.anchor.speedPct - 1) / s.anchor.speedPct);
    this.endTimer = this.timer.after(ms, () => this.ended());
  }

  private cancelEnd(): void {
    if (this.endTimer >= 0) {
      this.timer.cancel(this.endTimer);
      this.endTimer = -1;
    }
  }

  private cancelSleep(): void {
    if (this.sleepTimer >= 0) {
      this.timer.cancel(this.sleepTimer);
      this.sleepTimer = -1;
    }
  }

  private ended(): void {
    this.endTimer = -1;
    const s = this.state;
    const id = this.queue.current;
    if (id === null) {
      return;
    }
    if (id !== this.streamed) {
      this.fire(EngineEvent.ended(id));
    }
    const play = !this.sleepEnd;
    this.sleepEnd = false;
    if (s.repeat === Repeat.One) {
      this.load(0, play);
    } else if (this.queue.slot + 1 < this.queue.size) {
      this.queue.select(this.queue.slot + 1);
      this.load(0, play);
    } else if (s.repeat === Repeat.All) {
      this.queue.select(0);
      this.load(0, play);
    } else {
      // `Core::play_through` (core.cpp:3738): at the tail of the queue with
      // repeat off, the through setting appends the next folder / album /
      // whole library block and playback carries on into it.
      let extra: number[] = [];
      if (play && this.prefs.through !== PlayThrough.Off && this.throughFn !== null) {
        extra = this.throughFn(this.prefs.through, id, this.queue.ids());
      }
      if (extra.length > 0) {
        this.queue.enqueue(extra);
        if (this.queue.slot + 1 < this.queue.size) {
          this.queue.select(this.queue.slot + 1);
          this.load(0, play);
          this.fire(EngineEvent.queueChanged());
          return;
        }
      }
      this.stopped = true;
      const next = s.clone();
      next.playing = false;
      next.anchor = new Anchor(0, s.anchor.rate, this.clock(), false, s.anchor.durationMs,
        s.anchor.speedPct);
      this.publish(next);
    }
  }

  private entry(id: number): Track | null {
    if (id === this.streamed) {
      return this.serviceTrack;
    }
    return this.library.track(id);
  }

  private slept(): void {
    this.sleepTimer = -1;
    this.sleepAt = null;
    this.halt();
    this.publish(this.state);
  }
}

/** The projection the now-playing page consumes from the machine's state. */
export function viewOf(s: PlayState): PlayerState {
  return s.view();
}

/** `repeatName`, re-exported so a driver can print a state in one line. */
export { repeatName };
