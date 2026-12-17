// Ported 1:1 from ui/src/main/kotlin/net/seilent/funeplayer/ui/eq/EngineEq.kt
// (GPL-3.0-or-later) — the app's `EqRows`: an EQ page's rows, and every edit
// sent to the engine.
//
// What this file is. `EngineEq` builds the one pivot of an EQ page from the
// engine's `EqView`, answers what each row currently shows, and turns an edit
// into an engine command. It is the only place that knows the engine's EQ API.
//
// What is ported here, and what is not. Everything in the file: the headers and
// the words, `Laid`, `Mark`, `eqProfileText`, the three filter / band
// conversions, `outcome`, and `EngineEq` with all of its members — including the
// three the interface gave defaults for (`mode` / `gain` answer
// `EqOutcome.Refused`, `hasEntry` answers true). Nothing is wired: no page opens
// it yet, and the port has no engine to command.
//
// Fidelity notes.
//   * `derivedStateOf` / `mutableStateListOf` / `State` become a plain array
//     and a method: the port redraws from one frame callback, so there is no
//     snapshot to notify (`EqRows.pivots` is already `pivots()`).
//   * `view: State<EqView>` is the port's `Flow<EqView>`; `shown()` reads
//     `view.get()` the way the original reads `view.value`.
//   * `suspend` is dropped: `run` takes a plain thunk and every engine call is
//     an ordinary call in the port.
//   * data class `copy(...)` has no ArkTS counterpart, and the three classes
//     live in `kit/api/Engine.ets`, which this slice does not touch;
//     `viewWith` / `curveWith` / `filterWith` build the same new instance.
//   * `EqBandType.valueOf(type.name)` / `EqFilterType.valueOf(...)` /
//     `EqPart.valueOf(field.name)` are the name lookups `bandTypeOf` /
//     `filterTypeOf` / `partOf`; `EqFilterType.entries` is `EQ_FILTER_TYPES` and
//     `.ordinal` is its index.
//   * `catch (x: Disconnected)` discriminates on `e.name === 'Disconnected'`,
//     the way the port reads its `Error` subclasses (`kit/api/Library.ets`).
//   * `laid -= l` removes the first occurrence, as `MutableList.minusAssign`.
//   * `checkNotNull(eq()) { ... }` throws an `Error` with the same message.
//   * The port's `Eq` names its two keyword methods `importPreset` /
//     `exportPreset`.

import { Tok } from '../gen/Tok';
import {
  EQ_CUSTOM, EQ_OFF, EqAnswer, EqCurve, EqFilter, EqFilterType, EqLevels, EqPart, EqView,
} from '../kit/api/Engine';
import { Eq, EqResult, Flow } from '../kit/api/Library';
import {
  EQ_BAND_TYPES, EqBand, EqBandType, EqChoice, EqEntry, EqField, EqKind, EqOutcome, EqPivot,
  EqRow, EqRows, EqSaved, EqSnap, eqLevelRows,
} from '../kit/screens/eq/EqRows';
import { eqGridOf } from '../kit/screens/eq/EqText';
import { eqEntryAsk } from '../kit/screens/eq/EqEntryAsk';
import { TypedAsk } from '../kit/screens/host/TypedEntry';
import { AutoEq } from '../kit/core/AutoEq';

/** `EQ_HEADER` (EngineEq.kt:36) / `CORRECTION_HEADER` (:37): the two slots. */
export const EQ_HEADER: string = 'eq';
export const CORRECTION_HEADER: string = 'correction eq';

const ON: string = 'on';
const OFF: string = 'off';
const MISSING: string = ' (missing)';
const CUSTOM_SAVED: string = 'custom saved';
const NOT_SAVED: string = 'preset not saved';
const NOT_RESET: string = 'custom not reset';
const IMPORTED: string = 'imported';
const IMPORT_FAILED: string = 'import failed';
const TOO_MANY: string = 'too many presets';
const NAME_TAKEN: string = 'name taken';
const NAME_NOT_ALLOWED: string = 'name not allowed';

