// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/eq/EqText.kt
// (GPL-3.0-or-later) — the words and numbers an EQ page's rows print, and the
// grid and step arithmetic behind them.
//
// What this file is. `EqText.kt` is the EQ page's text: the frequency grid (61
// points from 20 Hz to 20 kHz, one sixth of an octave apart), the fixed-point
// printing and parsing of gains and Q, the range / end / step rules an edit
// follows. It has no drawing and no Compose in it.
//
// What is ported here, and what is not. Everything in the file: the constants,
// `sixth`, `gridPoints`, `preampMin` / `preampMax` / `gainMin` / `gainMax`,
// `qMin` / `qMax`, `eqGridMilliHz`, `eqGridOf`, `freshBand`, `gridNear`, `snap`,
// `fixedText`, `parseFixed`, `digitsOf`, `eqFreqText`, `eqCapText`, `eqGainText`,
// `eqQText`, `eqTypeText`, `eqBandText`, `eqEntryText`, `lo` / `hi`, `eqParse`,
// `eqRangeText`, `eqAtEnd`, `eqStepGain`, `eqStepQ`, `eqStepFreq`. Nothing is
// wired: the pane that prints these is a later slice.
//
// Fidelity notes.
//   * Kotlin's integer division truncates toward zero and its `Long` is a 64-bit
//     integer; the port's `number` is a double that holds every value here
//     exactly (the largest is `MILLI * MILLI * sixth[i] << 4`, about 1.9e12), so
//     every division below is `Math.trunc(a / b)` and every shift is a power of
//     two. `roundToLong` / `roundToInt` are `Math.round`, which rounds a half
//     toward positive infinity exactly as they do.
//   * `DSD_BASE shl l.dsd` is `32 * 2^(dsd & 31)`: Kotlin masks an `Int` shift's
//     count to five bits, and the port keeps that.
//   * `coerceIn(a, b)` has no ArkTS counterpart and is `Math.min(Math.max(v, a), b)`.
//   * `eqRangeText`'s local `fun num` is a local arrow function, because ArkTS has
//     no nested function declarations.
//   * The original's `internal` (visible across the kit module) is `export` here,
//     since an ArkTS file only offers file-private or exported; the constants and
//     `lo` / `hi` stay file-private, as they are private there.

import { Tok } from '../../../gen/Tok';
import { EqLevels } from '../../api/Engine';
import { EqBand, EqBandType, EqField } from './EqRows';

const TEN: number = 10;
const Q_DIGITS: number = 2;
const MILLI: number = 1000;
const HALF_MILLI: number = 500;
const KHZ: number = 1000;
const HZ_ROUND: number = 100;
const TENTH_KHZ: number = 100000;
const HALF_TENTH_KHZ: number = 50000;
const GAIN_SCALE: number = 10;
const Q_SCALE: number = 100;
const KHZ_POINT: number = 34;
const SIXTHS: number = 6;
const FX: number = 65536.0;
const OCTAVE: number = 2.0;
const FX_BITS: number = 16;
const Q_STEP: number = 10;
const COARSE_GAIN: number = 10;
const COARSE_POINTS: number = 6;
const COARSE_Q: number = 100;
const FRESH_Q: number = 140;
const PARSE_CAP: number = 40;
const DSD_BASE: number = 32;
const RATE_KHZ: number = 1000;
const RATE_TENTH: number = 100;

/** `ZERO` / `NINE` / `DOT` / `FIVE` / `PLUS` / `MINUS`: the character codes `parseFixed` reads. */
const ZERO: number = 48;
const NINE: number = 57;
const DOT: number = 46;
const FIVE: number = 53;
const PLUS: number = 43;
const MINUS: number = 45;

const SIXTH: number[] = [0, 1, 2, 3, 4, 5].map((i: number): number =>
  Math.round(FX * Math.pow(OCTAVE, i / SIXTHS)));

/** `gridPoints` (EqText.kt:36). */
export const GRID_POINTS: number = Math.trunc(Tok.eq_freqPoints);

