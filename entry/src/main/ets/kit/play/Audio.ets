// The audio sink: what actually makes sound.
//
// The original has no equivalent file — on Android the player state comes from an
// out-of-process engine reached through `FuneClient`, and the state machine in
// `FakePlayer.kt` is the reference for its behaviour. This file is the HarmonyOS
// side of that boundary: it follows the state the machine publishes and drives one
// `AVPlayer` to match it, so the numbers the page draws are the numbers the
// speaker is playing.
//
// The mapping is deliberately narrow. `PlayState` says which track is loaded,
// whether it is playing, and where the anchor is; the sink turns that into
// "prepare this file", "play/pause", "seek to this ms". It never invents a
// position: `currentTime` is read back from the AVPlayer, so a stalled decoder
// shows up as a stalled clock rather than as a silent drift.

import { media } from '@kit.MediaKit';
import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { resourceManager } from '@kit.LocalizationKit';
import { PlayState } from './Engine';
import { EqCurve } from '../api/Engine';
import { SoundOut } from './SoundOut';

/** How far the decoder may sit from the anchor before it counts as a seek. */
const SEEK_SLACK_MS = 1000;
/** How long a source may take to reach `initialized` before the load fails. */
const SOURCE_TIMEOUT_MS = 5000;
const NANOS = 1000000;

/**
 * Where a track's bytes live: a `rawfile` name inside the HAP, or the URI the
 * library imported. Exactly one of the two is set; a bundled track has no URI
 * and an imported file has no resource name.
 */
export class TrackSource {
  readonly id: number;
  readonly name: string;
  readonly uri: string;

  constructor(id: number, name: string, uri: string = '') {
    this.id = id;
    this.name = name;
    this.uri = uri;
  }
}

/** An open descriptor handed to the player, in the shape `fdSrc` takes. */
class FdSource {
  readonly fd: number;
  readonly offset: number;
  readonly length: number;

  constructor(fd: number, offset: number, length: number) {
    this.fd = fd;
    this.offset = offset;
    this.length = length;
  }
}

/** Resolves a track id to a playable rawfile, or `null` when there is nothing. */
export interface SourceResolver {
  source(id: number): TrackSource | null;
}

/** What the sink reports back, so the page can show a decode failure. */
export interface SinkLog {
  log(line: string): void;
}

/** The clock the sink reads: `System.nanoTime()`, in nanoseconds. */
export interface SinkClock {
  now(): number;
}

/**
 * What the sink reports about the world outside the state machine.
 *
 * The machine owns the transport, so the sink never pauses anything itself: it
 * only reports, and the owner decides. Without these two events the machine
 * keeps believing it is playing while the platform has already taken the
 * sound away — the page clock runs, the speaker is silent.
 */
export interface SinkEvents {
  /**
   * Another stream took the audio focus (`true`) or gave it back (`false`).
   * Android delivers the same thing through `AudioManager.OnAudioFocusChangeListener`.
   */
  focus(begin: boolean): void;

  /**
   * The output device the stream was playing through went away — a headset was
   * unplugged. Android calls this `ACTION_AUDIO_BECOMING_NOISY` and the original
   * pauses rather than moving the music to the speaker.
   */
  deviceLost(): void;
}

/**
 * Drives one `AVPlayer` from the published `PlayState`.
 *
 * `sync` is called from the machine's publish edge, so it sees exactly the
 * sequence a `StateFlow` collector would: every command, in order.
 */
export class AudioSink {
  private readonly context: common.UIAbilityContext;
  private readonly resolver: SourceResolver;
  private readonly log: SinkLog;
  private readonly clock: SinkClock;
  private readonly onPosition: (ms: number) => void;
  private readonly events: SinkEvents;

  private player: media.AVPlayer | null = null;
  /** The file the current URI source was opened from; closed with the player. */
  private file: fileIo.File | null = null;
  /** The track currently prepared, or -1. */
  private loaded: number = -1;
  private appliedPlaying: boolean = false;
  private appliedSeek: number = -1;
  /** Bumped on every reset, so a late promise from an old file is dropped. */
  private epoch: number = 0;
  /** `Sound` output stage: replay-gain scalar + crossfade fade-in. */
  private soundGain: number = 1;
  private xfadeMs: number = 0;
  private fadeAt: number = -1;
  private fadeTimer: number = -1;

  /** The latest active EQ curve for the PCM path (null when EQ is off). */
  private eqCurve: EqCurve | null = null;

  /** `set_eq`: the curve the renderer/PCM stage should apply on the next buffer. */
  setEq(curve: EqCurve | null): void {
    this.eqCurve = curve;
  }

  eqCurveOf(): EqCurve | null {
    return this.eqCurve;
  }

  /** `Sound` block applied to the AVPlayer (see SoundOut.ets). */
  setSound(gain: number, xfadeMs: number): void {
    this.soundGain = Math.max(0, Math.min(1, gain));
    this.xfadeMs = Math.max(0, xfadeMs);
    this.applyVolume();
  }

