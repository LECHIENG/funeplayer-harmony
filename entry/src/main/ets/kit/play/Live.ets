// The live player: the state machine, the audio sink and the now-playing model,
// wired together the way `MusicHost` wires them on Android.
//
// On Android the chain is `FuneClient` -> `MusicSource.player.state` ->
// `NowPlayingFeed` -> `NowPlayingModel`. Here it is `Player` -> `PlayState` ->
// this file -> `NowPlayingModel`, with `AudioSink` on the same published state,
// so what the page draws and what the speaker plays come from one value.
//
// `PlayerTimer` is the seam that lets the state machine be tested against a
// manual clock; this file supplies the other implementation of that seam,
// backed by `setTimeout`, and runs it on the device.

import { common } from '@kit.AbilityKit';
import { Boarda105 } from '../../gen/TokBoard';
import { Nav, Scale } from '../Fonts';
import { ArtRef, artTrack, NpShown, Repeat } from '../np/Track';
import { NowPlayingModel } from '../np/NowPlayingModel';
import { ArtDecoder, ArtSource, ArtWalk, npArtEffect } from '../np/NpArt';
import { ArtImage, Pic, PixelArt } from '../art/Art';
import { artKeyOf } from './Cover';
import { Codec, EngineEvent, Format, PlayState, Track } from './Engine';
import { Player, PlayerLibrary, PlayerStore, PlayerTimer } from './Player';
import { AudioSink, DateClock, SinkEvents, SinkLog, SourceResolver, TrackSource } from './Audio';
import { MediaSession, SessionLog, SessionRow, SessionSink } from './Session';
import { Listing, Row } from '../api/Library';
import { LocalLibrary } from '../library/LocalLibrary';
import { NpInput } from '../np/NpInput';
import { NpOnAct } from '../np/NpLayer';
import { NpHalf, npFlat } from '../np/NpSplit';
import { NpLayout } from '../np/NpLayout';
import { Swipe } from '../touch/Gesture';
import { LiveAct, LiveHost, ToastLine } from './LiveHost';

/** The page scale for a canvas size, the way the probes build one. */
function scaleOf(widthPx: number, heightPx: number): Scale {
  const board = new Boarda105();
  const stdPpu = Math.min(widthPx / 240, heightPx / board.canvasH);
  const wPx = Math.min(widthPx, Math.round(240 * stdPpu));
  const stdH = heightPx / stdPpu;
  return new Scale(stdPpu, stdPpu, wPx / stdPpu, stdH, stdH, 0, wPx, heightPx, board,
    Nav.Gesture, false, stdH, false, false, false, 0, 0, null, 0);
}

/**
 * Reference design space the live layout falls back to when the window geometry
 * has not been published to AppStorage yet.
 */
const REF_W = 1080;
const REF_H = 2160;

/**
 * The page scale for the real window. Reads `winW` / `winH` published by
 * EntryAbility; falls back to the reference design space when the geometry is
 * missing or non-positive. Reuses `scaleOf`, the same fit helper the probes
 * build their scale through.
 */
function liveScale(): Scale {
  let widthPx = REF_W;
  let heightPx = REF_H;
  try {
    const winW = AppStorage.get<number>('winW');
    const winH = AppStorage.get<number>('winH');
    if (winW !== undefined && winW > 0) {
      widthPx = winW;
    }
    if (winH !== undefined && winH > 0) {
      heightPx = winH;
    }
  } catch (e) {
    // Keep the reference fallback if the AppStorage read fails.
  }
  return scaleOf(widthPx, heightPx);
}

/** A `setTimeout`-backed `PlayerTimer`. */
export class SystemTimer implements PlayerTimer {
  private next: number = 1;
  private readonly live: Map<number, number> = new Map<number, number>();

  after(ms: number, run: () => void): number {
    const id = this.next++;
    const h = setTimeout(() => {
      this.live.delete(id);
      run();
    }, ms);
    this.live.set(id, h);
    return id;
  }

  cancel(id: number): void {
    const h = this.live.get(id);
    if (h !== undefined) {
      clearTimeout(h);
      this.live.delete(id);
    }
  }
}