/** `bandsMax` (EngineEq.kt:50): how many bands the engine takes. */
const BANDS_MAX: number = Math.trunc(Tok.eq_bands);

/** `EqFilterType.entries`: every filter type, in declaration order. */
const EQ_FILTER_TYPES: EqFilterType[] = [
  EqFilterType.Off, EqFilterType.Peak, EqFilterType.LowShelf, EqFilterType.HighShelf,
];

/** `Laid` (EngineEq.kt:52): a view laid over the engine's until its command returns. */
class Laid {
  readonly lay: (v: EqView) => EqView;

  constructor(lay: (v: EqView) => EqView) {
    this.lay = lay;
  }
}

/** `Mark` (EngineEq.kt:54): the engine's snapshot id and the view it was taken on. */
class Mark implements EqSnap {
  readonly id: number;
  readonly view: EqView;

  constructor(id: number, view: EqView) {
    this.id = id;
    this.view = view;
  }
}

/** `eqProfileText(v)` (EngineEq.kt:56). */
export function eqProfileText(v: EqView): string {
  return v.missing ? v.key + MISSING : v.key;
}

/** `EqBandType.valueOf(type.name)`. */
function bandTypeOf(t: EqFilterType): EqBandType {
  switch (t) {
    case EqFilterType.Off:
      return EqBandType.Off;
    case EqFilterType.Peak:
      return EqBandType.Peak;
    case EqFilterType.LowShelf:
      return EqBandType.LowShelf;
    default:
      return EqBandType.HighShelf;
  }
}

/** `EqFilterType.valueOf(type.name)`. */
function filterTypeOf(t: EqBandType): EqFilterType {
  switch (t) {
    case EqBandType.Off:
      return EqFilterType.Off;
    case EqBandType.Peak:
      return EqFilterType.Peak;
    case EqBandType.LowShelf:
      return EqFilterType.LowShelf;
    default:
      return EqFilterType.HighShelf;
  }
}

/** `EqPart.valueOf(field.name)`. */
function partOf(f: EqField): EqPart {
  switch (f) {
    case EqField.Type:
      return EqPart.Type;
    case EqField.Freq:
      return EqPart.Freq;
    case EqField.Gain:
      return EqPart.Gain;
    default:
      return EqPart.Q;
  }
}

/** `EqView.copy(...)`. */
function viewWith(v: EqView, on: boolean = v.on, key: string = v.key, presets: string[] = v.presets,
  shown: EqCurve | null = v.shown, missing: boolean = v.missing, levels: EqLevels = v.levels,
  origin: string | null = v.origin): EqView {
  return new EqView(on, key, presets, shown, missing, levels, origin);
}

/** `EqCurve.copy(...)`. */
function curveWith(c: EqCurve, preamp10: number = c.preamp10, filters: EqFilter[] = c.filters): EqCurve {
  return new EqCurve(preamp10, filters);
}

/** `EqFilter.copy(...)`. */
function filterWith(f: EqFilter, type: EqFilterType = f.type, milliHz: number = f.milliHz,
  gain10: number = f.gain10, q100: number = f.q100): EqFilter {
  return new EqFilter(type, milliHz, gain10, q100);
}

/** `EqFilter.band()` (EngineEq.kt:58). */
function bandOf(f: EqFilter): EqBand {
  return new EqBand(bandTypeOf(f.type), f.milliHz, eqGridOf(f.milliHz), f.gain10, f.q100);
}

/** `EqBand.filter()` (EngineEq.kt:60). */
function filterOf(b: EqBand): EqFilter {
  return new EqFilter(filterTypeOf(b.type), b.milliHz, b.gain10, b.q100);
}

/** `EqFilter.with(part, value)` (EngineEq.kt:62-67). */
function withPart(f: EqFilter, part: EqPart, value: number): EqFilter {
  switch (part) {
    case EqPart.Type:
      return filterWith(f, EQ_FILTER_TYPES[value]);
    case EqPart.Freq:
      return filterWith(f, f.type, value);
    case EqPart.Gain:
      return filterWith(f, f.type, f.milliHz, value);
    default:
      return filterWith(f, f.type, f.milliHz, f.gain10, value);
  }
}