  private applyVolume(): void {
    const p = this.player;
    if (p === null) {
      return;
    }
    const env = this.fadeAt >= 0 ? SoundOut.fadeInGain(Date.now() - this.fadeAt, this.xfadeMs) : 1;
    const v = Math.max(0, Math.min(1, this.soundGain * env));
    try {
      p.setVolume(v);
    } catch (e) {
      this.log.log('audio: setVolume failed');
    }
  }

  private stopFade(): void {
    if (this.fadeTimer !== -1) {
      clearInterval(this.fadeTimer);
      this.fadeTimer = -1;
    }
    this.fadeAt = -1;
  }

  /** Starts the crossfade fade-in of a freshly started track. */
  private startFade(): void {
    this.stopFade();
    if (this.xfadeMs <= 0) {
      this.applyVolume();
      return;
    }
    this.fadeAt = Date.now();
    this.applyVolume();
    this.fadeTimer = setInterval((): void => {
      this.applyVolume();
      if (this.fadeAt < 0 || Date.now() - this.fadeAt >= this.xfadeMs) {
        this.fadeAt = -1;
        this.stopFade();
        this.applyVolume();
      }
    }, 30);
  }

  constructor(context: common.UIAbilityContext, resolver: SourceResolver, log: SinkLog,
    clock: SinkClock, onPosition: (ms: number) => void, events: SinkEvents) {
    this.context = context;
    this.resolver = resolver;
    this.log = log;
    this.clock = clock;
    this.onPosition = onPosition;
    this.events = events;
  }

  /** The AVPlayer's own position, which is what the anchor should trust. */
  positionMs(): number {
    return this.player === null ? 0 : this.player.currentTime;
  }

  /** Applies one published state. */
  sync(s: PlayState): void {
    const id = s.track !== null ? s.track : s.service;
    if (id === null || s.queueSize === 0) {
      this.unload();
      return;
    }
    if (id !== this.loaded) {
      this.load(id, s);
      return;
    }
    this.applyTransport(s);
  }

  /** Releases the player. Call from the ability's `onDestroy`. */
  release(): void {
    this.unload();
  }

  // ------------------------------------------------------------- internals

  private applyTransport(s: PlayState): void {
    const p = this.player;
    if (p === null) {
      return;
    }
    if (p.state !== 'prepared' && p.state !== 'playing' && p.state !== 'paused'
      && p.state !== 'completed') {
      return;
    }
    if (s.playing !== this.appliedPlaying) {
      this.appliedPlaying = s.playing;
      if (s.playing) {
        p.play().catch((e: BusinessError) => this.log.log(`audio: play ${e.code}`));
      } else {
        p.pause().catch((e: BusinessError) => this.log.log(`audio: pause ${e.code}`));
      }
    }
    // A seek is recognised by the anchor jumping away from where the decoder
    // actually is: anything more than a second apart is a seek, not drift.
    const at = s.anchor.ms(this.clock.now());
    const real = p.currentTime;
    if (Math.abs(at - real) > SEEK_SLACK_MS && at !== this.appliedSeek) {
      this.appliedSeek = at;
      p.seek(at, media.SeekMode.SEEK_CLOSEST);
    }
  }

  private load(id: number, s: PlayState): void {
    const src = this.resolver.source(id);
    if (src === null) {
      this.log.log(`audio: no file for ${id}`);
      return;
    }
    const epoch = ++this.epoch;
    this.loaded = id;
    this.appliedPlaying = false;
    this.appliedSeek = -1;
    this.reset().then(() => {
      if (epoch !== this.epoch) {
        return null;
      }
      return src.uri.length > 0 ? this.openUri(src.uri) : this.openRaw(src.name);
    }).then((src0: FdSource | null) => {
      if (src0 === null || epoch !== this.epoch) {
        return null;
      }
      return media.createAVPlayer().then((p: media.AVPlayer) => {
        if (epoch !== this.epoch) {
          p.release();
          return null;
        }
        this.player = p;
        p.on('timeUpdate', (t: number) => this.onPosition(t));
        p.on('error', (e: BusinessError) => {
          this.log.log(`audio: error ${e.code} ${e.message}`);
        });
        p.on('stateChange', (state: string) => {
          if (state === 'completed') {
            // The machine's own end-of-track timer advances the queue; the
            // decoder reaching the end first is normal and needs no action.
            this.log.log('audio: completed');
          }
        });
        // The platform takes the sound away without telling the machine: a call,
        // another app, or a headset pulled out. Report both, so the owner can
        // pause instead of showing a running clock over silence.
        p.on('audioInterrupt', (e: audio.InterruptEvent) => {
          const begin = e.eventType === audio.InterruptType.INTERRUPT_TYPE_BEGIN;
          this.log.log(`audio: interrupt ${begin ? 'begin' : 'end'}`);
          this.events.focus(begin);
        });
        p.on('audioOutputDeviceChangeWithInfo', (info: audio.AudioStreamDeviceChangeInfo) => {
          if (info.changeReason === audio.AudioStreamDeviceChangeReason.REASON_OLD_DEVICE_UNAVAILABLE) {
            this.log.log('audio: output device lost');
            this.events.deviceLost();
          }
        });
        const desc: media.AVFileDescriptor = {
          fd: src0.fd, offset: src0.offset, length: src0.length,
        };
        return this.prepareWith(p, desc);
      });
    }).then((p: media.AVPlayer | null) => {
      if (p === null || epoch !== this.epoch) {
        return;
      }
      this.log.log(`audio: prepared ${id}`);
      const at = s.anchor.ms(this.clock.now());
      if (at > 0) {
        p.seek(at, media.SeekMode.SEEK_CLOSEST);
        this.appliedSeek = at;
      }
      if (s.playing) {
        this.appliedPlaying = true;
        this.startFade();
        p.play().catch((e: BusinessError) => this.log.log(`audio: play ${e.code}`));
      } else {
        this.applyVolume();
      }
    }).catch((e: BusinessError) => {
      this.log.log(`audio: load ${id} ${e.code} ${e.message}`);
      if (epoch === this.epoch) {
        this.loaded = -1;
      }
    });
  }

