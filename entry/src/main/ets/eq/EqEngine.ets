// A stand-alone EQ engine: curves, presets, snapshots and their on-disk
// persistence. Fills the `Eq` interface `EngineEq` drives; the DSP half is
// M17-2.

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import {
  EQ_CUSTOM, EQ_OFF, EqAnswer, EqCurve, EqFilter, EqFilterType, EqLevels, EqPart, EqView,
} from '../kit/api/Engine';
import { Eq, EqResult, Flow, StateCell } from '../kit/api/Library';
import { eqProfileText } from './EngineEq';
import { Tok } from '../gen/Tok';

const BANDS_MAX = Math.trunc(Tok.eq_bands);
const DEFAULT_FREQS: number[] = [31, 62, 125, 250, 500, 1000, 2000, 4000, 8000, 16000];
const MAX_PRESETS = 64;

interface FilterJson {
  type: number;
  milliHz: number;
  gain10: number;
  q100: number;
}

interface CurveJson {
  preamp10: number;
  filters: FilterJson[];
}

interface EqFileJson {
  on: boolean;
  key: string;
  origin: string | null;
  custom: CurveJson;
  presets: Record<string, CurveJson>;
}

class Snapshot {
  readonly id: number;
  readonly view: EqView;
  readonly custom: EqCurve;
  readonly presets: Map<string, EqCurve>;

  constructor(id: number, view: EqView, custom: EqCurve, presets: Map<string, EqCurve>) {
    this.id = id;
    this.view = view;
    this.custom = custom;
    this.presets = presets;
  }
}

function cloneFilter(f: EqFilter): EqFilter {
  return new EqFilter(f.type, f.milliHz, f.gain10, f.q100);
}

function cloneCurve(c: EqCurve): EqCurve {
  const fs: EqFilter[] = [];
  for (let i = 0; i < c.filters.length; i++) {
    fs.push(cloneFilter(c.filters[i]));
  }
  return new EqCurve(c.preamp10, fs);
}

/** The default flat ten-band curve. */
export function flatCurve(): EqCurve {
  const fs: EqFilter[] = [];
  for (let i = 0; i < Math.min(BANDS_MAX, DEFAULT_FREQS.length); i++) {
    fs.push(new EqFilter(EqFilterType.Peak, DEFAULT_FREQS[i] * 1000, 0, 141));
  }
  return new EqCurve(0, fs);
}

function clamp(v: number, lo: number, hi: number): number {
  return Math.min(Math.max(v, lo), hi);
}

/** `eqValue` (SettingsModel.kt): what the settings row shows. */
export function eqValueText(v: EqView): string {
  return v.on ? eqProfileText(v) : EQ_OFF;
}

export class LocalEq implements Eq {
  private readonly path: string;
  private readonly cell: StateCell<EqView> = new StateCell<EqView>(new EqView(false));
  private onFlag: boolean = false;
  private key: string = EQ_OFF;
  private origin: string | null = null;
  private custom: EqCurve = flatCurve();
  private presets: Map<string, EqCurve> = new Map<string, EqCurve>();
  private presetOrder: string[] = [];
  private snapId: number = 0;
  private readonly snaps: Map<number, Snapshot> = new Map<number, Snapshot>();

  constructor(ctx: common.Context, slot: string) {
    this.path = `${ctx.filesDir}/eq-${slot}.json`;
    this.load();
    this.publish();
  }

  view(): Flow<EqView> {
    return this.cell;
  }

  private load(): void {
    try {
      if (!fileIo.accessSync(this.path)) {
        return;
      }
      const root = JSON.parse(fileIo.readTextSync(this.path)) as EqFileJson;
      this.onFlag = root.on === true;
      this.key = typeof root.key === 'string' ? root.key : EQ_OFF;
      this.origin = typeof root.origin === 'string' ? root.origin : null;
      if (root.custom !== undefined) {
        this.custom = this.curveFrom(root.custom);
      }
      const ps = root.presets;
      if (ps !== undefined) {
        const names = Object.keys(ps);
        for (let i = 0; i < names.length; i++) {
          this.presets.set(names[i], this.curveFrom(ps[names[i]]));
          this.presetOrder.push(names[i]);
        }
      }
      if (this.key === EQ_CUSTOM) {
        // custom curve restored
      } else if (this.key !== EQ_OFF && !this.presets.has(this.key)) {
        this.key = EQ_OFF;
        this.origin = null;
      }
    } catch (e) {
      this.onFlag = false;
      this.key = EQ_OFF;
      this.origin = null;
      this.custom = flatCurve();
      this.presets = new Map<string, EqCurve>();
      this.presetOrder = [];
    }
  }