/** `outcome(r)` (EngineEq.kt:69-75). */
function outcome(r: EqResult): EqOutcome {
  switch (r.answer) {
    case EqAnswer.Done:
      return EqOutcome.Done;
    case EqAnswer.Refused:
    case EqAnswer.Fitting:
      return EqOutcome.Refused;
    case EqAnswer.NoSpace:
      return EqOutcome.NoSpace;
    case EqAnswer.Failed:
      return EqOutcome.Failed;
    default:
      return EqOutcome.NameTaken;
  }
}

/** `EngineEq` (EngineEq.kt:77-244): the `EqRows` an EQ page reads. */
export class EngineEq implements EqRows {
  private readonly correction: boolean;
  private readonly eq: () => Eq | null;
  private readonly view: Flow<EqView>;
  private readonly run: (fn: () => void) => void;
  private readonly pickFile: () => void;
  private readonly saveFile: (name: string, text: string) => void;
  private readonly toast: (word: string, extra: string) => void;
  private readonly log: (line: string) => void;
  private readonly typed: (ask: TypedAsk) => boolean;
  private laid: Laid[] = [];
  private readonly slot: string;

  constructor(correction: boolean, eq: () => Eq | null, view: Flow<EqView>,
    run: (fn: () => void) => void, pickFile: () => void,
    saveFile: (name: string, text: string) => void, toast: (word: string, extra: string) => void,
    log: (line: string) => void, typed: (ask: TypedAsk) => boolean) {
    this.correction = correction;
    this.eq = eq;
    this.view = view;
    this.run = run;
    this.pickFile = pickFile;
    this.saveFile = saveFile;
    this.toast = toast;
    this.log = log;
    this.typed = typed;
    this.slot = correction ? CORRECTION_HEADER : EQ_HEADER;
  }

  /** `shown()` (EngineEq.kt:91): the engine's view under every laid edit. */
  private shown(): EqView {
    let v = this.view.get();
    for (let i = 0; i < this.laid.length; i++) {
      v = this.laid[i].lay(v);
    }
    return v;
  }

  pivots(): EqPivot[] {
    if (this.eq() === null) {
      return [];
    }
    return [this.pivotOf(this.shown())];
  }

  /** `pivotOf(v)` (EngineEq.kt:95-125). */
  private pivotOf(v: EqView): EqPivot {
    const c = v.shown;
    const rows: EqRow[] = [];
    rows.push(new EqRow(EqKind.On, v.on ? ON : OFF));
    rows.push(new EqRow(EqKind.Profile, eqProfileText(v)));
    if (v.key === EQ_CUSTOM) {
      rows.push(new EqRow(EqKind.SavePreset));
      if (v.origin !== null) {
        rows.push(new EqRow(EqKind.UpdatePreset, v.origin));
      }
      rows.push(new EqRow(EqKind.ResetCustom));
    } else if (v.presets.indexOf(v.key) >= 0) {
      rows.push(new EqRow(EqKind.DeletePreset));
      rows.push(new EqRow(EqKind.RenamePreset));
      rows.push(new EqRow(EqKind.ExportPreset));
    }
    rows.push(new EqRow(EqKind.Import));
    if (c !== null) {
      rows.push(new EqRow(EqKind.Preamp));
      for (let i = 0; i < c.filters.length; i++) {
        rows.push(new EqRow(EqKind.Band, '', i));
      }
      if (c.filters.length < BANDS_MAX) {
        rows.push(new EqRow(EqKind.AddBand));
      }
      if (c.filters.length > 1) {
        rows.push(new EqRow(EqKind.RemoveBand));
      }
    }
    const bands: EqBand[] = [];
    if (c !== null) {
      for (let i = 0; i < c.filters.length; i++) {
        bands.push(bandOf(c.filters[i]));
      }
    }
    return new EqPivot(this.slot, '', eqLevelRows(rows, v.levels, v.on, c !== null),
      c !== null ? c.preamp10 : 0, bands, 0, [], EQ_BAND_TYPES, null, null, null, v.levels,
      this.correction);
  }