  /**
   * `prepareWith`: hand the source over and prepare, once the player took it.
   *
   * `prepare()` answers "the current state is idle" when the source has not been
   * applied yet, so the state change to `initialized` is what this waits for; a
   * source that never lands fails the load instead of hanging it.
   */
  private prepareWith(p: media.AVPlayer, desc: media.AVFileDescriptor): Promise<media.AVPlayer> {
    return new Promise<media.AVPlayer>((resolve: (v: media.AVPlayer) => void,
      reject: (e: Error) => void): void => {
      let done: boolean = false;
      let timer: number = -1;
      const onState = (state: string): void => {
        if (state === 'initialized') {
          finish(true);
        }
      };
      const finish = (ok: boolean): void => {
        if (done) {
          return;
        }
        done = true;
        if (timer >= 0) {
          clearTimeout(timer);
        }
        p.off('stateChange', onState);
        if (!ok) {
          reject(new Error('source not initialized'));
          return;
        }
        p.prepare().then((): void => resolve(p)).catch((e: BusinessError): void => {
          reject(new Error(`prepare ${e.code} ${e.message}`));
        });
      };
      p.on('stateChange', onState);
      p.fdSrc = desc;
      if (p.state === 'initialized') {
        finish(true);
        return;
      }
      timer = setTimeout((): void => finish(false), SOURCE_TIMEOUT_MS);
    });
  }

  /**
   * `openUri`: the descriptor of an imported file.
   *
   * The URI is what the picker and the index carry, and it is opened here the
   * same way `Meta.readTags` opens it: `fdSrc` needs a descriptor, and the fd
   * has to stay open for as long as the decoder reads from it, so the file is
   * kept and closed together with the player.
   */
  private openUri(uri: string): Promise<FdSource | null> {
    try {
      const f: fileIo.File = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
      const size: number = fileIo.statSync(f.fd).size;
      this.file = f;
      return Promise.resolve(new FdSource(f.fd, 0, size));
    } catch (e) {
      this.log.log(`audio: open failed ${uri}`);
      return Promise.resolve(null);
    }
  }

  /** `openRaw`: the descriptor of a bundled `rawfile`. */
  private openRaw(name: string): Promise<FdSource | null> {
    return this.context.resourceManager.getRawFd(name).then((raw: resourceManager.RawFileDescriptor) => {
      return new FdSource(raw.fd, raw.offset, raw.length);
    }).catch((e: BusinessError) => {
      this.log.log(`audio: rawfile failed ${name} ${e.code}`);
      return null;
    });
  }

  private reset(): Promise<void> {
    this.stopFade();
    const p = this.player;
    this.player = null;
    const f = this.file;
    this.file = null;
    const close = (): void => {
      if (f !== null) {
        try {
          fileIo.closeSync(f);
        } catch (e) {
          this.log.log('audio: close fd failed');
        }
      }
    };
    if (p === null) {
      close();
      return Promise.resolve();
    }
    return p.release().catch((e: BusinessError) => {
      this.log.log(`audio: release ${e.code}`);
    }).then(() => {
      close();
    });
  }

  private unload(): void {
    if (this.loaded === -1 && this.player === null) {
      return;
    }
    this.epoch++;
    this.loaded = -1;
    this.appliedPlaying = false;
    this.appliedSeek = -1;
    this.reset();
  }
}

/**
 * Resolves tracks out of the app's own `rawfile` folder.
 *
 * A real library would read the media database; the port's library is the
 * `rawfile` set shipped in the HAP, so a track's "path" is its resource name.
 */
export class RawfileResolver implements SourceResolver {
  private readonly names: Map<number, string>;

  constructor(names: Map<number, string>) {
    this.names = names;
  }

  source(id: number): TrackSource | null {
    const name = this.names.get(id);
    return name === undefined ? null : new TrackSource(id, name);
  }
}

/** `System.nanoTime()`, as the `Anchor` is written against. */
export class DateClock implements SinkClock {
  now(): number {
    return Date.now() * NANOS;
  }
}