  private persist(): void {
    try {
      const presets: Record<string, CurveJson> = {};
      for (let i = 0; i < this.presetOrder.length; i++) {
        const name = this.presetOrder[i];
        const c = this.presets.get(name);
        if (c !== undefined) {
          presets[name] = this.curveTo(c);
        }
      }
      const file: EqFileJson = {
        on: this.onFlag,
        key: this.key,
        origin: this.origin,
        custom: this.curveTo(this.custom),
        presets: presets,
      };
      const temp = `${this.path}.tmp`;
      const f = fileIo.openSync(temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE
        | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(file));
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(temp, this.path);
    } catch (e) {
      // A failed write leaves the in-memory setting and the old file.
    }
  }

  private curveFrom(j: CurveJson): EqCurve {
    const fs: EqFilter[] = [];
    const raw = j.filters === undefined ? [] : j.filters;
    for (let i = 0; i < raw.length; i++) {
      const t = clamp(Math.trunc(raw[i].type), 0, 3) as EqFilterType;
      fs.push(new EqFilter(t, raw[i].milliHz, raw[i].gain10, raw[i].q100));
    }
    return new EqCurve(j.preamp10, fs);
  }

  private curveTo(c: EqCurve): CurveJson {
    const fs: FilterJson[] = [];
    for (let i = 0; i < c.filters.length; i++) {
      const f = c.filters[i];
      fs.push({ type: f.type as number, milliHz: f.milliHz, gain10: f.gain10, q100: f.q100 });
    }
    return { preamp10: c.preamp10, filters: fs };
  }

  private shownCurve(): EqCurve | null {
    if (this.key === EQ_OFF) {
      return null;
    }
    if (this.key === EQ_CUSTOM) {
      return this.custom;
    }
    const c = this.presets.get(this.key);
    return c === undefined ? null : c;
  }

  private publish(): void {
    const presets: string[] = this.presetOrder.slice();
    const c = this.shownCurve();
    let missing = false;
    if (this.key !== EQ_OFF && this.key !== EQ_CUSTOM && c === null) {
      missing = true;
    }
    this.cell.set(new EqView(this.onFlag, this.key, presets, c === null ? null : cloneCurve(c),
      missing, new EqLevels(), null));
  }

  private result(answer: EqAnswer, name: string | null = null, text: string | null = null): EqResult {
    return new EqResult(answer, name, [], text);
  }

  /** Edits switch the active preset into `custom`, remembering where it came from. */
  private mutableCurve(): EqCurve | null {
    if (this.key === EQ_OFF) {
      return null;
    }
    if (this.key === EQ_CUSTOM) {
      return this.custom;
    }
    const p = this.presets.get(this.key);
    if (p === undefined) {
      return null;
    }
    this.custom = cloneCurve(p);
    this.origin = this.key;
    this.key = EQ_CUSTOM;
    return this.custom;
  }

  private changed(r: EqResult): EqResult {
    this.persist();
    this.publish();
    return r;
  }

  on(on: boolean): EqResult {
    this.onFlag = on;
    if (on && this.key === EQ_OFF) {
      this.key = EQ_CUSTOM;
    }
    return this.changed(this.result(EqAnswer.Done));
  }

  pick(key: string): EqResult {
    if (key === EQ_OFF) {
      this.key = EQ_OFF;
      this.origin = null;
      return this.changed(this.result(EqAnswer.Done));
    }
    if (key === EQ_CUSTOM) {
      this.key = EQ_CUSTOM;
      this.origin = null;
      return this.changed(this.result(EqAnswer.Done));
    }
    if (!this.presets.has(key)) {
      return this.result(EqAnswer.Refused);
    }
    this.key = key;
    this.origin = null;
    return this.changed(this.result(EqAnswer.Done));
  }

  preamp(preamp10: number): EqResult {
    const c = this.mutableCurve();
    if (c === null) {
      return this.result(EqAnswer.Refused);
    }
    this.custom = new EqCurve(clamp(Math.round(preamp10), -300, 300), c.filters);
    return this.changed(this.result(EqAnswer.Done));
  }

