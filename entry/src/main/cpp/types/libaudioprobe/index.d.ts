export const probe: (fd: number, offset: number, length: number, maxMs: number) => string;
export class AudioProbeResult {
  stats: string;
  pcm: Uint8Array;
}
export const probeAsync: (fd: number, offset: number, length: number, maxMs: number) => Promise<AudioProbeResult>;

export class StreamInfo {
  ok: boolean;
  handle: number;
  rate: number;
  channels: number;
  sampleFormat: number;
  durationMs: number;
  error: string;
}
export const openStream: (fd: number, offset: number, length: number) => StreamInfo;
export const streamRead: (handle: number, maxBytes: number) => ArrayBuffer;
export const streamSeek: (handle: number, ms: number) => void;
export const streamInfo: (handle: number) => string;
export const streamClose: (handle: number) => void;
export const streamPlay: (handle: number) => number;
export const streamPause: (handle: number) => number;
export const streamStop: (handle: number) => number;
export const streamSetChain: (handle: number, params: Float64Array) => void;
export const streamSetFade: (handle: number, ms: number) => void;
export const streamPosition: (handle: number) => number;