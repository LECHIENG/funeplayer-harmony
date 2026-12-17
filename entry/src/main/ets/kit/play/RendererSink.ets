// PCM output boundary for the custom audio pipeline.
// This class owns AudioRenderer lifecycle only; decoding, buffering and DSP
// remain upstream so no unbounded work is performed in writeData callbacks.
import { audio } from '@kit.AudioKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { EqCurve } from '../api/Engine';
import { EqDsp } from './SoundOut';

export interface PcmFormat {
  rate: number;
  channels: number;
  sampleFormat: audio.AudioSampleFormat;
}

export interface RendererSinkObserver {
  onError(stage: string, error: BusinessError): void;
  onWrite(data: ArrayBuffer): void;
}

export class RendererSink {
  private static readonly MAX_QUEUED_BUFFERS: number = 12;
  private renderer: audio.AudioRenderer | null = null;
  private observer: RendererSinkObserver;
  private generation: number = 0;
  private pcmQueue: Uint8Array[] = [];
  private queuedBytes: number = 0;
  private renderedPcmFrames: number = 0;
  private format: PcmFormat | null = null;
  private anchorPtsMs: number = 0;
  /// The engine's EQ stage (M17-2): applied to every buffer before it is queued.
  private readonly eq: EqDsp = new EqDsp();

  constructor(observer: RendererSinkObserver) {
    this.observer = observer;
  }

  /** `set_eq`: the active curve, null when EQ is off. Takes effect on the next buffer. */
  setEq(curve: EqCurve | null): void {
    const format: PcmFormat | null = this.format;
    this.eq.setCurve(curve, format === null ? 0 : format.rate);
  }

  configure(format: PcmFormat): Promise<void> {
    const generation: number = ++this.generation;
    return this.releaseCurrent().then(() => {
      this.format = format;
      this.eq.setRate(format.rate);
      this.pcmQueue = [];
      this.queuedBytes = 0;
      this.renderedPcmFrames = 0;
      this.anchorPtsMs = 0;
      const options: audio.AudioRendererOptions = {
        streamInfo: {
          samplingRate: format.rate,
          channels: format.channels === 1 ? audio.AudioChannel.CHANNEL_1 : audio.AudioChannel.CHANNEL_2,
          sampleFormat: format.sampleFormat,
          encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW,
        },
        rendererInfo: {
          usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
          rendererFlags: 0,
        },
      };
      return audio.createAudioRenderer(options).then((renderer: audio.AudioRenderer) => {
        if (generation !== this.generation) {
          renderer.release();
          return;
        }
        this.renderer = renderer;
        renderer.on('writeData', (data: ArrayBuffer): void => {
          if (generation === this.generation) {
            this.fillOutput(data);
          }
        });
      });
    }).catch((e: BusinessError) => {
      this.observer.onError('configure', e);
      throw new Error(`${e.code} ${e.message}`);
    });
  }

  start(): Promise<void> {
    const renderer: audio.AudioRenderer | null = this.renderer;
    if (renderer === null) {
      return Promise.reject(new Error('RendererSink is not configured'));
    }
    return renderer.start().catch((e: BusinessError) => {
      this.observer.onError('start', e);
      throw new Error(`${e.code} ${e.message}`);
    });
  }

  pause(): Promise<void> {
    const renderer: audio.AudioRenderer | null = this.renderer;
    if (renderer === null) {
      return Promise.resolve();
    }
    return renderer.pause().catch((e: BusinessError) => {
      this.observer.onError('pause', e);
      throw new Error(`${e.code} ${e.message}`);
    });
  }

  stop(): Promise<void> {
    const renderer: audio.AudioRenderer | null = this.renderer;
    if (renderer === null) {
      return Promise.resolve();
    }
    return renderer.stop().catch((e: BusinessError) => {
      this.observer.onError('stop', e);
      throw new Error(`${e.code} ${e.message}`);
    });
  }

