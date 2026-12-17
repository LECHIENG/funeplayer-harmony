// The output stage of the `Sound` block (kit/api/engine/Sound.kt + the DSP in
// engine/android/core.cpp and engine/funeos/player/audio/src/{width,xfeed,tube}.cpp).
//
// Two layers:
//  * `SoundOut` — what the AVPlayer backend can honour without PCM access:
//    replay gain + preamp as a scalar volume, and the crossfade fade envelope.
//  * `PcmChain` — the sample-domain chain (gain, balance, stereo width, crossfeed,
//    tube drive) ported for the PCM path (RendererSink / WS2).
//
// Original scales: gains are centi-dB (2000 = 20 dB); this port keeps dB floats.

import { Crossfeed, EqCurve, EqFilterType, ReplayGain, Sound, Tube } from '../api/Engine';

/** What the engine knows about a track's ReplayGain tags (`fd::LibTrack`). */
export interface TrackGain {
  trackDb: number | null;
  albumDb: number | null;
  /** `fd::LibTrack.depth`: 1 = mono, no gain applied. */
  depth: number;
}

export class SoundOut {
  /** Balance step in dB (`Tok.settings_balanceStep` = 0.5). */
  static readonly BALANCE_STEP_DB: number = 0.5;

  /** `replay_gain` (core.cpp:95): dB gain from the selected tag + preamp. */
  static replayGainDb(s: Sound, t: TrackGain): number {
    if (s.replayGain === ReplayGain.Off || t.depth === 1) {
      return 0;
    }
    const album = s.replayGain === ReplayGain.Album && t.albumDb !== null
      ? t.albumDb : (t.trackDb !== null ? null : t.albumDb);
    let g: number | null;
    if (album !== null) {
      g = s.replayGain === ReplayGain.Album ? t.albumDb : (t.trackDb !== null ? t.trackDb : t.albumDb);
    } else {
      g = s.replayGain === ReplayGain.Album ? (t.albumDb !== null ? t.albumDb : t.trackDb) : t.trackDb;
    }
    if (g === null) {
      return 0;
    }
    return g + s.preampDb;
  }

  /** Linear gain for a dB figure, clamped to the AVPlayer's 0..1 window. */
  static dbToGain(db: number): number {
    return Math.min(1, Math.max(0, Math.pow(10, db / 20)));
  }

  /**
   * Scalar gain handed to AVPlayer: replay gain + preamp. The master level is
   * the system media stream (`Index.volWrite`), so it is not repeated here.
   */
  static avGain(s: Sound, t: TrackGain | null): number {
    if (t === null) {
      return 1;
    }
    return SoundOut.dbToGain(SoundOut.replayGainDb(s, t));
  }

  /** `crossfade`: fade-in of the incoming track over `xfadeMs`. */
  static fadeInGain(elapsedMs: number, xfadeMs: number): number {
    if (xfadeMs <= 0) {
      return 1;
    }
    const x = Math.max(0, Math.min(1, elapsedMs / xfadeMs));
    return x;
  }

  /** `balance` in half-dB steps: the far side is attenuated (`primary_.set_balance`). */
  static balanceLeftDb(balance: number): number {
    return -Math.max(0, balance) * SoundOut.BALANCE_STEP_DB;
  }

  static balanceRightDb(balance: number): number {
    return -Math.max(0, -balance) * SoundOut.BALANCE_STEP_DB;
  }
}

/** Time-domain state of the PCM effects (width / crossfeed / tube). */
class PcmState {
  lo0: number = 0;
  lo1: number = 0;
  hi0: number = 0;
  hi1: number = 0;
  in0: number = 0;
  in1: number = 0;
  tubeL: number = 0;
  tubeR: number = 0;
}

/**
 * Sample-domain chain, mirroring the original order: gain (replay gain + preamp
 * + balance), stereo width (`width.cpp`), crossfeed (`xfeed.cpp`), tube drive
 * (`tube.cpp`). Works on interleaved stereo float samples in -1..1.
 */
export class PcmChain {
  private readonly st: PcmState = new PcmState();
  private gainL: number = 1;
  private gainR: number = 1;
  /** Width coefficients: l' = (a*l + b*r)/F, r' = (b*l + a*r)/F. */
  private wa: number = 1;
  private wb: number = 0;
  /** Crossfeed biquad-ish preset coefficients, 0 = off. */
  private xfOn: boolean = false;
  private loA0: number = 0;
  private loB1: number = 0;
  private hiA0: number = 0;
  private hiA1: number = 0;
  private hiB1: number = 0;
  private tubeDrive: number = 0;
  private widthMode: boolean = false;
  private channels: number = 2;
  private readonly eq: EqDsp = new EqDsp();