  filter(index: number, part: EqPart, value: number): EqResult {
    const c = this.mutableCurve();
    if (c === null || index < 0 || index >= c.filters.length) {
      return this.result(EqAnswer.Refused);
    }
    const old = c.filters[index];
    let f = old;
    if (part === EqPart.Type) {
      f = new EqFilter(clamp(Math.round(value), 0, 3) as EqFilterType, old.milliHz, old.gain10,
        old.q100);
    } else if (part === EqPart.Freq) {
      f = new EqFilter(old.type, clamp(Math.round(value), 20000, 20000000), old.gain10, old.q100);
    } else if (part === EqPart.Gain) {
      f = new EqFilter(old.type, old.milliHz, clamp(Math.round(value), -300, 300), old.q100);
    } else if (part === EqPart.Q) {
      f = new EqFilter(old.type, old.milliHz, old.gain10, clamp(Math.round(value), 50, 2000));
    }
    const fs = c.filters.slice();
    fs[index] = f;
    this.custom = new EqCurve(c.preamp10, fs);
    return this.changed(this.result(EqAnswer.Done));
  }

  add(filter: EqFilter): EqResult {
    const c = this.mutableCurve();
    if (c === null) {
      return this.result(EqAnswer.Refused);
    }
    if (c.filters.length >= BANDS_MAX) {
      return this.result(EqAnswer.NoSpace);
    }
    const fs = c.filters.slice();
    fs.push(cloneFilter(filter));
    this.custom = new EqCurve(c.preamp10, fs);
    return this.changed(this.result(EqAnswer.Done));
  }

  remove(): EqResult {
    const c = this.mutableCurve();
    if (c === null || c.filters.length <= 1) {
      return this.result(EqAnswer.Refused);
    }
    this.custom = new EqCurve(c.preamp10, c.filters.slice(0, c.filters.length - 1));
    return this.changed(this.result(EqAnswer.Done));
  }

  save(): EqResult {
    if (this.key === EQ_OFF) {
      return this.result(EqAnswer.Refused);
    }
    if (this.presets.size >= MAX_PRESETS) {
      return this.result(EqAnswer.NoSpace);
    }
    let n = 1;
    let name = `custom ${n}`;
    while (this.presets.has(name)) {
      n++;
      name = `custom ${n}`;
    }
    this.presets.set(name, cloneCurve(this.custom));
    this.presetOrder.push(name);
    this.key = name;
    this.origin = null;
    return this.changed(this.result(EqAnswer.Done, name));
  }

  resetCustom(): EqResult {
    this.custom = flatCurve();
    this.origin = null;
    if (this.key !== EQ_CUSTOM) {
      this.key = EQ_CUSTOM;
    }
    return this.changed(this.result(EqAnswer.Done));
  }

  delete(key: string): EqResult {
    if (!this.presets.has(key)) {
      return this.result(EqAnswer.Refused);
    }
    this.presets.delete(key);
    const order: string[] = [];
    for (let i = 0; i < this.presetOrder.length; i++) {
      if (this.presetOrder[i] !== key) {
        order.push(this.presetOrder[i]);
      }
    }
    this.presetOrder = order;
    if (this.key === key) {
      this.key = EQ_CUSTOM;
    }
    if (this.origin === key) {
      this.origin = null;
    }
    return this.changed(this.result(EqAnswer.Done));
  }

  rename(key: string, name: string): EqResult {
    const c = this.presets.get(key);
    if (c === undefined) {
      return this.result(EqAnswer.Refused);
    }
    if (name === key) {
      return this.result(EqAnswer.Done);
    }
    if (name.trim().length === 0) {
      return this.result(EqAnswer.Refused);
    }
    if (this.presets.has(name)) {
      return this.result(EqAnswer.Taken, name);
    }
    this.presets.delete(key);
    this.presets.set(name, c);
    for (let i = 0; i < this.presetOrder.length; i++) {
      if (this.presetOrder[i] === key) {
        this.presetOrder[i] = name;
      }
    }
    if (this.key === key) {
      this.key = name;
    }
    if (this.origin === key) {
      this.origin = name;
    }
    return this.changed(this.result(EqAnswer.Done, name));
  }

  update(name: string): EqResult {
    if (!this.presets.has(name)) {
      return this.result(EqAnswer.Refused);
    }
    this.presets.set(name, cloneCurve(this.custom));
    this.key = name;
    this.origin = null;
    return this.changed(this.result(EqAnswer.Done, name));
  }

