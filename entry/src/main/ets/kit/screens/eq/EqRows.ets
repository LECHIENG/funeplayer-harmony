// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/eq/EqRows.kt
// (GPL-3.0-or-later) — the data an EQ page's rows are made of, and the interface
// the pane reads them through.
//
// What this file is. `EqRows.kt` is the vocabulary of the EQ page: the row kinds
// and fields, the band / gain / row / choice / pivot records, what an edit
// answers with, the entry ask, and `EqRows` — the data source the app implements
// and the pane reads. The last three declarations decide whether the EQ is off
// and where the level rows sit.
//
// What is ported here, and what is not. Everything in the file: the four enums
// (`EqKind`, `EqField`, `EqBandType`, `EqOutcome`), the six records (`EqBand`,
// `EqGain`, `EqRow`, `EqChoice`, `EqPivot`, `EqSaved`), `EqSnap`, `EqEntry`,
// `EqRows`, `CAP_OFF`, `eqOff` and `eqLevelRows`. Nothing is wired: the pane that
// reads these is a later slice.
//
// Fidelity notes.
//   * `EqBandType.entries` has no ArkTS counterpart; `EQ_BAND_TYPES` is the same
//     list in declaration order, and `EqPivot.types` defaults to it.
//   * `EqRows`'s eleven `suspend` members have no `suspend` in ArkTS; they are
//     plain calls that still answer `EqOutcome` / `EqSaved`.
//   * `EqRows`'s default members — `mode` / `save` / `resetCustom` / `delete` /
//     `rename` / `gain` / `update` answer `EqOutcome.Refused`, `renameRefusal`
//     answers null, `import` / `export` do nothing and `hasEntry` answers true —
//     cannot be written on an ArkTS interface, so every member is declared and
//     the implementer supplies the original's default.
//   * `EqRows.pivots` is a Compose `State`; the port redraws from one frame
//     callback, so it is a method that hands the pivots over.
//   * `EqPivot` is the EQ page's own pivot and is not the kit's
//     `RowPivot<EqLine>`; it carries `slot` / `name` / `rows` plus the EQ's own
//     fields.
//   * `CAP_OFF` and `eqOff` are `internal` in the original, which is module-wide
//     there; ArkTS has only file-private or exported, so both are exported.

import { EqLevels } from '../../api/Engine';

/** `EqKind` (EqRows.kt:6): what a row of an EQ page is. */
export enum EqKind {
  On,
  Mode,
  Profile,
  Preset,
  SavePreset,
  DeletePreset,
  RenamePreset,
  ExportPreset,
  Import,
  Preamp,
  AutoPreamp,
  Total,
  Peak,
  Band,
  Gain,
  AddBand,
  RemoveBand,
  ResetCustom,
  UpdatePreset,
}

/** `EqField` (EqRows.kt:8): which field of a band an edit names. */
export enum EqField {
  Type,
  Freq,
  Gain,
  Q,
}

/** `EqBandType` (EqRows.kt:10): a band's filter type. */
export enum EqBandType {
  Off,
  Peak,
  LowShelf,
  HighShelf,
}

/** `EqBandType.entries`: every band type, in declaration order. */
export const EQ_BAND_TYPES: EqBandType[] = [
  EqBandType.Off, EqBandType.Peak, EqBandType.LowShelf, EqBandType.HighShelf,
];

/** `EqBand` (EqRows.kt:12): one band of the curve, in the engine's own units. */
export class EqBand {
  readonly type: EqBandType;
  readonly milliHz: number;
  readonly grid: number;
  readonly gain10: number;
  readonly q100: number;

  constructor(type: EqBandType, milliHz: number, grid: number, gain10: number, q100: number) {
    this.type = type;
    this.milliHz = milliHz;
    this.grid = grid;
    this.gain10 = gain10;
    this.q100 = q100;
  }
}

/** `EqGain` (EqRows.kt:14): one band's gain, in grid steps and tenths of a dB. */
export class EqGain {
  readonly grid: number;
  readonly gain10: number;

  constructor(grid: number, gain10: number) {
    this.grid = grid;
    this.gain10 = gain10;
  }
}

/** `EqRow` (EqRows.kt:16): one row of a pivot. */
export class EqRow {
  readonly kind: EqKind;
  readonly value: string;
  readonly band: number;
  readonly title: string | null;

  constructor(kind: EqKind, value: string = '', band: number = -1, title: string | null = null) {
    this.kind = kind;
    this.value = value;
    this.band = band;
    this.title = title;
  }
}

/** `EqChoice` (EqRows.kt:18): one word of a row's chooser. */
export class EqChoice {
  readonly key: string;
  readonly label: string;

  constructor(key: string, label: string) {
    this.key = key;
    this.label = label;
  }
}

/** `EqPivot` (EqRows.kt:20-34): one pivot of an EQ page and everything its rows read. */
export class EqPivot {
  readonly slot: string;
  readonly name: string;
  readonly rows: EqRow[];
  readonly preamp10: number;
  readonly bands: EqBand[];
  readonly autoPreamp10: number;
  readonly gains: EqGain[];
  readonly types: EqBandType[];
  readonly headset: string | null;
  readonly peak: string | null;
  readonly target: number | null;
  readonly levels: EqLevels | null;
  readonly correction: boolean;