/**
 * The imported index, as the machine's library and as the sink's resolver.
 *
 * This is the same shape the shell's `ShellLib` has: the machine is handed the
 * real imported files, so nothing in the app plays a bundled stand-in any more.
 */
class LibLibrary implements PlayerLibrary, SourceResolver {
  private readonly lib: LocalLibrary;

  constructor(lib: LocalLibrary) {
    this.lib = lib;
  }

  present(): void {
    // The index is the app's own sandbox file, so it is always readable.
  }

  track(id: number): Track | null {
    const s = this.lib.song(id);
    if (s === null || s.durationMs <= 0) {
      // A zero duration arms the machine's end-of-track timer at once, so such a
      // file is refused the way the machine refuses a missing one.
      return null;
    }
    return new Track(s.id, s.title, s.uri, s.durationMs, new Format(44100, 16, 2), Codec.MP3);
  }

  idsOfListing(listing: string, generation: number): number[] {
    // The page always plays explicit ids; no listing is played by name.
    return [];
  }

  service(id: number): boolean {
    return false;
  }

  source(id: number): TrackSource | null {
    const s = this.lib.song(id);
    return s === null ? null : new TrackSource(id, '', s.uri);
  }
}

/** The marker `LibArt.art` hands the effect: the bytes are never read. */
const LIB_ART_MARK: Uint8Array = new Uint8Array(1);

/**
 * The imported covers, as the page's art source.
 *
 * `LiveArt` read rawfile bytes and decoded them; the imported library already
 * decodes (`LocalLibrary.cover` → `squarePixelArt`), so this source answers a
 * marker from `art()` and lets the decoder hand back the cached image, starting
 * the read on a miss and returning null so the next frame retries — the same
 * one-frame-at-a-time retry `LiveArt` used.
 */
class LibArt implements ArtSource, ArtWalk {
  private readonly lib: LocalLibrary;
  private readonly log: (line: string) => void;
  private readonly hits: Map<string, PixelArt> = new Map<string, PixelArt>();
  private readonly inflight: Set<string> = new Set<string>();
  private rev: number = 0;
  private asked: string = '';
  private askedTrack: number = -1;
  private askedSide: number = 0;

  constructor(lib: LocalLibrary, log: (line: string) => void) {
    this.lib = lib;
    this.log = log;
  }

  art(ref: ArtRef, side: number): Uint8Array | null {
    this.asked = `${artKeyOf(ref)}|${side}`;
    this.askedTrack = ref.track;
    this.askedSide = side;
    return LIB_ART_MARK;
  }

  revision(): number {
    return this.rev;
  }

  /** A frame cannot block, so the retry is the next frame's effect run. */
  await(at: number): boolean {
    return false;
  }

  decoder(): ArtDecoder {
    return new LibDecoder(this);
  }

  /** The image for the key `art()` last asked for, when it has landed. */
  hit(key: string): PixelArt | undefined {
    return this.hits.get(key);
  }

  /** Starts the library read for `key` unless one is already running. */
  begin(key: string): void {
    if (this.inflight.has(key)) {
      return;
    }
    this.inflight.add(key);
    this.lib.cover(this.askedTrack, this.askedSide).then((art: ArtImage | null) => {
      this.inflight.delete(key);
      if (art === null || !(art instanceof PixelArt)) {
        this.log(`art: no cover ${key}`);
        return;
      }
      this.hits.set(key, art);
      // The revision is what `artWalk` waits on; bumping it is what makes the
      // next effect run find the cover.
      this.rev++;
    }).catch((e: Error) => {
      this.inflight.delete(key);
      this.log(`art: cover threw ${e.message}`);
    });
  }

  /** The key the pending read belongs to. */
  get pendingKey(): string {
    return this.asked;
  }
}

/** `ArtDecoder` over `LibArt`: a cache hit, or null after starting the read. */
class LibDecoder implements ArtDecoder {
  private readonly art: LibArt;

  constructor(art: LibArt) {
    this.art = art;
  }