  flush(): Promise<void> {
    // AudioRenderer exposes no PCM queue flush operation. Stop/start is the
    // platform-supported reset boundary; caller must refill after restart.
    const renderer: audio.AudioRenderer | null = this.renderer;
    this.clear();
    if (renderer === null) {
      return Promise.resolve();
    }
    return renderer.stop().then(() => renderer.start()).catch((e: BusinessError) => {
      this.observer.onError('flush', e);
      throw new Error(`${e.code} ${e.message}`);
    });
  }

  /** Drops queued PCM and the rendered position anchor without touching the renderer. */
  clear(): void {
    this.pcmQueue = [];
    this.queuedBytes = 0;
    this.renderedPcmFrames = 0;
    this.anchorPtsMs = 0;
  }

  audioTime(): Promise<number> {
    const renderer: audio.AudioRenderer | null = this.renderer;
    return renderer === null ? Promise.resolve(0) : renderer.getAudioTime();
  }

  /** Queue decoded PCM for playback. Full buffers are dropped to keep latency bounded. */
  write(pcm: ArrayBuffer, ptsMs: number): boolean {
    const format: PcmFormat | null = this.format;
    if (format === null || pcm.byteLength === 0) {
      return false;
    }
    const bytesPerSample: number = format.sampleFormat === audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE ? 2 : 4;
    const frameBytes: number = bytesPerSample * format.channels;
    if (pcm.byteLength % frameBytes !== 0 || this.pcmQueue.length >= RendererSink.MAX_QUEUED_BUFFERS) {
      return false;
    }
    const out: ArrayBuffer = new ArrayBuffer(pcm.byteLength);
    new Uint8Array(out).set(new Uint8Array(pcm));
    // The EQ runs over the raw PCM before it joins the renderer queue.
    this.eq.processPcm(out, format.sampleFormat as number, format.rate, format.channels);
    const copy: Uint8Array = new Uint8Array(out);
    this.pcmQueue.push(copy);
    this.queuedBytes += copy.byteLength;
    if (this.pcmQueue.length === 1 && this.renderedPcmFrames === 0) {
      this.anchorPtsMs = ptsMs;
    }
    return true;
  }

  /** Current rendered position derived from the first PCM PTS and consumed frames. */
  positionMs(): number {
    const format: PcmFormat | null = this.format;
    return format === null || format.rate <= 0 ? this.anchorPtsMs :
      this.anchorPtsMs + this.renderedPcmFrames * 1000 / format.rate;
  }

  queuedPcmBytes(): number {
    return this.queuedBytes;
  }

  private fillOutput(data: ArrayBuffer): void {
    const dst: Uint8Array = new Uint8Array(data);
    let offset: number = 0;
    while (offset < dst.byteLength && this.pcmQueue.length > 0) {
      const head: Uint8Array = this.pcmQueue[0];
      const count: number = Math.min(dst.byteLength - offset, head.byteLength);
      dst.set(head.subarray(0, count), offset);
      offset += count;
      this.queuedBytes -= count;
      if (count === head.byteLength) {
        this.pcmQueue.shift();
      } else {
        this.pcmQueue[0] = head.slice(count);
      }
    }
    if (offset === 0) {
      // Diagnostic producer hook; production decoders should keep the queue fed.
      this.observer.onWrite(data);
    } else if (offset < dst.byteLength) {
      dst.fill(0, offset);
    }
    const format: PcmFormat | null = this.format;
    if (format !== null && offset > 0) {
      const bps: number = format.sampleFormat === audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE ? 2 : 4;
      this.renderedPcmFrames += Math.floor(offset / (bps * format.channels));
    }
  }

  release(): Promise<void> {
    this.generation++;
    return this.releaseCurrent();
  }

  private releaseCurrent(): Promise<void> {
    const renderer: audio.AudioRenderer | null = this.renderer;
    this.renderer = null;
    this.pcmQueue = [];
    this.queuedBytes = 0;
    if (renderer === null) {
      return Promise.resolve();
    }
    return renderer.release().catch((e: BusinessError) => {
      this.observer.onError('release', e);
    });
  }
}