/** `preampMin` (EqText.kt:38). */
export const PREAMP_MIN: number = Math.round(Tok.eq_preampMin * GAIN_SCALE);

/** `preampMax` (EqText.kt:40). */
export const PREAMP_MAX: number = Math.round(Tok.eq_preampMax * GAIN_SCALE);

/** `gainMin` (EqText.kt:42). */
export const GAIN_MIN: number = Math.round(Tok.eq_gainMin * GAIN_SCALE);

/** `gainMax` (EqText.kt:44). */
export const GAIN_MAX: number = Math.round(Tok.eq_gainMax * GAIN_SCALE);

/** `qMin` (EqText.kt:46). */
export const Q_MIN: number = Math.round(Tok.eq_qMin * Q_SCALE);

/** `qMax` (EqText.kt:48). */
export const Q_MAX: number = Math.round(Tok.eq_qMax * Q_SCALE);

/** `eqGridMilliHz` (EqText.kt:50-58): the grid point's frequency in milli-hertz. */
export function eqGridMilliHz(index: number): number {
  if (index <= 0) {
    return Math.round(Tok.eq_freqMin * MILLI);
  }
  if (index >= GRID_POINTS - 1) {
    return Math.round(Tok.eq_freqMax * MILLI);
  }
  const k = index - KHZ_POINT;
  const oct = k >= 0 ? Math.floor(k / SIXTHS) : -Math.floor((-k + SIXTHS - 1) / SIXTHS);
  let v = MILLI * MILLI * SIXTH[k - oct * SIXTHS];
  v = oct >= 0 ? v * Math.pow(2, oct) : Math.floor((v + Math.pow(2, -oct - 1)) / Math.pow(2, -oct));
  return Math.floor((v + Math.pow(2, FX_BITS - 1)) / Math.pow(2, FX_BITS));
}

/** `eqGridOf` (EqText.kt:60-63): the grid point at a frequency, or -1. */
export function eqGridOf(milliHz: number): number {
  for (let g = 0; g < GRID_POINTS; g++) {
    if (eqGridMilliHz(g) === milliHz) {
      return g;
    }
  }
  return -1;
}

/** `freshBand` (EqText.kt:65): the band an `add band` starts from. */
export const FRESH_BAND: EqBand = new EqBand(EqBandType.Peak, eqGridMilliHz(KHZ_POINT), KHZ_POINT, 0,
  FRESH_Q);

/** `gridNear` (EqText.kt:67-74): the nearest grid point strictly past a frequency. */
export function gridNear(milliHz: number, delta: number): number {
  if (delta > 0) {
    for (let g = 0; g < GRID_POINTS; g++) {
      if (eqGridMilliHz(g) > milliHz) {
        return g;
      }
    }
    return GRID_POINTS - 1;
  }
  for (let g = GRID_POINTS - 1; g >= 0; g--) {
    if (eqGridMilliHz(g) < milliHz) {
      return g;
    }
  }
  return 0;
}

/** `snap` (EqText.kt:76-81): the next value on a step, in the direction of `delta`. */
export function snap(v: number, step: number, delta: number): number {
  const base = v >= 0 ? Math.floor(v / step) : -Math.floor((-v + step - 1) / step);
  if (delta > 0) {
    return (base + 1) * step;
  }
  const up = v >= 0 ? Math.floor((v + step - 1) / step) : -Math.floor(-v / step);
  return (up - 1) * step;
}

/** `fixedText` (EqText.kt:83-90): a value printed with a fixed number of decimals. */
export function fixedText(v: number, digits: number): string {
  const neg = v < 0;
  const a = neg ? -v : v;
  let div = 1;
  for (let i = 0; i < digits; i++) {
    div *= TEN;
  }
  const f = (a % div).toString().padStart(digits, '0');
  return (neg ? '-' : '') + Math.floor(a / div).toString() + (digits > 0 ? '.' + f : '');
}