  choices(slot: string, kind: EqKind): EqChoice[] {
    if (kind !== EqKind.Profile) {
      return [];
    }
    const keys: string[] = [EQ_OFF].concat(this.shown().presets).concat([EQ_CUSTOM]);
    return keys.map((k: string): EqChoice => new EqChoice(k, k));
  }

  current(slot: string, kind: EqKind): string | null {
    const v = this.shown();
    switch (kind) {
      case EqKind.On:
        return v.on ? ON : OFF;
      case EqKind.Profile:
        return v.key;
      default:
        return null;
    }
  }

  entry(e: EqEntry): boolean {
    return this.typed(eqEntryAsk(e));
  }

  /** `send(lay, call)` (EngineEq.kt:143-155). */
  private send(lay: ((v: EqView) => EqView) | null, call: (e: Eq) => EqResult): EqResult {
    const e = this.eq();
    if (e === null) {
      return new EqResult(EqAnswer.Refused);
    }
    const l: Laid | null = lay === null ? null : new Laid(lay);
    if (l !== null) {
      this.laid.push(l);
    }
    try {
      return call(e);
    } catch (x) {
      const err = x as Error;
      if (err.name !== 'Disconnected') {
        throw err;
      }
      this.log('eq: ' + err.message);
      return new EqResult(EqAnswer.Failed);
    } finally {
      if (l !== null) {
        const i = this.laid.indexOf(l);
        if (i >= 0) {
          this.laid.splice(i, 1);
        }
      }
    }
  }

  /** `edit(lay, call)` (EngineEq.kt:157-163). */
  private edit(lay: (c: EqCurve) => EqCurve, call: (e: Eq) => EqResult): EqOutcome {
    const r = this.send((v: EqView): EqView => viewWith(v, v.on, v.key, v.presets,
      v.shown === null ? null : lay(v.shown), v.missing, v.levels, v.origin), call);
    const n = r.name;
    if (n !== null && r.answer === EqAnswer.Done) {
      this.toast(CUSTOM_SAVED, n);
    }
    if (n !== null && r.answer === EqAnswer.Failed) {
      this.toast(NOT_SAVED, n);
    }
    return outcome(r);
  }

  on(slot: string, on: boolean): EqOutcome {
    return outcome(this.send((v: EqView): EqView => viewWith(v, on),
      (e: Eq): EqResult => e.on(on)));
  }

  /** The interface's default (EqRows.kt:68). */
  mode(slot: string, graphic: boolean): EqOutcome {
    return EqOutcome.Refused;
  }

  pick(slot: string, kind: EqKind, key: string): EqOutcome {
    return outcome(this.send((v: EqView): EqView => viewWith(v, v.on, key),
      (e: Eq): EqResult => e.pick(key)));
  }

  save(slot: string): EqSaved {
    const r = this.send(null, (e: Eq): EqResult => e.save());
    return new EqSaved(outcome(r), r.name === null ? '' : r.name);
  }

  resetCustom(slot: string): EqOutcome {
    const r = this.send(null, (e: Eq): EqResult => e.resetCustom());
    if (r.answer === EqAnswer.Refused) {
      this.toast(NOT_RESET, '');
    }
    return outcome(r);
  }

  delete(slot: string, key: string): EqOutcome {
    return outcome(this.send(null, (e: Eq): EqResult => e.delete(key)));
  }

  renameRefusal(slot: string, key: string, name: string): string | null {
    if (name === key) {
      return null;
    }
    if (!AutoEq.validName(name)) {
      return NAME_NOT_ALLOWED;
    }
    const presets = this.shown().presets;
    for (let i = 0; i < presets.length; i++) {
      if (presets[i] !== key && AutoEq.foldKey(presets[i]) === AutoEq.foldKey(name)) {
        return NAME_TAKEN;
      }
    }
    return null;
  }