  decode(bytes: Uint8Array, px: number, config: number, pic: (p: Pic) => void): ArtImage | null {
    const key = this.art.pendingKey;
    const hit = this.art.hit(key);
    if (hit !== undefined) {
      pic(hit.pic());
      return hit.withConfig(config);
    }
    this.art.begin(key);
    return null;
  }
}

/**
 * The sink's log, as a class rather than an object literal: ArkTS rejects
 * structural literals, and the page wants the last few lines anyway.
 */
class SinkLines implements SinkLog {
  private readonly lines: string[] = [];
  private readonly keep: number;

  constructor(keep: number) {
    this.keep = keep;
  }

  log(line: string): void {
    this.lines.push(line);
    while (this.lines.length > this.keep) {
      this.lines.shift();
    }
  }

  text(): string {
    return this.lines.join('  ');
  }
}

/** The store the machine writes its queue back to. */class LiveStore implements PlayerStore {
  private rev: number = 0;
  ids: number[] = [];

  queueRevision(): number {
    return this.rev;
  }

  queued(list: number[], revision: number): void {
    this.ids = list;
    this.rev = revision;
  }

  played(id: number): void {
  }
}

/**
 * The whole live player, as one object.
 *
 * `tick()` is what the page calls on its frame timer: it re-feeds the
 * now-playing model when the machine published something new — the same edge
 * `NowPlayingFeed`'s `LaunchedEffect(state)` runs on — and then steps the
 * model's own animations up to now.
 */
export class LivePlayer implements SessionSink, SessionLog, SinkEvents {
  readonly player: Player;
  readonly model: NowPlayingModel = new NowPlayingModel();
  /** The imported library this player reads; nothing here is bundled any more. */
  readonly lib: LocalLibrary;
  /** Every song row, in listing order — the queue `start()` plays from. */
  readonly rows: Row[];

  private readonly sink: AudioSink;
  private readonly session: MediaSession;
  private readonly lines: SinkLines;
  private readonly now: () => number;
  private readonly art: LibArt;
  private readonly artSide: number;
  private readonly toastLine: ToastLine = new ToastLine();
  private readonly missing: string[] = [];
  private readonly host: LiveHost;
  private readonly halves: NpHalf[];
  private readonly act: LiveAct;
  readonly input: NpInput;

  private lastRevision: number = -1;
  private lastIndex: number = -1;
  private lastTrack: number | null = null;
  private lastPlaying: boolean = false;
  /** True while a focus loss is holding the transport, so the regain resumes. */
  private interrupted: boolean = false;

  /**
   * @param pageScale the scale the page is laid out in. The host owns the
   *   window geometry, so it passes the Scale it draws with and the player's
   *   hit rects (`halves`) land in the same space as the pixels. Left
   *   `undefined`, the player falls back to `liveScale()`, which reads `winW` /
   *   `winH` from AppStorage — the stand-in for the probes, which have no host.
   * @param lib the imported library. It is required: this player used to ship
   *   four bundled tones so it had something to decode, and that stand-in is
   *   gone — a caller with no library has nothing to play.
   */
  constructor(context: common.UIAbilityContext, now: () => number, pageScale: Scale | undefined,
    lib: LocalLibrary) {
    this.now = now;
    this.lib = lib;
    this.rows = lib.view().page(Listing.songs(), 0, 1000).rows;
    const library: LibLibrary = new LibLibrary(lib);
    this.lines = new SinkLines(6);
    this.sink = new AudioSink(context, library, this.lines, new DateClock(), (ms: number) => {
      // The decoder reports its own position; the page reads the anchor, so
      // nothing to do here but let the frame timer repaint.
    }, this);
    this.player = new Player(() => Date.now() * 1000000, new SystemTimer(), library,
      new LiveStore(), (e: EngineEvent) => this.onEvent(e));
    this.session = new MediaSession(context, this, this);
    // The covers come from the imported files themselves, decoded by the
    // library (`LocalLibrary.cover`), not from a bundled image.
    this.art = new LibArt(lib, (line: string) => this.lines.log(line));
    this.artSide = 180;
    // The page is a single flat half: this build has no fold support yet, and
    // `npFlat` is what the original uses on an unfolded device.
    const g = new NpLayout(pageScale === undefined ? liveScale() : pageScale);
    this.halves = [npFlat(g)];
    this.host = new LiveHost(this, this.toastLine, (name: string) => {
      this.missing.push(name);
      while (this.missing.length > 3) {
        this.missing.shift();
      }
    });
    this.input = new NpInput(this.model, this.halves, this.host, null, null,
      () => this.now());
    this.act = new LiveAct(this.input);
    this.player.subscribe((s: PlayState) => {
      this.sink.sync(s);
      this.session.sync(s, this.sessionRow(s.track), Date.now() * 1000000);
    });
  }

