// The system media session: what the lock screen, the control centre and the
// headset buttons talk to.
//
// The original has no equivalent file. On Android the session is Media3's:
// `EnginePlayer` implements `MediaSession.Callback` and builds a
// `Player.Commands` / `MediaMetadata` pair from the same `PlayerState` the rest
// of the app reads, and Media3 publishes it. HarmonyOS splits that in two — an
// `AVPlayer` for the sound (Audio.ets) and an `AVSession` for the metadata and
// the transport commands — so this file is the second half of the same
// boundary.
//
// The mapping follows `EnginePlayer.state()` and `metadata()`:
//   * title / artist / album / duration come from the queue row, and the row
//     the session names is the one the machine says is current, not one this
//     file remembers;
//   * play/pause/stop/next/previous map straight onto the machine's commands;
//   * `seek` maps onto `Player.seek`, which clamps to the track;
//   * the loop mode follows `Repeat` (Off -> SEQUENCE, All -> LIST, One ->
//     SINGLE), which is `repeatOf` in the original;
//   * `PLAYBACK_STATE_PLAY` / `PAUSE` / `STOP` follow `state.playing` and
//     whether anything is loaded.
//
// The session never invents a position: it publishes the anchor's ms, which is
// the same number the page draws.

import { avSession } from '@kit.AVSessionKit';
import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { image } from '@kit.ImageKit';
import { Repeat } from '../np/Track';
import { PlayState } from './Engine';

/** What the session needs to know about the current row. */
export class SessionRow {
  readonly id: number;
  readonly title: string;
  readonly artist: string;
  readonly album: string;
  readonly durationMs: number;

  constructor(id: number, title: string, artist: string, album: string, durationMs: number) {
    this.id = id;
    this.title = title;
    this.artist = artist;
    this.album = album;
    this.durationMs = durationMs;
  }
}

/**
 * The transport the session's commands drive.
 *
 * `play` and `pause` are two idempotent commands rather than one `toggle`:
 * the lock screen, the control centre and the headset buttons send them
 * independently, and a repeated or stale `play` must not stop the music.
 */
export interface SessionSink {
  /** Starts playback when it is not running; a no-op when it already is. */
  play(): void;

  /** Stops playback when it is running; a no-op when it already is not. */
  pause(): void;

  next(): void;

  prev(): void;

  seekTo(ms: number): void;

  stop(): void;

  /** `setRepeat`, from a loop-mode command. */
  repeat(mode: Repeat): void;
}

/** Where the session's failures are reported. */
export interface SessionLog {
  log(line: string): void;
}

const TAG = 'fune-player';

/**
 * How far the anchor may sit from the last pushed position before the system
 * card is re-anchored. The system extrapolates the position from `updateTime`,
 * so an in-app seek is invisible to it until the next push.
 */
const SEEK_PUSH_MS = 1000;

/**
 * Publishes the player to the system and routes its commands back.
 *
 * `sync` is called on every published state, so the session is never ahead of
 * or behind the machine. Creating the session is asynchronous; commands that
 * arrive before it exists are dropped, which is correct because the machine
 * publishes again on every change and nothing is lost by ignoring a stale one.
 */
export class MediaSession {
  private readonly context: common.UIAbilityContext;
  private readonly sink: SessionSink;
  private readonly log: SessionLog;
  private session: avSession.AVSession | null = null;
  private opening: boolean = false;
  private closed: boolean = false;

  /** The last row published, so a metadata push is not repeated needlessly. */
  private rowId: number = -1;
  /** The last transport pushed, so `setAVPlaybackState` is not spammed. */
  private lastPlaying: boolean = false;
  private lastPosRow: number = -1;
  private lastLoop: number = -1;
  /** The last position pushed, so an in-app seek reads as a jump. */
  private lastPos: number = -1;
  /** Metadata of the row currently published, kept so artwork updates re-push it. */
  private meta: avSession.AVMetadata | null = null;
  /** Artwork of the current track (PixelMap), pushed as `mediaImage`. */
  private artwork: image.PixelMap | null = null;
  /** The track id `artwork` belongs to, so a stale cover never leaks to the next song. */
  private artworkTrack: number = -1;
  /** Clicking the media card / island launches the app with `openNp=1`. */
  private launchAgent: WantAgent | null = null;
  /** Long-running audioPlayback task while playing in the background. */
  private backgroundOn: boolean = false;
  /** The last state pushed, so a pause stops the background task once. */
  private playingNow: boolean = false;