/** `parseFixed` (EqText.kt:92-118): the value a typed fixed-point text means, or null. */
export function parseFixed(s: string, digits: number): number | null {
  let i = 0;
  let neg = false;
  if (i < s.length && (s.charCodeAt(i) === MINUS || s.charCodeAt(i) === PLUS)) {
    neg = s.charCodeAt(i) === MINUS;
    i++;
  }
  let v = 0;
  let frac = -1;
  let any = false;
  while (i < s.length) {
    const c = s.charCodeAt(i);
    i++;
    if (c === DOT && frac < 0) {
      frac = 0;
      continue;
    }
    if (c < ZERO || c > NINE) {
      return null;
    }
    any = true;
    if (frac >= digits) {
      if (frac === digits && c >= FIVE) {
        v++;
      }
      frac++;
      continue;
    }
    v = v * TEN + (c - ZERO);
    if (frac >= 0) {
      frac++;
    }
  }
  if (!any || v > Math.pow(2, PARSE_CAP)) {
    return null;
  }
  for (let k = (frac < 0 ? 0 : Math.min(frac, digits)); k < digits; k++) {
    v *= TEN;
  }
  return neg ? -v : v;
}

/** `digitsOf` (EqText.kt:120-124). */
export function digitsOf(f: EqField): number {
  switch (f) {
    case EqField.Q:
      return Q_DIGITS;
    case EqField.Gain:
      return 1;
    default:
      return 0;
  }
}

/** `eqFreqText` (EqText.kt:126-131). */
export function eqFreqText(milliHz: number, grid: number): string {
  const hz = Math.trunc((milliHz + HALF_MILLI) / MILLI);
  if (hz < KHZ || (grid < 0 && hz % HZ_ROUND !== 0)) {
    return hz.toString() + ' hz';
  }
  const d = Math.trunc((milliHz + HALF_TENTH_KHZ) / TENTH_KHZ);
  return Math.trunc(d / TEN).toString() + (d % TEN !== 0 ? '.' + (d % TEN).toString() : '') + ' khz';
}

/** `eqCapText` (EqText.kt:133-137). */
export function eqCapText(l: EqLevels): string {
  if (l.dsd !== 0) {
    return 'dsd' + (DSD_BASE * Math.pow(2, l.dsd & 31)).toString();
  }
  const r = l.rateHz;
  return Math.trunc(r / RATE_KHZ).toString() +
    (r % RATE_KHZ !== 0 ? '.' + Math.trunc((r % RATE_KHZ) / RATE_TENTH).toString() : '') + ' khz';
}

/** `eqGainText` (EqText.kt:139). */
export function eqGainText(gain10: number, plus: boolean): string {
  return (plus && gain10 > 0 ? '+' : '') + fixedText(gain10, 1) + ' db';
}

/** `eqQText` (EqText.kt:141). */
export function eqQText(q100: number): string {
  return fixedText(q100, Q_DIGITS);
}

/** `eqTypeText` (EqText.kt:143-148). */
export function eqTypeText(t: EqBandType, short: boolean): string {
  switch (t) {
    case EqBandType.Off:
      return 'off';
    case EqBandType.Peak:
      return short ? 'pk' : 'peak';
    case EqBandType.LowShelf:
      return short ? 'ls' : 'low shelf';
    default:
      return short ? 'hs' : 'high shelf';
  }
}

/** `eqBandText` (EqText.kt:150-153). */
export function eqBandText(b: EqBand): string {
  if (b.type === EqBandType.Off) {
    return 'off';
  }
  return eqTypeText(b.type, true) + ' ' + eqFreqText(b.milliHz, b.grid) + ' ' +
    eqGainText(b.gain10, true) + ' q ' + eqQText(b.q100);
}

/** `eqEntryText` (EqText.kt:155-156). */
export function eqEntryText(f: EqField, value: number): string {
  if (f === EqField.Freq) {
    return Math.trunc((value + HALF_MILLI) / MILLI).toString();
  }
  return fixedText(value, digitsOf(f));
}