  /** Starts the first imported track, which is what the page does on first show. */
  start(): void {
    const ids: number[] = [];
    for (let i = 0; i < this.rows.length; i++) {
      ids.push(this.rows[i].id);
    }
    if (ids.length === 0) {
      // Nothing imported yet: there is nothing to play, and handing the machine
      // an empty queue would arm its end-of-track timer at once.
      return;
    }
    this.player.play(ids, 0, 0);
    this.pull();
  }

  /** Feeds the machine's state into the model when it changed, then steps time. */
  tick(): void {
    this.pull();
    this.pullArt();
    this.model.stepTo(this.now());
  }

  /**
   * The art effect, run on the row the page shows.
   *
   * `npArtEffect` early-outs on an unchanged key, so this is cheap every frame:
   * it only decodes when the track or the side changed, and it is also how a
   * decode that finished in the background gets picked up — the source bumps
   * its revision, the effect re-enters, and the cover lands.
   */
  private pullArt(): void {
    const track = this.model.shown.track;
    if (track === null) {
      return;
    }
    const ref = artTrack(track);
    npArtEffect(this.model, this.art, track, ref, this.artSide, null, this.art,
      this.art.decoder());
  }

  private pull(): void {
    const s = this.player.current;
    if (s.queueRevision === this.lastRevision && s.index === this.lastIndex
      && s.track === this.lastTrack && s.playing === this.lastPlaying) {
      return;
    }
    this.lastRevision = s.queueRevision;
    this.lastIndex = s.index;
    this.lastTrack = s.track;
    this.lastPlaying = s.playing;
    this.model.feedState(s.view());
    const shown = this.rowOf(s.track);
    if (shown !== null) {
      this.model.sync(shown, this.now());
    }
  }

  /** The `NpShown` the page draws for a track. */
  private rowOf(id: number | null): NpShown | null {
    if (id === null) {
      return null;
    }
    for (let i = 0; i < this.rows.length; i++) {
      const r = this.rows[i];
      if (r.id !== id) {
        continue;
      }
      const has = i + 1 < this.rows.length;
      const next = has ? this.rows[i + 1] : null;
      return new NpShown(r.id, r.durationMs === null ? 0 : r.durationMs, r.sub,
        r.album === null ? '' : r.album, r.title, next === null ? '' : next.title, [], null, '',
        next === null ? null : next.id);
    }
    return null;
  }

  /** The row the session names: title, artist, album, duration. */
  private sessionRow(id: number | null): SessionRow | null {
    if (id === null) {
      return null;
    }
    for (let i = 0; i < this.rows.length; i++) {
      const r = this.rows[i];
      if (r.id === id) {
        return new SessionRow(r.id, r.title, r.sub, r.album === null ? '' : r.album,
          r.durationMs === null ? 0 : r.durationMs);
      }
    }
    return null;
  }

  /** The last few sink log lines, for the on-device check. */
  logText(): string {
    return this.lines.text();
  }

  /** The last toast line a gesture asked for, or ''. */
  toastText(): string {
    return this.toastLine.count === 0
      ? '' : `${this.toastLine.text}${this.toastLine.title.length > 0 ? ' / ' + this.toastLine.title : ''}`;
  }

  /** The pages a gesture asked for that this build does not have yet. */
  missingText(): string {
    return this.missing.join(',');
  }

  /** The layout the page and the hit tests share. */
  layout(): NpLayout {
    return this.halves[0].g;
  }

  /** The single half the touch machine tests against. */
  halvesOf(): NpHalf[] {
    return this.halves;
  }