  importPreset(name: string, text: string): EqResult {
    if (this.presets.has(name)) {
      return this.result(EqAnswer.Taken, name);
    }
    if (this.presets.size >= MAX_PRESETS) {
      return this.result(EqAnswer.NoSpace);
    }
    const parsed = parseApo(text);
    if (parsed === null) {
      return this.result(EqAnswer.Refused, name);
    }
    this.presets.set(name, parsed);
    this.presetOrder.push(name);
    this.key = name;
    this.origin = null;
    return this.changed(this.result(EqAnswer.Done, name));
  }

  exportPreset(key: string): EqResult {
    let c: EqCurve | null = null;
    if (key === EQ_CUSTOM) {
      c = this.custom;
    } else {
      const p = this.presets.get(key);
      c = p === undefined ? null : p;
    }
    if (c === null) {
      return this.result(EqAnswer.Refused, key);
    }
    return this.result(EqAnswer.Done, key, apoText(c));
  }

  snapshot(): number {
    this.snapId++;
    const v = this.cell.get();
    const ps: Map<string, EqCurve> = new Map<string, EqCurve>();
    this.presets.forEach((c: EqCurve, name: string): void => {
      ps.set(name, cloneCurve(c));
    });
    this.snaps.set(this.snapId, new Snapshot(this.snapId,
      new EqView(v.on, v.key, v.presets.slice(), v.shown, v.missing, v.levels, v.origin),
      cloneCurve(this.custom), ps));
    return this.snapId;
  }

  restore(snapshot: number): EqResult {
    const s = this.snaps.get(snapshot);
    if (s === undefined) {
      return this.result(EqAnswer.Refused);
    }
    this.onFlag = s.view.on;
    this.key = s.view.key;
    this.origin = s.view.origin;
    this.custom = cloneCurve(s.custom);
    this.presets = s.presets;
    this.presetOrder = [];
    this.presets.forEach((c: EqCurve, name: string): void => {
      this.presetOrder.push(name);
    });
    this.cell.set(s.view);
    this.persist();
    return this.result(EqAnswer.Done);
  }
}

/** EqualizerAPO-style preset text: `Preamp:` and `Filter N: ON PK ...`. */
function parseApo(text: string): EqCurve | null {
  let preamp10 = 0;
  const fs: EqFilter[] = [];
  const lines = text.split('\n');
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    const pre = /^Preamp:\s*(-?[0-9.]+)\s*dB/i.exec(line);
    if (pre !== null) {
      preamp10 = clamp(Math.round(Number(pre[1]) * 10), -300, 300);
      continue;
    }
    const m = /^Filter\s*\d+:\s*(ON|OFF)\s+(PK|PEQ|LS|LSC|HS|HSC)\s+Fc\s+([0-9.]+)\s*Hz\s+Gain\s+(-?[0-9.]+)\s*dB\s+Q\s+([0-9.]+)/i
      .exec(line);
    if (m === null || m[1].toUpperCase() === 'OFF') {
      continue;
    }
    if (fs.length >= BANDS_MAX) {
      return null;
    }
    const kind = m[2].toUpperCase();
    const type: EqFilterType = kind === 'PK' || kind === 'PEQ' ? EqFilterType.Peak
      : (kind.startsWith('LS') ? EqFilterType.LowShelf : EqFilterType.HighShelf);
    fs.push(new EqFilter(type, clamp(Math.round(Number(m[3]) * 1000), 20000, 20000000),
      clamp(Math.round(Number(m[4]) * 10), -300, 300),
      clamp(Math.round(Number(m[5]) * 100), 50, 2000)));
  }
  if (fs.length === 0) {
    return null;
  }
  return new EqCurve(preamp10, fs);
}

function apoText(c: EqCurve): string {
  const out: string[] = [`Preamp: ${(c.preamp10 / 10).toFixed(1)} dB`];
  for (let i = 0; i < c.filters.length; i++) {
    const f = c.filters[i];
    if (f.type === EqFilterType.Off) {
      continue;
    }
    const kind = f.type === EqFilterType.Peak ? 'PK'
      : (f.type === EqFilterType.LowShelf ? 'LSC' : 'HSC');
    out.push(`Filter ${i + 1}: ON ${kind} Fc ${Math.round(f.milliHz / 1000)} Hz `
      + `Gain ${(f.gain10 / 10).toFixed(1)} dB Q ${(f.q100 / 100).toFixed(2)}`);
  }
  return out.join('\n');
}