  /** The EQ curve for this chain (null when EQ is off); takes effect immediately. */
  setEq(curve: EqCurve | null, rate: number): void {
    this.eq.setCurve(curve, rate);
  }

  configure(s: Sound, gainDb: number, rate: number): void {
    const balL = SoundOut.dbToGain(gainDb + SoundOut.balanceLeftDb(s.balance));
    const balR = SoundOut.dbToGain(gainDb + SoundOut.balanceRightDb(s.balance));
    this.gainL = balL;
    this.gainR = balR;

    // width.cpp: width_coef(percent); WIDTH_OFF = 100 is identity.
    let pct = s.width;
    if (pct < 0 || pct > 200) {
      pct = 100;
    }
    const widthOff = 100;
    const den = pct > widthOff ? 2 * pct : 2 * widthOff;
    this.wa = (widthOff + pct) / den;
    this.wb = (widthOff - pct) / den;
    this.widthMode = pct !== widthOff;

    // xfeed.cpp: kXfeedPreset = {700 Hz, 4.5 dB}, {700, 6.0}, {650, 9.5}.
    this.xfOn = s.crossfeed !== Crossfeed.Off && s.crossfeed <= Crossfeed.JanMeier && rate > 0;
    if (this.xfOn) {
      const fc = s.crossfeed === Crossfeed.JanMeier ? 650 : 700;
      const level = s.crossfeed === Crossfeed.Default ? 4.5
        : (s.crossfeed === Crossfeed.ChuMoy ? 6.0 : 9.5);
      const gbLo = level * -5.0 / 6.0 - 3.0;
      const gbHi = level / 6.0 - 3.0;
      const gLo = Math.pow(10, gbLo / 20);
      const gHi = 1.0 - Math.pow(10, gbHi / 20);
      const fcHi = fc * Math.pow(2.0, (gbLo - 20.0 * Math.log10(gHi)) / 12.0);
      const gain = 1.0 / (1.0 - gHi + gLo);
      const xl = Math.exp(-2 * Math.PI * fc / rate);
      const xh = Math.exp(-2 * Math.PI * fcHi / rate);
      const loB1 = xl;
      const hiB1 = xh;
      const hiA0 = gain * (1 - gHi * (1 - xh));
      const dl = 1 - loB1;
      const dh = 1 - hiB1;
      const loA0 = gain * gLo * dl;
      this.loB1 = loB1;
      this.hiB1 = hiB1;
      this.hiA0 = hiA0;
      this.loA0 = loA0;
      this.hiA1 = (1.0 - loA0 / dl) * dh - hiA0;
    }

    // tube.cpp: Off/Low/Mid/High drive amounts (tanh soft-clip approximation).
    this.tubeDrive = s.tube === Tube.Off ? 0
      : (s.tube === Tube.Low ? 1.5 : (s.tube === Tube.Mid ? 2.5 : 4.0));

    this.channels = Math.min(Math.max(this.channels, 1), 2);
  }

  /** Processes `frames` interleaved samples in place. */
  process(buf: Float32Array, frames: number, channels: number): void {
    if (this.eq.active()) {
      this.eq.processFloat(buf, frames, channels);
    }
    if (channels < 2) {
      for (let i = 0; i < frames; i++) {
        buf[i] = buf[i] * this.gainL;
      }
      return;
    }
    for (let i = 0; i < frames; i++) {
      const o = i * 2;
      let l = buf[o] * this.gainL;
      let r = buf[o + 1] * this.gainR;
      if (this.widthMode) {
        const nl = this.wa * l + this.wb * r;
        const nr = this.wb * l + this.wa * r;
        l = nl;
        r = nr;
      }
      if (this.xfOn) {
        const lo0 = this.loA0 * l + this.loB1 * this.st.lo0;
        const lo1 = this.loA0 * r + this.loB1 * this.st.lo1;
        const hi0 = this.hiA0 * l + this.hiA1 * this.st.in0 + this.hiB1 * this.st.hi0;
        const hi1 = this.hiA0 * r + this.hiA1 * this.st.in1 + this.hiB1 * this.st.hi1;
        this.st.lo0 = lo0;
        this.st.lo1 = lo1;
        this.st.hi0 = hi0;
        this.st.hi1 = hi1;
        this.st.in0 = l;
        this.st.in1 = r;
        l = hi0 + lo1;
        r = hi1 + lo0;
      }
      if (this.tubeDrive > 0) {
        const d = this.tubeDrive;
        l = Math.tanh(l * d) / d;
        r = Math.tanh(r * d) / d;
      }
      buf[o] = Math.max(-1, Math.min(1, l));
      buf[o + 1] = Math.max(-1, Math.min(1, r));
    }
  }