  constructor(slot: string, name: string, rows: EqRow[], preamp10: number = 0,
    bands: EqBand[] = [], autoPreamp10: number = 0, gains: EqGain[] = [],
    types: EqBandType[] = EQ_BAND_TYPES, headset: string | null = null, peak: string | null = null,
    target: number | null = null, levels: EqLevels | null = null, correction: boolean = false) {
    this.slot = slot;
    this.name = name;
    this.rows = rows;
    this.preamp10 = preamp10;
    this.bands = bands;
    this.autoPreamp10 = autoPreamp10;
    this.gains = gains;
    this.types = types;
    this.headset = headset;
    this.peak = peak;
    this.target = target;
    this.levels = levels;
    this.correction = correction;
  }
}

/** `EqOutcome` (EqRows.kt:36): what an edit answers with. */
export enum EqOutcome {
  Done,
  Refused,
  Stale,
  NoSpace,
  NameTaken,
  NameNotAllowed,
  Failed,
}

/** `EqSaved` (EqRows.kt:38): what a save answers with. */
export class EqSaved {
  readonly outcome: EqOutcome;
  readonly name: string;

  constructor(outcome: EqOutcome, name: string) {
    this.outcome = outcome;
    this.name = name;
  }
}

/** `EqSnap` (EqRows.kt:40): a snapshot of one slot, whatever the app keeps in it. */
export interface EqSnap {
}

/** `EqEntry` (EqRows.kt:42-55): what the entry ask shows, and what it answers. */
export class EqEntry {
  readonly title: string;
  readonly start: string;
  readonly text: boolean;
  readonly extras: string;
  readonly unit: string;
  readonly decimals: number;
  readonly min: number;
  readonly max: number;
  readonly refusal: (s: string) => string | null;
  readonly done: (s: string) => void;
  readonly reopen: boolean;
  readonly adjust: boolean;

  constructor(title: string, start: string, text: boolean, extras: string, unit: string,
    decimals: number, min: number, max: number, refusal: (s: string) => string | null,
    done: (s: string) => void, reopen: boolean = false, adjust: boolean = false) {
    this.title = title;
    this.start = start;
    this.text = text;
    this.extras = extras;
    this.unit = unit;
    this.decimals = decimals;
    this.min = min;
    this.max = max;
    this.refusal = refusal;
    this.done = done;
    this.reopen = reopen;
    this.adjust = adjust;
  }
}

/**
 * `EqRows` (EqRows.kt:57-103): the data source an EQ page reads its pivots from
 * and sends its edits to.
 *
 * The original's default members: `mode` / `save` / `resetCustom` / `delete` /
 * `rename` / `gain` / `update` answer `EqOutcome.Refused`, `renameRefusal` answers
 * null, `import` / `export` do nothing and `hasEntry` answers true. Its eleven
 * `suspend` members are plain calls here.
 */
export interface EqRows {
  /** `pivots: State<List<EqPivot>>`: the pivots and their rows, right now. */
  pivots(): EqPivot[];

  choices(slot: string, kind: EqKind): EqChoice[];

  current(slot: string, kind: EqKind): string | null;

  entry(e: EqEntry): boolean;

  on(slot: string, on: boolean): EqOutcome;

  mode(slot: string, graphic: boolean): EqOutcome;

  pick(slot: string, kind: EqKind, key: string): EqOutcome;

  save(slot: string): EqSaved;

  resetCustom(slot: string): EqOutcome;

  delete(slot: string, key: string): EqOutcome;

  renameRefusal(slot: string, key: string, name: string): string | null;

  rename(slot: string, key: string, name: string): EqOutcome;

  import(slot: string): void;

  export(slot: string): void;

  preamp(slot: string, preamp10: number): EqOutcome;

  band(slot: string, band: number, field: EqField, value: number): EqOutcome;

  gain(slot: string, band: number, gain10: number): EqOutcome;

  add(slot: string, band: EqBand): EqOutcome;

  remove(slot: string): EqOutcome;

  update(slot: string, name: string): EqOutcome;

  hasEntry(slot: string): boolean;

  snapshot(slot: string): EqSnap;

  restore(slot: string, snap: EqSnap): EqOutcome;
}

/** `CAP_OFF` (EqRows.kt:105): the level the engine reports when the EQ is off. */
export const CAP_OFF: number = 2;

/** `eqOff` (EqRows.kt:107): is the EQ off, as the levels say it? */
export function eqOff(l: EqLevels, correction: boolean): boolean {
  return l.level === CAP_OFF || (l.level === 1 && !correction);
}

/** `eqLevelRows` (EqRows.kt:109-115): the rows with the level rows spliced in. */
export function eqLevelRows(rows: EqRow[], levels: EqLevels | null, on: boolean,
  listed: boolean): EqRow[] {
  if (levels === null) {
    return rows;
  }
  const head: EqRow[] = (levels.level === 1 || levels.level === CAP_OFF || levels.corrected ||
    (levels.dop && on && listed)) ? [new EqRow(EqKind.Total)] : [];
  let at = -1;
  for (let i = 0; i < rows.length; i++) {
    if (rows[i].kind === EqKind.Preamp) {
      at = i;
      break;
    }
  }
  if (at < 0) {
    return rows.concat(head);
  }
  const peak: EqRow[] = (on && listed) ? [new EqRow(EqKind.Peak)] : [];
  return rows.slice(0, at + 1).concat(head).concat(peak).concat(rows.slice(at + 1));
}