  constructor(context: common.UIAbilityContext, sink: SessionSink, log: SessionLog) {
    this.context = context;
    this.sink = sink;
    this.log = log;
    this.buildAgent();
    this.open();
  }

  /** Build the want agent that reopens the app on the Now Playing page. */
  private buildAgent(): void {
    const bundle: string = this.context.abilityInfo.bundleName;
    const params: Record<string, Object> = { 'openNp': 1 };
    const want: wantAgent.WantAgentInfo = {
      wants: [{
        bundleName: bundle,
        abilityName: 'EntryAbility',
        parameters: params,
      }],
      actionType: wantAgent.OperationType.START_ABILITY,
      requestCode: 1,
    };
    wantAgent.getWantAgent(want).then((a: WantAgent) => {
      this.launchAgent = a;
      this.publishLaunch();
    }).catch((e: BusinessError) => {
      this.log.log(`session: agent ${e.code}`);
    });
  }

  private publishLaunch(): void {
    const s = this.session;
    const a = this.launchAgent;
    if (s === null || a === null) {
      return;
    }
    s.setLaunchAbility(a).catch((e: BusinessError) => {
      this.log.log(`session: launch ${e.code}`);
    });
  }

  /** `setArtwork(track, pm)`: cover of the row on air; pushes it to the media card. */
  setArtwork(track: number, pm: image.PixelMap | null): void {
    if (track === this.artworkTrack && pm === this.artwork) {
      return;
    }
    this.artworkTrack = track;
    this.artwork = pm;
    this.pushMeta();
  }

  private pushMeta(): void {
    const s = this.session;
    const base = this.meta;
    if (s === null || base === null) {
      return;
    }
    const meta: avSession.AVMetadata = {
      assetId: base.assetId,
      title: base.title,
      artist: base.artist,
      album: base.album,
      duration: base.duration,
    };
    if (this.artworkTrack === this.rowId && this.artwork !== null) {
      meta.mediaImage = this.artwork;
    }
    this.meta = meta;
    s.setAVMetadata(meta).catch((e: BusinessError) => {
      this.log.log(`session: metadata ${e.code}`);
    });
  }

  private startBackground(): void {
    if (this.backgroundOn) {
      return;
    }
    this.backgroundOn = true;
    const agent = this.launchAgent;
    if (agent === null) {
      return;
    }
    backgroundTaskManager.startBackgroundRunning(this.context, ['audioPlayback'], agent)
      .then(() => {
        this.log.log('session: background audioPlayback started');
      }).catch((e: BusinessError) => {
        this.backgroundOn = false;
        this.log.log(`session: background start ${e.code}`);
      });
  }

  private stopBackground(): void {
    if (!this.backgroundOn) {
      return;
    }
    this.backgroundOn = false;
    backgroundTaskManager.stopBackgroundRunning(this.context).then(() => {
      this.log.log('session: background audioPlayback stopped');
    }).catch((e: BusinessError) => {
      this.log.log(`session: background stop ${e.code}`);
    });
  }

  private open(): void {
    if (this.session !== null || this.opening) {
      return;
    }
    this.opening = true;
    avSession.createAVSession(this.context, TAG, 'audio').then((s: avSession.AVSession) => {
      if (this.closed) {
        s.destroy().catch((e: BusinessError) => this.log.log(`session: destroy ${e.code}`));
        return;
      }
      if (!this.bind(s)) {
        // A session whose handlers did not register can never be activated, and
        // `open` would not retry while `this.session` is set. Drop it so the
        // next sync() builds a fresh one instead of pushing into a dead session.
        s.destroy().catch((e: BusinessError) => this.log.log(`session: destroy ${e.code}`));
        return;
      }
      this.session = s;
      return s.activate().then(() => {
        this.publishLaunch();
        return s.setBackgroundPlayMode(avSession.BackgroundPlayMode.ENABLE_BACKGROUND_PLAY);
      }).catch((e: BusinessError) => {
        this.log.log(`session: activate ${e.code}`);
      });
    }).catch((e: BusinessError) => {
      this.log.log(`session: create ${e.code} ${e.message}`);
    }).finally(() => {
      this.opening = false;
    });
  }

