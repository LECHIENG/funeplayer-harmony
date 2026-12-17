// Product audio sink: a thin controller over the native pipeline in
// `libaudioprobe.so` — one C++ decode thread fills a PCM ring and a native
// `OH_AudioRenderer` write callback pulls from it, runs the chain
// (EQ -> gain/balance -> width -> crossfeed -> tube -> fade) and fills the
// device buffer on the audio thread. Nothing time-critical runs on the JS main
// thread: frame jank cannot stall playback. This class only mirrors the
// transport state (play/pause/seek/track), pushes chain parameters and
// publishes the native position.

import { fileIo } from '@kit.CoreFileKit';
import audioprobe, { StreamInfo } from 'libaudioprobe.so';
import { PlayState } from './Engine';
import { EqCurve, Sound } from '../api/Engine';
import { PcmChain } from './SoundOut';
import { SinkClock, SinkEvents, SinkLog, SourceResolver } from './Audio';

/** How far the decoder may sit from the anchor before it counts as a seek. */
const SEEK_SLACK_MS = 1000;

export class PcmSink {
  private readonly resolver: SourceResolver;
  private readonly log: SinkLog;
  private readonly clock: SinkClock;
  private readonly onPosition: (ms: number) => void;
  private readonly events: SinkEvents;

  private handle: number = 0;
  private file: fileIo.File | null = null;
  private epoch: number = 0;
  private loaded: number = -1;
  private appliedPlaying: boolean = false;
  private appliedSeek: number = -1;
  private rate: number = 44100;
  private posTimer: number = -1;

  private sound: Sound | null = null;
  private eq: EqCurve | null = null;
  private readonly chain: PcmChain = new PcmChain();

  constructor(resolver: SourceResolver, log: SinkLog, clock: SinkClock,
    onPosition: (ms: number) => void, events: SinkEvents) {
    this.resolver = resolver;
    this.log = log;
    this.clock = clock;
    this.onPosition = onPosition;
    this.events = events;
  }

  /** `Sound` block from settings: gain/balance/width/crossfeed/tube + crossfade. */
  setSound(s: Sound): void {
    this.sound = s;
    this.pushChain();
  }

  /** `set_eq`: the active curve, null when EQ is off. Takes effect on the next buffer. */
  setEq(curve: EqCurve | null): void {
    this.eq = curve;
    this.pushChain();
  }

  positionMs(): number {
    return this.handle !== 0 ? audioprobe.streamPosition(this.handle) : 0;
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

  release(): void {
    this.unload();
  }

  // ------------------------------------------------------------- internals

  private pushChain(): void {
    if (this.handle === 0 || this.sound === null) {
      return;
    }
    this.chain.configure(this.sound, 0, this.rate);
    this.chain.setEq(this.eq, this.rate);
    audioprobe.streamSetChain(this.handle, this.chain.exportNative());
  }

  private startPosTimer(): void {
    if (this.posTimer !== -1) {
      return;
    }
    this.posTimer = setInterval((): void => {
      if (this.handle !== 0) {
        this.onPosition(this.positionMs());
      }
    }, 250);
  }

  private stopPosTimer(): void {
    if (this.posTimer !== -1) {
      clearInterval(this.posTimer);
      this.posTimer = -1;
    }
  }

  private load(id: number, s: PlayState): void {
    const src = this.resolver.source(id);
    if (src === null || src.uri.length === 0) {
      this.log.log(`pcm: no file for ${id}`);
      return;
    }
    const epoch = ++this.epoch;
    this.loaded = id;
    this.appliedPlaying = false;
    this.appliedSeek = -1;
    this.teardown();
    try {
      const f: fileIo.File = fileIo.openSync(src.uri, fileIo.OpenMode.READ_ONLY);
      const size: number = fileIo.statSync(f.fd).size;
      this.file = f;
      const info: StreamInfo = audioprobe.openStream(f.fd, 0, size);
      if (!info.ok || info.handle <= 0) {
        this.log.log(`pcm: open failed ${id} ${info.error}`);
        this.closeFile();
        this.loaded = -1;
        return;
      }
      if (epoch !== this.epoch) {
        audioprobe.streamClose(info.handle);
        return;
      }
      this.handle = info.handle;
      this.rate = info.rate > 0 ? info.rate : 44100;
      this.pushChain();
      const at = s.anchor.ms(this.clock.now());
      if (at > 0) {
        this.doSeek(at);
        this.appliedSeek = at;
      }
      if (s.playing) {
        this.appliedPlaying = true;
        audioprobe.streamSetFade(this.handle, Math.max(0, this.sound !== null ? this.sound.crossfadeMs : 0));
        const rc: number = audioprobe.streamPlay(this.handle);
        if (rc !== 0) {
          this.log.log(`pcm: play rc=${rc}`);
        }
      }
      this.startPosTimer();
      this.log.log(`pcm: open ${id} rate=${this.rate} ch=${info.channels} `
        + `fmt=${info.sampleFormat} durMs=${Math.round(info.durationMs)} at=${Math.round(at)}`);
    } catch (e) {
      this.log.log(`pcm: open failed ${id}`);
      this.loaded = -1;
    }
  }

  private applyTransport(s: PlayState): void {
    if (this.handle === 0) {
      return;
    }
    // A seek is recognised by the anchor jumping away from where the renderer
    // actually is: anything more than a second apart is a seek, not drift.
    const at = s.anchor.ms(this.clock.now());
    if (Math.abs(at - this.positionMs()) > SEEK_SLACK_MS && at !== this.appliedSeek) {
      this.appliedSeek = at;
      this.doSeek(at);
    }
    if (s.playing !== this.appliedPlaying) {
      this.appliedPlaying = s.playing;
      if (s.playing) {
        audioprobe.streamSetFade(this.handle,
          Math.max(0, this.sound !== null ? this.sound.crossfadeMs : 0));
        const rc: number = audioprobe.streamPlay(this.handle);
        if (rc !== 0) {
          this.log.log(`pcm: play rc=${rc}`);
        }
      } else {
        const rc: number = audioprobe.streamPause(this.handle);
        if (rc !== 0) {
          this.log.log(`pcm: pause rc=${rc}`);
        }
      }
    }
  }

  private doSeek(ms: number): void {
    if (this.handle === 0) {
      return;
    }
    audioprobe.streamSeek(this.handle, ms);
  }

  private closeFile(): void {
    const f = this.file;
    this.file = null;
    if (f !== null) {
      try {
        fileIo.closeSync(f);
      } catch (e) {
        this.log.log('pcm: close fd failed');
      }
    }
  }

  private teardown(): void {
    this.stopPosTimer();
    if (this.handle !== 0) {
      try {
        audioprobe.streamClose(this.handle);
      } catch (e) {
        this.log.log('pcm: close stream failed');
      }
      this.handle = 0;
    }
    this.closeFile();
  }

  private unload(): void {
    if (this.loaded === -1 && this.handle === 0 && this.file === null) {
      return;
    }
    this.epoch++;
    this.loaded = -1;
    this.appliedPlaying = false;
    this.appliedSeek = -1;
    this.teardown();
  }
}