  rename(slot: string, key: string, name: string): EqOutcome {
    return outcome(this.send(null, (e: Eq): EqResult => e.rename(key, name)));
  }

  import(slot: string): void {
    this.pickFile();
  }

  export(slot: string): void {
    const key = this.shown().key;
    this.run((): void => {
      const r = this.send(null, (e: Eq): EqResult => e.exportPreset(key));
      const name = r.name;
      const text = r.text;
      if (r.answer === EqAnswer.Done && name !== null && text !== null) {
        this.saveFile(name, text);
      }
    });
  }

  preamp(slot: string, preamp10: number): EqOutcome {
    return this.edit((c: EqCurve): EqCurve => curveWith(c, preamp10),
      (e: Eq): EqResult => e.preamp(preamp10));
  }

  band(slot: string, band: number, field: EqField, value: number): EqOutcome {
    const part = partOf(field);
    const v = field === EqField.Type
      ? EQ_FILTER_TYPES.indexOf(filterTypeOf(EQ_BAND_TYPES[value])) : value;
    return this.edit((c: EqCurve): EqCurve => curveWith(c, c.preamp10,
      c.filters.map((f: EqFilter, i: number): EqFilter => i === band ? withPart(f, part, v) : f)),
      (e: Eq): EqResult => e.filter(band, part, v));
  }

  /** The interface's default (EqRows.kt:90). */
  gain(slot: string, band: number, gain10: number): EqOutcome {
    return EqOutcome.Refused;
  }

  add(slot: string, band: EqBand): EqOutcome {
    const f = filterOf(band);
    return this.edit((c: EqCurve): EqCurve => curveWith(c, c.preamp10, c.filters.concat([f])),
      (e: Eq): EqResult => e.add(f));
  }

  remove(slot: string): EqOutcome {
    return this.edit((c: EqCurve): EqCurve => curveWith(c, c.preamp10,
      c.filters.slice(0, c.filters.length - 1)), (e: Eq): EqResult => e.remove());
  }

  update(slot: string, name: string): EqOutcome {
    return outcome(this.send(null, (e: Eq): EqResult => e.update(name)));
  }

  /** The interface's default (EqRows.kt:98). */
  hasEntry(slot: string): boolean {
    return true;
  }

  snapshot(slot: string): EqSnap {
    const e = this.eq();
    if (e === null) {
      throw new Error('an eq snapshot comes from a listed pivot');
    }
    return new Mark(e.snapshot(), this.shown());
  }

  restore(slot: string, snap: EqSnap): EqOutcome {
    const m = snap as Mark;
    const v = m.view;
    return outcome(this.send((it: EqView): EqView => viewWith(it, v.on, v.key, it.presets,
      v.shown, it.missing, it.levels, v.origin), (e: Eq): EqResult => e.restore(m.id)));
  }

  /** `imported(name, text)` (EngineEq.kt:225-243): the file the picker brought back. */
  imported(name: string, text: string | null): void {
    if (this.eq() === null || text === null) {
      this.toast(IMPORT_FAILED, name);
      return;
    }
    this.run((): void => {
      const r = this.send(null, (e: Eq): EqResult => e.importPreset(name, text));
      switch (r.answer) {
        case EqAnswer.Done:
          this.toast(IMPORTED, r.name === null ? name : r.name);
          break;
        case EqAnswer.Refused:
        case EqAnswer.Taken:
          this.toast(IMPORT_FAILED, r.name === null ? name : r.name);
          for (let i = 0; i < r.log.length; i++) {
            this.log(r.log[i]);
          }
          break;
        case EqAnswer.NoSpace:
          this.toast(TOO_MANY, '');
          break;
        case EqAnswer.Failed:
          this.toast(NOT_SAVED, r.name === null ? name : r.name);
          break;
        default:
          break;
      }
    });
  }
}