  /**
   * Registers the command handlers, once the session exists.
   *
   * `on` throws when the session is already gone or the command is not
   * supported, so the whole registration is guarded and reported as `false`;
   * the caller then discards the session rather than activating a half-bound one.
   */
  private bind(s: avSession.AVSession): boolean {
    try {
      s.on('play', () => this.sink.play());
      s.on('pause', () => this.sink.pause());
      s.on('stop', () => this.sink.stop());
      s.on('playNext', () => this.sink.next());
      s.on('playPrevious', () => this.sink.prev());
      s.on('seek', (time: number) => this.sink.seekTo(time));
      s.on('setLoopMode', (mode: avSession.LoopMode) => this.sink.repeat(repeatOf(mode)));
      return true;
    } catch (e) {
      this.log.log('session: bind failed');
      return false;
    }
  }

  /**
   * Publishes one state. `row` is the current queue row, or null when nothing
   * is loaded; a null row pushes a stopped state and no metadata.
   */
  sync(state: PlayState, row: SessionRow | null, nowNanos: number): void {
    const s = this.session;
    if (s === null) {
      this.open();
      return;
    }
    if (row !== null && row.id !== this.rowId) {
      this.rowId = row.id;
      this.meta = {
        assetId: `${row.id}`,
        title: row.title,
        artist: row.artist,
        album: row.album,
        duration: row.durationMs,
      };
      this.pushMeta();
    }
    const loop = loopOf(state.repeat);
    if (loop !== this.lastLoop) {
      this.lastLoop = loop;
      s.setAVPlaybackState({ loopMode: loop }).catch((e: BusinessError) => {
        this.log.log(`session: loop ${e.code}`);
      });
    }
    // The system extrapolates the position from `updateTime`, so a push is only
    // needed when the transport changes, the row does, or the position jumps:
    // an in-app seek would otherwise leave the card extrapolating from the old
    // spot, and a pause must carry the position the decoder stopped at.
    const id = row === null ? -1 : row.id;
    const playing: boolean = row !== null && state.playing;
    if (playing !== this.playingNow) {
      this.playingNow = playing;
      if (playing) {
        this.startBackground();
      } else {
        this.stopBackground();
      }
    }
    const pos = state.anchor.ms(nowNanos);
    const jumped = Math.abs(pos - this.lastPos) > SEEK_PUSH_MS;
    if (state.playing === this.lastPlaying && id === this.lastPosRow && !jumped) {
      this.lastPos = pos;
      return;
    }
    this.lastPlaying = state.playing;
    this.lastPosRow = id;
    this.lastPos = pos;
    const play: avSession.AVPlaybackState = {
      state: row === null ? avSession.PlaybackState.PLAYBACK_STATE_STOP
        : (state.playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY
          : avSession.PlaybackState.PLAYBACK_STATE_PAUSE),
      speed: 1,
      position: {
        elapsedTime: pos,
        updateTime: Date.now(),
      },
    };
    s.setAVPlaybackState(play).catch((e: BusinessError) => {
      this.log.log(`session: state ${e.code}`);
    });
  }

  /** Releases the session; call from the page's `aboutToDisappear`. */
  release(): void {
    this.closed = true;
    this.playingNow = false;
    this.stopBackground();
    const s = this.session;
    this.session = null;
    if (s === null) {
      return;
    }
    s.deactivate().then(() => s.destroy()).catch((e: BusinessError) => {
      this.log.log(`session: release ${e.code}`);
    });
  }
}

/** `repeatOf` from EnginePlayer.kt, against the HarmonyOS loop-mode set. */
export function loopOf(r: Repeat): avSession.LoopMode {
  switch (r) {
    case Repeat.One:
      return avSession.LoopMode.LOOP_MODE_SINGLE;
    case Repeat.All:
      return avSession.LoopMode.LOOP_MODE_LIST;
    default:
      return avSession.LoopMode.LOOP_MODE_SEQUENCE;
  }
}

/** The reverse: a loop-mode command becomes a `Repeat`. */
export function repeatOf(mode: avSession.LoopMode): Repeat {
  switch (mode) {
    case avSession.LoopMode.LOOP_MODE_SINGLE:
      return Repeat.One;
    case avSession.LoopMode.LOOP_MODE_LIST:
      return Repeat.All;
    default:
      return Repeat.Off;
  }
}