function lo(f: EqField, preamp: boolean): number {
  switch (f) {
    case EqField.Freq:
      return eqGridMilliHz(0);
    case EqField.Q:
      return Q_MIN;
    default:
      return preamp ? PREAMP_MIN : GAIN_MIN;
  }
}

function hi(f: EqField, preamp: boolean): number {
  switch (f) {
    case EqField.Freq:
      return eqGridMilliHz(GRID_POINTS - 1);
    case EqField.Q:
      return Q_MAX;
    default:
      return preamp ? PREAMP_MAX : GAIN_MAX;
  }
}

/** `eqParse` (EqText.kt:170-181): the value a typed field text means, or null. */
export function eqParse(f: EqField, preamp: boolean, text: string): number | null {
  const digits = digitsOf(f);
  const dot = text.indexOf('.');
  if (f === EqField.Type || text.length === 0 || text.charCodeAt(0) === PLUS ||
    (text.charCodeAt(0) === MINUS && f !== EqField.Gain)) {
    return null;
  }
  if (dot >= 0 && text.length - dot - 1 > digits) {
    return null;
  }
  const v = parseFixed(text, digits);
  if (v === null) {
    return null;
  }
  const milli = f === EqField.Freq;
  const low = milli ? Math.trunc(lo(f, preamp) / MILLI) : lo(f, preamp);
  const high = milli ? Math.trunc(hi(f, preamp) / MILLI) : hi(f, preamp);
  if (v < low || v > high) {
    return null;
  }
  return Math.trunc(milli ? v * MILLI : v);
}

/** `eqRangeText` (EqText.kt:183-196). */
export function eqRangeText(f: EqField, preamp: boolean): string {
  const num = (v: number, digits: number): string => {
    let s = fixedText(v, digits);
    if (digits > 0) {
      let end = s.length;
      while (end > 0 && s.charCodeAt(end - 1) === ZERO) {
        end--;
      }
      s = s.substring(0, end);
      if (s.endsWith('.')) {
        s = s.substring(0, s.length - 1);
      }
    }
    return s;
  };
  if (f === EqField.Freq) {
    return num(Math.trunc(lo(f, false) / MILLI), 0) + ' to ' +
      num(Math.trunc(hi(f, false) / MILLI), 0) + ' hz';
  }
  if (f === EqField.Q) {
    return num(Q_MIN, Q_DIGITS) + ' to ' + num(Q_MAX, Q_DIGITS);
  }
  const h = hi(f, preamp);
  return num(lo(f, preamp), 1) + ' to ' + (h > 0 ? '+' : '') + num(h, 1) + ' db';
}

/** `eqAtEnd` (EqText.kt:198-199). */
export function eqAtEnd(f: EqField, preamp: boolean, value: number, dir: number): boolean {
  return dir > 0 ? value >= hi(f, preamp) : value <= lo(f, preamp);
}

/** `eqStepGain` (EqText.kt:201). */
export function eqStepGain(v: number, delta: number, preamp: boolean, coarse: boolean = false): number {
  const x = snap(v, coarse ? COARSE_GAIN : 1, delta);
  return Math.min(Math.max(x, lo(EqField.Gain, preamp)), hi(EqField.Gain, preamp));
}

/** `eqStepQ` (EqText.kt:203). */
export function eqStepQ(v: number, delta: number, coarse: boolean = false): number {
  const x = snap(v, coarse ? COARSE_Q : Q_STEP, delta);
  return Math.min(Math.max(x, Q_MIN), Q_MAX);
}

/** `eqStepFreq` (EqText.kt:205-213). */
export function eqStepFreq(milliHz: number, grid: number, delta: number,
  coarse: boolean = false): number {
  let n = coarse ? COARSE_POINTS : 1;
  let g = grid;
  if (g < 0) {
    g = gridNear(milliHz, delta);
    n--;
  }
  const x = g + (delta > 0 ? n : -n);
  return eqGridMilliHz(Math.min(Math.max(x, 0), GRID_POINTS - 1));
}
