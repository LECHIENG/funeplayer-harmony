// Ported 1:1 from kit/api/.../engine/Output.kt, Root.kt, Sound.kt and
// EqView.kt (GPL-3.0-or-later).
//
// The engine-facing vocabulary the settings and EQ screens share. `Output` and
// `Format` were already ported in kit/play/Engine.ets (with the player that uses
// them), so they are re-exported here rather than defined a second time —
// ArkTS rejects two classes of the same name reaching one module.

export { Output, Format } from '../play/Engine';

/** `Dac`: the USB DAC a device reported. */
export class Dac {
  readonly vendor: number;
  readonly product: number;
  readonly serial: string;

  constructor(vendor: number, product: number, serial: string) {
    this.vendor = vendor;
    this.product = product;
    this.serial = serial;
  }
}

/** `Root`: one folder the library was told to scan. */
export class Root {
  readonly id: number;
  readonly uri: string;
  readonly available: boolean;

  constructor(id: number, uri: string, available: boolean) {
    this.id = id;
    this.uri = uri;
    this.available = available;
  }
}

/** `ReplayGain`. */
export enum ReplayGain { Off, Track, Album }

/** `Crossfeed`. */
export enum Crossfeed { Off, Default, ChuMoy, JanMeier }

/** `Tube`. */
export enum Tube { Off, Low, Mid, High }

/** `Priority`: which output wins when several are available. */
export enum Priority { Newest, Usb, Bluetooth }

/** `Sound`: the whole playback preference block. */
export class Sound {
  readonly gapless: boolean;
  readonly crossfadeMs: number;
  readonly replayGain: ReplayGain;
  readonly preampDb: number;
  readonly crossfeed: Crossfeed;
  readonly width: number;
  readonly tube: Tube;
  readonly output: number;
  readonly volume: number | null;
  readonly volumePct: number | null;
  readonly volumeStepPct: number | null;
  readonly priority: Priority;
  readonly volumeStep: number;
  readonly maxVolume: number;
  readonly powerOnVolume: number;
  readonly balance: number;

  constructor(gapless: boolean, crossfadeMs: number, replayGain: ReplayGain, preampDb: number,
    crossfeed: Crossfeed, width: number, tube: Tube, output: number, volume: number | null,
    volumePct: number | null, volumeStepPct: number | null, priority: Priority = Priority.Usb,
    volumeStep: number = 5, maxVolume: number = 100, powerOnVolume: number = 0, balance: number = 0) {
    this.gapless = gapless;
    this.crossfadeMs = crossfadeMs;
    this.replayGain = replayGain;
    this.preampDb = Math.fround(preampDb);
    this.crossfeed = crossfeed;
    this.width = width;
    this.tube = tube;
    this.output = output;
    this.volume = volume;
    this.volumePct = volumePct;
    this.volumeStepPct = volumeStepPct;
    this.priority = priority;
    this.volumeStep = volumeStep;
    this.maxVolume = maxVolume;
    this.powerOnVolume = powerOnVolume;
    this.balance = balance;
  }
}

/** `Outputs`: what the device offers, and why it might not. */
export class Outputs {
  readonly offered: number[];
  readonly dac: string | null;
  readonly held: boolean;
  readonly asks: boolean;
  readonly usbWhy: string | null;
  readonly dop: boolean | null;

  constructor(offered: number[] = [], dac: string | null = null,
    held: boolean = false, asks: boolean = false, usbWhy: string | null = null,
    dop: boolean | null = null) {
    this.offered = offered;
    this.dac = dac;
    this.held = held;
    this.asks = asks;
    this.usbWhy = usbWhy;
    this.dop = dop;
  }
}

/** `EQ_OFF` / `EQ_CUSTOM`. */
export const EQ_OFF: string = 'off';
export const EQ_CUSTOM: string = 'custom';

/** `EqFilterType`. */
export enum EqFilterType { Off, Peak, LowShelf, HighShelf }

/** `EqPart`: which field of a band an edit touches. */
export enum EqPart { Type, Freq, Gain, Q }

/** `EqAnswer`: what the engine said about an EQ command. */
export enum EqAnswer { Done, Refused, NoSpace, Failed, Fitting, Taken }

/** `EqFilter`: one band. */
export class EqFilter {
  readonly type: EqFilterType;
  readonly milliHz: number;
  readonly gain10: number;
  readonly q100: number;

  constructor(type: EqFilterType, milliHz: number, gain10: number, q100: number) {
    this.type = type;
    this.milliHz = milliHz;
    this.gain10 = gain10;
    this.q100 = q100;
  }

  equals(o: EqFilter | null): boolean {
    if (o === null) {
      return false;
    }
    return this.type === o.type && this.milliHz === o.milliHz
      && this.gain10 === o.gain10 && this.q100 === o.q100;
  }
}

/** `EqCurve`: a preamp and a list of bands. */
export class EqCurve {
  readonly preamp10: number;
  readonly filters: EqFilter[];

  constructor(preamp10: number, filters: EqFilter[]) {
    this.preamp10 = preamp10;
    this.filters = filters;
  }
}

/** `EqLevels`: what the engine reports about headroom and peak. */
export class EqLevels {
  readonly level: number;
  readonly rateHz: number;
  readonly dsd: number;
  readonly dop: boolean;
  readonly dopTrim: number;
  readonly peak10: number | null;
  readonly preamp10: number | null;
  readonly alonePeak10: number | null;
  readonly corrected: boolean;

  constructor(level: number = 0, rateHz: number = 0, dsd: number = 0, dop: boolean = false,
    dopTrim: number = 0, peak10: number | null = null, preamp10: number | null = null,
    alonePeak10: number | null = null, corrected: boolean = false) {
    this.level = level;
    this.rateHz = rateHz;
    this.dsd = dsd;
    this.dop = dop;
    this.dopTrim = dopTrim;
    this.peak10 = peak10;
    this.preamp10 = preamp10;
    this.alonePeak10 = alonePeak10;
    this.corrected = corrected;
  }
}

/** `EqView`: everything the EQ screen draws. */
export class EqView {
  readonly on: boolean;
  readonly key: string;
  readonly presets: string[];
  readonly shown: EqCurve | null;
  readonly missing: boolean;
  readonly levels: EqLevels;
  readonly origin: string | null;

  constructor(on: boolean = true, key: string = EQ_OFF, presets: string[] = [],
    shown: EqCurve | null = null, missing: boolean = false, levels: EqLevels = new EqLevels(),
    origin: string | null = null) {
    this.on = on;
    this.key = key;
    this.presets = presets;
    this.shown = shown;
    this.missing = missing;
    this.levels = levels;
    this.origin = origin;
  }
}