  /**
   * Flat parameter block for the native renderer (`streamSetChain`):
   * [gainL, gainR, widthMode, wa, wb, xfOn, loA0, loB1, hiA0, hiA1, hiB1,
   *  tubeDrive, eqActive, preamp, bands, (b0,b1,b2,a1,a2)*bands].
   */
  exportNative(): Float64Array {
    const eq: Float64Array = this.eq.exportCoeffs();
    const bands: number = Math.floor((eq.length - 2) / 5);
    const out: Float64Array = new Float64Array(15 + bands * 5);
    out[0] = this.gainL;
    out[1] = this.gainR;
    out[2] = this.widthMode ? 1 : 0;
    out[3] = this.wa;
    out[4] = this.wb;
    out[5] = this.xfOn ? 1 : 0;
    out[6] = this.loA0;
    out[7] = this.loB1;
    out[8] = this.hiA0;
    out[9] = this.hiA1;
    out[10] = this.hiB1;
    out[11] = this.tubeDrive;
    out[12] = eq[1];
    out[13] = eq[0];
    out[14] = bands;
    for (let i = 0; i < bands * 5; i++) {
      out[15 + i] = eq[2 + i];
    }
    return out;
  }
}

/** One RBJ biquad section. */
class Biquad {
  b0: number = 1;
  b1: number = 0;
  b2: number = 0;
  a1: number = 0;
  a2: number = 0;
  z0L: number = 0;
  z1L: number = 0;
  z0R: number = 0;
  z1R: number = 0;

  setPeak(freq: number, gainDb: number, q: number, rate: number): void {
    const A = Math.pow(10, gainDb / 40);
    const w0 = 2 * Math.PI * Math.min(freq, rate * 0.49) / rate;
    const cs = Math.cos(w0);
    const alpha = Math.sin(w0) / (2 * Math.max(q, 0.05));
    const a0 = 1 + alpha / A;
    this.b0 = (1 + alpha * A) / a0;
    this.b1 = (-2 * cs) / a0;
    this.b2 = (1 - alpha * A) / a0;
    this.a1 = (-2 * cs) / a0;
    this.a2 = (1 - alpha / A) / a0;
  }

  setShelf(freq: number, gainDb: number, low: boolean, rate: number): void {
    const A = Math.pow(10, gainDb / 40);
    const w0 = 2 * Math.PI * Math.min(freq, rate * 0.49) / rate;
    const cs = Math.cos(w0);
    const sn = Math.sin(w0);
    const alpha = sn / 2 * Math.sqrt(2);
    const beta = 2 * Math.sqrt(A) * alpha;
    let a0: number;
    if (low) {
      a0 = (A + 1) + (A - 1) * cs + beta;
      this.b0 = A * ((A + 1) - (A - 1) * cs + beta) / a0;
      this.b1 = 2 * A * ((A - 1) - (A + 1) * cs) / a0;
      this.b2 = A * ((A + 1) - (A - 1) * cs - beta) / a0;
      this.a1 = -2 * ((A - 1) + (A + 1) * cs) / a0;
      this.a2 = ((A + 1) + (A - 1) * cs - beta) / a0;
    } else {
      a0 = (A + 1) - (A - 1) * cs + beta;
      this.b0 = A * ((A + 1) + (A - 1) * cs + beta) / a0;
      this.b1 = -2 * A * ((A - 1) + (A + 1) * cs) / a0;
      this.b2 = A * ((A + 1) + (A - 1) * cs - beta) / a0;
      this.a1 = 2 * ((A - 1) - (A + 1) * cs) / a0;
      this.a2 = ((A + 1) - (A - 1) * cs - beta) / a0;
    }
  }

  reset(): void {
    this.z0L = 0;
    this.z1L = 0;
    this.z0R = 0;
    this.z1R = 0;
  }

  left(x: number): number {
    const y = this.b0 * x + this.z0L;
    this.z0L = this.b1 * x - this.a1 * y + this.z1L;
    this.z1L = this.b2 * x - this.a2 * y;
    return y;
  }

  right(x: number): number {
    const y = this.b0 * x + this.z0R;
    this.z0R = this.b1 * x - this.a1 * y + this.z1R;
    this.z1R = this.b2 * x - this.a2 * y;
    return y;
  }
}

/**
 * The EQ stage of the PCM pipeline: preamp followed by one RBJ biquad per
 * active band, per channel. Coefficients are recomputed whenever the curve or
 * the sample rate changes, so an EQ edit in the settings page reaches the
 * very next renderer buffer.
 */