  /** The action sink `NpTouch` reports into. */
  actOf(): NpOnAct {
    return this.act;
  }

  /** `MusicHost.up`, on the release. */
  release(upX: number | null): void {
    this.input.up(upX);
  }

  /** `MusicHost.skip`, from an arbiter swipe. */
  swipe(s: number): void {
    this.input.skip(s);
  }

  private onEvent(e: EngineEvent): void {
    if (e.kind === EngineEvent.FAILED) {
      this.lines.log(`engine: failed ${e.track} ${e.message}`);
    }
  }

  // ---------------------------------------------------------- transport

  toggle(): void {
    this.player.toggle();
    this.pull();
  }

  /**
   * `SessionSink.play`: idempotent on purpose. The lock screen, the control
   * centre and the headset buttons each send their own `play`, and a repeated
   * or stale one must not stop the music the way a toggle would.
   */
  play(): void {
    if (this.player.current.playing) {
      return;
    }
    this.player.resume();
    this.pull();
  }

  /** `SessionSink.pause`: idempotent for the same reason. */
  pause(): void {
    if (!this.player.current.playing) {
      return;
    }
    this.player.pause();
    this.pull();
  }

  // ------------------------------------------------------- outside events

  /**
   * `SinkEvents.focus`: another stream took the sound away, or gave it back.
   *
   * The machine is the only thing allowed to move the transport, so the pause
   * goes through it. `interrupted` records that the stop was not the user's,
   * which is what makes the regain resume instead of leaving the player parked
   * with a clock that no longer matches the speaker.
   */
  focus(begin: boolean): void {
    if (begin) {
      if (this.player.current.playing) {
        this.interrupted = true;
        this.player.pause();
        this.pull();
      }
      return;
    }
    if (this.interrupted) {
      this.interrupted = false;
      this.player.resume();
      this.pull();
    }
  }

  /**
   * `SinkEvents.deviceLost`: the output device went away, so the stream would
   * otherwise move to the speaker. The original pauses here and does not resume
   * on its own: the user plugs back in and presses play.
   */
  deviceLost(): void {
    this.interrupted = false;
    if (this.player.current.playing) {
      this.player.pause();
      this.pull();
    }
  }

  next(): void {
    this.player.next();
    this.pull();
  }

  prev(): void {
    this.player.prev();
    this.pull();
  }

  seekTo(ms: number): void {
    this.player.seek(ms);
    this.pull();
  }

  /** The play position in ms, from the machine's anchor. */
  positionMs(): number {
    return this.player.current.anchor.ms(this.now() * 1000000);
  }

  durationMs(): number {
    return this.player.current.durationMs;
  }

  playing(): boolean {
    return this.player.current.playing;
  }

  /** The current track's title, or '' when nothing is loaded. */
  title(): string {
    const id = this.player.current.track;
    if (id === null) {
      return '';
    }
    for (let i = 0; i < this.rows.length; i++) {
      if (this.rows[i].id === id) {
        return this.rows[i].title;
      }
    }
    return '';
  }

  /** Cycles the repeat ring the way the button does: Off -> All -> One -> Off. */
  cycleRepeat(): void {
    const r = this.player.current.repeat;
    this.player.setRepeat(r === Repeat.Off ? Repeat.All
      : (r === Repeat.All ? Repeat.One : Repeat.Off));
    this.pull();
  }

  shuffle(): void {
    this.player.shuffle(!this.player.current.shuffle);
    this.pull();
  }

  /** `SessionSink.stop`: the lock screen's stop button. */
  stop(): void {
    this.player.stop();
    this.pull();
  }

  /** `SessionSink.repeat`: a loop-mode command from the system. */
  repeat(mode: Repeat): void {
    this.player.setRepeat(mode);
    this.pull();
  }

  /** `SessionLog.log`: the session reports here, into the same line buffer. */
  log(line: string): void {
    this.lines.log(line);
  }

  /** Releases the decoder and the session; call from `aboutToDisappear`. */
  shutdown(): void {
    this.session.release();
    this.sink.release();
  }
}