export class EqDsp {
  private bands: Biquad[] = [];
  private preamp: number = 1;
  private enabled: boolean = false;
  private curve: EqCurve | null = null;
  private rate: number = 0;

  /** `setCurve(curve, rate)`: null or an all-off curve bypasses the stage. */
  setCurve(curve: EqCurve | null, rate: number): void {
    this.rate = rate;
    this.curve = curve;
    this.rebuild();
  }

  setRate(rate: number): void {
    if (rate !== this.rate) {
      this.rate = rate;
      this.rebuild();
    }
  }

  private rebuild(): void {
    const c = this.curve;
    if (c === null || this.rate <= 0) {
      this.enabled = false;
      this.bands = [];
      return;
    }
    const list: Biquad[] = [];
    for (let i = 0; i < c.filters.length; i++) {
      const f = c.filters[i];
      if (f.type === EqFilterType.Off) {
        continue;
      }
      const b = new Biquad();
      const freq = f.milliHz / 1000;
      const gainDb = f.gain10 / 10;
      if (f.type === EqFilterType.Peak) {
        b.setPeak(freq, gainDb, f.q100 / 100, this.rate);
      } else {
        b.setShelf(freq, gainDb, f.type === EqFilterType.LowShelf, this.rate);
      }
      list.push(b);
    }
    this.bands = list;
    this.preamp = Math.pow(10, c.preamp10 / 10 / 20);
    this.enabled = list.length > 0 || c.preamp10 !== 0;
  }

  active(): boolean {
    return this.enabled;
  }

  /** [preamp, active ? 1 : 0, (b0, b1, b2, a1, a2) per band] for the native chain. */
  exportCoeffs(): Float64Array {
    const n: number = this.enabled ? this.bands.length : 0;
    const out: Float64Array = new Float64Array(2 + n * 5);
    out[0] = this.preamp;
    out[1] = this.enabled ? 1 : 0;
    for (let i = 0; i < n; i++) {
      const b = this.bands[i];
      out[2 + i * 5] = b.b0;
      out[3 + i * 5] = b.b1;
      out[4 + i * 5] = b.b2;
      out[5 + i * 5] = b.a1;
      out[6 + i * 5] = b.a2;
    }
    return out;
  }

  /** Apply the curve to an already-converted float block, in place. */
  processFloat(buf: Float32Array, frames: number, channels: number): void {
    if (!this.enabled) {
      return;
    }
    const p = this.preamp;
    const n = this.bands.length;
    for (let i = 0; i < frames; i++) {
      if (channels >= 2) {
        let l = buf[i * channels] * p;
        let r = buf[i * channels + 1] * p;
        for (let b = 0; b < n; b++) {
          l = this.bands[b].left(l);
          r = this.bands[b].right(r);
        }
        buf[i * channels] = Math.max(-1, Math.min(1, l));
        buf[i * channels + 1] = Math.max(-1, Math.min(1, r));
      } else {
        let l = buf[i] * p;
        for (let b = 0; b < n; b++) {
          l = this.bands[b].left(l);
        }
        buf[i] = Math.max(-1, Math.min(1, l));
      }
    }
  }

  /**
   * Apply the curve to an interleaved S16LE or F32LE buffer in place.
   * `sampleFormat` matches `audio.AudioSampleFormat` (S16LE = 1, F32LE = 4).
   */
  processPcm(buffer: ArrayBuffer, sampleFormat: number, rate: number, channels: number): void {
    this.setRate(rate);
    if (!this.enabled || channels < 1) {
      return;
    }
    if (sampleFormat === 1) {
      const view = new DataView(buffer);
      const frames = Math.trunc(buffer.byteLength / (2 * channels));
      const p = this.preamp;
      const n = this.bands.length;
      for (let i = 0; i < frames; i++) {
        const o = i * channels * 2;
        let l = view.getInt16(o, true) / 32768 * p;
        let r = channels >= 2 ? view.getInt16(o + 2, true) / 32768 * p : 0;
        for (let b = 0; b < n; b++) {
          l = this.bands[b].left(l);
          if (channels >= 2) {
            r = this.bands[b].right(r);
          }
        }
        view.setInt16(o, Math.round(Math.max(-1, Math.min(1, l)) * 32767), true);
        if (channels >= 2) {
          view.setInt16(o + 2, Math.round(Math.max(-1, Math.min(1, r)) * 32767), true);
        }
      }
    } else if (sampleFormat === 4) {
      const f = new Float32Array(buffer);
      this.processFloat(f, Math.trunc(f.length / channels), channels);
    }
  }
}

