// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/eq/EqRowsPane.kt
// (GPL-3.0-or-later) — the pane that reads, measures and draws an EQ page's rows.
//
// What this file is. `EqRowsPane` turns the app's `EqRows` into the pivots and
// lines the host shows, measures each line into an ink, draws it, keeps the
// per-row enter animation, and answers what a tap or a hold does — the choosers,
// the preset dialogs, the adjust overlay and the band field sheet.
//
// What is ported here, and what is not. Everything in the file: the declarations
// (`fieldTitles`, `EqPaneLine`, `TitleInk`, `EqRowInk`, `Run`, `Opened`, `eqKey`)
// and `EqRowsPane` with all of its members — `pivots`, `pivotNamed`, `pivotOf`,
// `gen`, `titleOf`, `valueOf`, `totalText`, `peakText`, `peakLine`, `linesOf`,
// `keysOf`, `listed`, `numberOf`, `shownText`, `ink`, `line`, `enter`, `moving`,
// `rest`, `opened`, `cut`, `left`, `settle`, `send`, `showSheet`, `tap`, `hold`,
// `pick`, `add`, `remove`, `presetOf`, `delete`, `update`, `reset`, `rename`,
// `sendNumber`, `valueEntry` — plus the two inner classes `PaneAdjust` and
// `BandSheet`. Nothing is wired: no page opens an EQ page, and the port has no
// host to answer `EqActs`.
//
// Fidelity notes.
//   * `derivedStateOf` / `mutableStateMapOf` / `mutableStateOf` become a method
//     and plain maps and fields: the port redraws from one frame callback, so
//     there is no snapshot to notify.
//   * `DrawScope.line(line, ink, look, glow, rec, name)` draws on the port's
//     `drawing.Canvas` and drops the recorder's two arguments, the way every
//     other painter here does; `size.width` is `canvas.getWidth()`.
//   * `GlowText` is the port's `HomeGlowText`, which carries the same four
//     numbers (`kit/home/Home.ets`).
//   * `m.text.word(text, role, style, fonts, density, covers, hanMinPx)` is
//     `EqMeasure.word(text, role)`: the measure's `titleStyle` / `lightStyle` /
//     `boldStyle` are not constructor fields in the port, so the bold value role
//     is rebuilt here from `Roles.settingsValue` and `m.accentOff`, the way
//     `SettingStyle` builds its `boldFace`.
//   * `Color` is an ARGB `number`, as everywhere else in the port.
//   * `List` equality (`bold == light`) is `sameLines`, an element-wise compare.
//   * `kind.name` is the enum's own name through ArkTS's reverse mapping, the
//     same string Kotlin's `name` is.
//   * `(h - asc - desc) / HALF` is integer division in Kotlin, `Math.trunc` here.
//   * `getOrNull` is the one helper the original's `?.let { … } ?: ""` reads need,
//     since ArkTS has no bounds-checked list read.
//   * `inner class` has no ArkTS counterpart: `PaneAdjust` and `BandSheet` are
//     file-private classes holding the pane, so the pane members they read
//     (`header`, `rows`, `pivotOf`, `gen`, `numberOf`, `peakLine`, `send`,
//     `sendNumber`, `valueEntry`, `watch`) are public rather than private.
//   * `acts.launch { … }` and `snapshotFlow { … }.first { … }` /
//     `.takeWhile { }.collect { }` have no coroutine here. `send` runs its block
//     through `acts.launch` as a plain call, and the three waits (`showSheet`
//     :365-372, `add` :469, `BandSheet.adjust` :734-736) become watchers: each
//     runs once when it is made and again on every `pump()`, which `pivots()` and
//     `moving(now)` call. The pump stands in for the frame a snapshot change would
//     have woken (`kit/motion/OverlayFrame.ets`).
//   * `lateinit var snap` / `lateinit var saved` are nullable fields; `saved` is
//     read back with a cast, which is what the original's `lateinit` guarantees.
//   * `Pair<String, String>` (`presetOf`) is the file-private `PresetRef`.
//   * `EqField.entries` / `EqBandType.entries` are `EQ_FIELDS` / `EQ_BAND_TYPES`,
//     and `.ordinal` is `EQ_BAND_TYPES.indexOf(…)`.
//   * `b.copy(...)` is `new EqBand(...)`.
//   * `rows::entry` is an arrow function; `line as? EqPaneLine` is an
//     `instanceof` test plus a cast.

import { drawing } from '@kit.ArkGraphics2D';
import { EqLevels } from '../../api/Engine';
import { Tok } from '../../../gen/Tok';
import { Accent } from '../../Accent';
import { alpha255 } from '../../Alpha';
import { Edges } from '../../Edges';
import { Metrics, Role, Roles, px } from '../../Fonts';
import { HomeGlowText } from '../../home/Home';
import { pen64, pen64Px, penFloor, penPx } from '../../Layout';
import { Curves } from '../../motion/Curves';
import { Ink } from '../../np/NpDraw';
import { RowGlow, pressGlow } from '../../RowsPaint';
import { titleLines, valueLines, wideLine } from '../../SettingRows';
import { clipped } from '../../stack/MoveTypes';
import { drawWord } from '../../text/Draw';
import { Word } from '../../text/Words';
import { RowPivot, SettingSheet } from '../music/settings/SettingsModel';
import { MenuForm } from '../../Menu';
import { AdjustCol, AdjustHit, AdjustHud, FieldPress, FieldSheet } from '../../np/AdjustHud';
import { ENTRY_MAX, NAME_MAX } from '../host/TypedEntry';
import {
  EqActs, EqInk, EqLine, EqLook, EqMeasure, EqPane, EqRowAdjust, RowEnter,
} from './EqPage';
import {
  CAP_OFF, EQ_BAND_TYPES, EqBand, EqBandType, EqChoice, EqEntry, EqField, EqKind, EqOutcome,
  EqPivot, EqRow, EqRows, EqSaved, EqSnap, eqOff,
} from './EqRows';
import {
  FRESH_BAND, digitsOf, eqAtEnd, eqBandText, eqCapText, eqEntryText, eqFreqText, eqGainText,
  eqGridMilliHz, eqGridOf, eqParse, eqQText, eqRangeText, eqStepFreq, eqStepGain, eqStepQ, eqTypeText,
} from './EqText';

const HALF = 2;
const ON = 'on';
const OFF = 'off';
const PARAMETRIC = 'parametric';
const GRAPHIC = 'graphic';
const TYPE_VALUE = 'type value';
const DELETE_ASK = 'delete preset?';
const DELETE = 'delete preset';
const KEEP = 'keep preset';
const UPDATE_ASK = 'update preset?';
const UPDATE = 'update preset';
const RENAME = 'rename preset';
const TOO_MANY = 'too many presets';
const RESET_ASK = 'reset custom?';
const RESET = 'reset custom';
const KEEP_CUSTOM = 'keep custom';
const NAME_TAKEN = 'name taken';
const NAME_NOT_ALLOWED = 'name not allowed';
const NOT_SAVED = 'preset not saved';
const NOT_RENAMED = 'preset not renamed';
const NOT_DELETED = 'preset not deleted';
const GAIN = 'gain';
const PEAK_GAIN = 'peak gain';
const EQ_OFF_AT = 'eq off at';
const EQ_OFF_DOP = 'eq off for dop';
const DOP_TRIM10 = -5;

/** `EqField.entries`: every field a band sheet edits, in declaration order. */
const EQ_FIELDS: EqField[] = [EqField.Type, EqField.Freq, EqField.Gain, EqField.Q];

/** `fieldTitles` (EqRowsPane.kt:76): the four fields a band sheet edits. */
const fieldTitles: string[] = ['type', 'frequency', GAIN, 'q'];

/** `fr`: round to float32, so Float arithmetic matches Kotlin's step by step. */
function f(v: number): number {
  return Math.fround(v);
}

/** `getOrNull`: the element at `i`, or null outside the list. */
function getOrNull<T>(list: T[], i: number): T | null {
  return i >= 0 && i < list.length ? list[i] : null;
}

/** `bold == light`: two line lists are equal element by element. */
function sameLines(a: string[], b: string[]): boolean {
  if (a.length !== b.length) {
    return false;
  }
  for (let i = 0; i < a.length; i++) {
    if (a[i] !== b[i]) {
      return false;
    }
  }
  return true;
}

/** `EqPaneLine` (EqRowsPane.kt:78-85): one line of an EQ page, as the pane built it. */
export class EqPaneLine implements EqLine {
  readonly key: string;
  readonly kind: EqKind;
  readonly band: number;
  readonly title: string;
  readonly value: string;
  readonly bandValue: EqBand | null;

  constructor(key: string, kind: EqKind, band: number, title: string, value: string,
    bandValue: EqBand | null) {
    this.key = key;
    this.kind = kind;
    this.band = band;
    this.title = title;
    this.value = value;
    this.bandValue = bandValue;
  }
}

/** `TitleInk` (EqRowsPane.kt:87): a row's title words, their baselines and its width. */
export class TitleInk {
  readonly words: Word[];
  readonly base: number[];
  readonly wide64: number;

  constructor(words: Word[], base: number[], wide64: number) {
    this.words = words;
    this.base = base;
    this.wide64 = wide64;
  }
}

/** `EqRowInk` (EqRowsPane.kt:89-102): everything one EQ row draws, measured. */
export class EqRowInk implements EqInk {
  readonly height: number;
  readonly ppu: number;
  readonly title: TitleInk;
  readonly editTitle: TitleInk;
  readonly titleX64: number;
  readonly titlePx: number;
  readonly gap: number;
  readonly value: Word[];
  readonly edit: Word[];
  readonly right64: number;
  readonly valueBase: number[];
  readonly accent: number;

  constructor(height: number, ppu: number, title: TitleInk, editTitle: TitleInk, titleX64: number,
    titlePx: number, gap: number, value: Word[], edit: Word[], right64: number,
    valueBase: number[], accent: number) {
    this.height = height;
    this.ppu = ppu;
    this.title = title;
    this.editTitle = editTitle;
    this.titleX64 = titleX64;
    this.titlePx = titlePx;
    this.gap = gap;
    this.value = value;
    this.edit = edit;
    this.right64 = right64;
    this.valueBase = valueBase;
    this.accent = accent;
  }
}

/** `Run` (EqRowsPane.kt:104): the keys that entered together, and when. */
class Run {
  readonly keys: Set<string>;
  readonly at: number;

  constructor(keys: Set<string>, at: number) {
    this.keys = keys;
    this.at = at;
  }
}

/** `Opened` (EqRowsPane.kt:106): the sheet this pane has open, and who opened it. */
class Opened {
  readonly pivot: string;
  readonly slot: string;
  readonly acts: EqActs;

  constructor(pivot: string, slot: string, acts: EqActs) {
    this.pivot = pivot;
    this.slot = slot;
    this.acts = acts;
  }
}

/** `eqKey` (EqRowsPane.kt:108): the key a row answers to. */
export function eqKey(slot: string, kind: EqKind, band: number = -1): string {
  const n = EqKind[kind];
  return (kind === EqKind.Band || kind === EqKind.Gain) ? `${slot}:${n}:${band}` : `${slot}:${n}`;
}

/** `presetOf`'s `Pair<String, String>`: a preset's key and the name it shows. */
class PresetRef {
  readonly key: string;
  readonly name: string;

  constructor(key: string, name: string) {
    this.key = key;
    this.name = name;
  }
}

/**
 * `PaneAdjust` (EqRowsPane.kt:564-654): the adjust overlay one preamp / gain row drives.
 *
 * The original is an `inner class`; ArkTS has none, so this is a file-private
 * class holding the pane. The original's `RowAdjust.key(d)` is not ported: the
 * port's `EqRowAdjust` has no such member (`EqPage.ets`).
 */
class PaneAdjust implements EqRowAdjust {
  private readonly pane: EqRowsPane;
  private readonly name: string;
  private readonly slot: string;
  private readonly l: EqPaneLine;
  readonly hud: AdjustHud;
  private readonly end: (ok: boolean) => void;
  private readonly acts: EqActs;
  readonly key: string;
  private readonly pre: boolean;
  private snap: EqSnap | null = null;
  private done: boolean = false;

  constructor(pane: EqRowsPane, name: string, slot: string, l: EqPaneLine, hud: AdjustHud,
    end: (ok: boolean) => void, acts: EqActs) {
    this.pane = pane;
    this.name = name;
    this.slot = slot;
    this.l = l;
    this.hud = hud;
    this.end = end;
    this.acts = acts;
    this.key = l.key;
    this.pre = l.kind === EqKind.Preamp;
  }

  private here(): EqPivot | null {
    return this.pane.pivotOf(this.slot);
  }

  private cols(v: number): AdjustCol[] {
    return [new AdjustCol(eqEntryText(EqField.Gain, v), this.pre ? 'preamp db' : 'gain db',
      !eqAtEnd(EqField.Gain, this.pre, v, 1), !eqAtEnd(EqField.Gain, this.pre, v, -1))];
  }

  private line2(p: EqPivot, v: number): string {
    if (this.pre && p.peak !== null) {
      return p.peak;
    }
    const peak = this.pre ? this.pane.peakLine(p) : '';
    return peak.length > 0 ? peak : `${this.l.title} ${eqGainText(v, !this.pre)}`;
  }

  open(now: number): boolean {
    const p = this.pane.pivotOf(this.slot);
    if (p === null) {
      return false;
    }
    const v = this.pane.numberOf(p, this.l);
    if (v === null) {
      return false;
    }
    this.snap = this.pane.rows.snapshot(this.slot);
    this.hud.open(now, this.cols(v), `${this.pane.header} ${p.name}`, this.line2(p, v));
    return true;
  }

  tap(h: number): void {
    let d: number;
    if (h === AdjustHit.Exit) {
      this.end(false);
      return;
    } else if (h === AdjustHit.Up0) {
      d = 1;
    } else if (h === AdjustHit.Down0) {
      d = -1;
    } else {
      return;
    }
    this.step(d, false);
  }

  /** `key(d)` (EqRowsPane.kt:608-612), as the interface's `keyPress`. */
  keyPress(d: number): boolean {
    if (!this.hud.shown || this.hud.hiding) {
      return false;
    }
    this.step(d, true);
    return true;
  }


  private step(d: number, coarse: boolean): void {
    const p = this.here();
    if (p === null) {
      return;
    }
    const v = this.pane.numberOf(p, this.l);
    if (v === null) {
      return;
    }
    const n = eqStepGain(v, d, this.pre, coarse);
    if (n === v) {
      return;
    }
    this.pane.sendNumber(this.acts, this.name, this.slot, this.l, n);
    this.hud.set(this.cols(n), this.line2(p, n));
  }

  back(): void {
    this.revert();
    this.end(false);
  }

  number(side: number): boolean {
    if (!this.pane.rows.hasEntry(this.slot)) {
      return false;
    }
    const e = this.pane.valueEntry(this.name, this.slot, this.l, this.acts);
    if (e === null) {
      return false;
    }
    this.end(true);
    return this.pane.rows.entry(e);
  }

  revert(): void {
    const s = this.snap;
    if (s === null) {
      return;
    }
    this.pane.send(this.acts, this.name, false, (): EqOutcome => this.pane.rows.restore(this.slot, s));
  }

  finish(): void {
    this.done = true;
  }

  landed(): void {
    if (this.done) {
      return;
    }
    const p = this.here();
    const v = p === null ? null : this.pane.numberOf(p, this.l);
    if (p === null || v === null) {
      this.done = true;
      this.end(false);
      return;
    }
    this.hud.set(this.cols(v), this.line2(p, v));
  }
}

/**
 * `BandSheet` (EqRowsPane.kt:656-850): the field sheet one band row opens.
 *
 * The original is an `inner class`; ArkTS has none, so this is a file-private
 * class holding the pane.
 */
class BandSheet implements FieldSheet {
  private readonly pane: EqRowsPane;
  private readonly name: string;
  private readonly slot: string;
  private readonly n: number;
  private readonly acts: EqActs;
  readonly hud: AdjustHud = new AdjustHud();
  private live: number = -1;
  private snap: EqSnap | null = null;
  private last: EqBand | null = null;
  private readonly gen0: number;

  constructor(pane: EqRowsPane, name: string, slot: string, n: number, acts: EqActs) {
    this.pane = pane;
    this.name = name;
    this.slot = slot;
    this.n = n;
    this.acts = acts;
    this.gen0 = pane.gen(name);
  }

  title(): string {
    return (this.n + 1).toString();
  }

  items(): string[] {
    return fieldTitles;
  }

  private band(): EqBand | null {
    const p = this.pane.pivotOf(this.slot);
    const b = p === null ? null : getOrNull(p.bands, this.n);
    if (b !== null) {
      this.last = b;
    }
    return b;
  }

  private fieldOf(i: number): EqField {
    return EQ_FIELDS[i];
  }

  private numberOf(b: EqBand, f: EqField): number {
    switch (f) {
      case EqField.Type:
        return EQ_BAND_TYPES.indexOf(b.type);
      case EqField.Freq:
        return b.milliHz;
      case EqField.Gain:
        return b.gain10;
      default:
        return b.q100;
    }
  }

  private sendField(f: EqField, v: number): void {
    this.pane.send(this.acts, this.name, false,
      (): EqOutcome => this.pane.rows.band(this.slot, this.n, f, v));
  }

  private bandWith(b: EqBand, f: EqField, v: number): EqBand {
    switch (f) {
      case EqField.Type:
        return new EqBand(EQ_BAND_TYPES[v], b.milliHz, b.grid, b.gain10, b.q100);
      case EqField.Freq:
        return new EqBand(b.type, v, eqGridOf(v), b.gain10, b.q100);
      case EqField.Gain:
        return new EqBand(b.type, b.milliHz, b.grid, v, b.q100);
      default:
        return new EqBand(b.type, b.milliHz, b.grid, b.gain10, v);
    }
  }

  values(): string[] {
    const b = this.band();
    const shown = b !== null ? b : this.last;
    if (shown === null) {
      return fieldTitles.map((_t: string): string => '');
    }
    return [eqTypeText(shown.type, false), eqFreqText(shown.milliHz, shown.grid),
      eqGainText(shown.gain10, true), eqQText(shown.q100)];
  }

  mixed(): boolean[] {
    return [];
  }

  field(): number {
    return this.live;
  }

  press(i: number): FieldPress {
    const b = this.band();
    if (b === null) {
      return FieldPress.None;
    }
    const f = this.fieldOf(i);
    this.snap = this.pane.rows.snapshot(this.slot);
    this.live = i;
    if (f !== EqField.Type) {
      return FieldPress.Field;
    }
    const p = this.pane.pivotOf(this.slot);
    const types = p === null ? EQ_BAND_TYPES : p.types;
    const at = types.indexOf(b.type);
    return FieldPress.choice(new SettingSheet(MenuForm.Sheet, fieldTitles[0],
      types.map((t: EqBandType): string => eqTypeText(t, false)), [], [], 0, false, -1,
      at < 0 ? Math.min(1, types.length - 1) : at, at, true));
  }

  pickLive(i: number): void {
    this.endField();
  }

  choose(i: number): void {
    const p = this.pane.pivotOf(this.slot);
    const t = p === null ? null : getOrNull(p.types, i);
    const b = this.band();
    if (t !== null && b !== null && t !== b.type) {
      this.sendField(EqField.Type, EQ_BAND_TYPES.indexOf(t));
    }
    this.live = -1;
  }

  private cols(f: EqField, v: number): AdjustCol[] {
    const label = f === EqField.Freq ? 'frequency hz' : (f === EqField.Gain ? 'gain db' : 'q');
    return [new AdjustCol(eqEntryText(f, v), label, !eqAtEnd(f, false, v, 1),
      !eqAtEnd(f, false, v, -1))];
  }

  adjust(now: number): boolean {
    if (this.live < 1 || this.hud.shown) {
      return false;
    }
    const b = this.band();
    if (b === null) {
      return false;
    }
    const i = this.live;
    const f = this.fieldOf(i);
    this.hud.open(now, this.cols(f, this.numberOf(b, f)), `band ${this.n + 1}`, eqBandText(b));
    this.pane.watch((): boolean => {
      if (!(this.hud.shown && this.live === i)) {
        return true;
      }
      const v = this.band();
      if (v !== null) {
        this.hud.set(this.cols(f, this.numberOf(v, f)), eqBandText(v));
      }
      return false;
    });
    return true;
  }

  tap(h: number): void {
    let d: number;
    if (h === AdjustHit.Exit) {
      this.endField();
      return;
    } else if (h === AdjustHit.Up0) {
      d = 1;
    } else if (h === AdjustHit.Down0) {
      d = -1;
    } else {
      return;
    }
    this.step(d, false);
  }

  key(d: number): boolean {
    if (!this.hud.shown || this.hud.hiding) {
      return false;
    }
    this.step(d, true);
    return true;
  }

  private step(d: number, coarse: boolean): void {
    const b = this.band();
    if (b === null || this.live < 1) {
      return;
    }
    const f = this.fieldOf(this.live);
    const v = this.numberOf(b, f);
    let next: number;
    if (f === EqField.Freq) {
      next = eqStepFreq(b.milliHz, b.grid, d, coarse);
    } else if (f === EqField.Gain) {
      next = eqStepGain(v, d, false, coarse);
    } else {
      next = eqStepQ(v, d, coarse);
    }
    if (next === v) {
      return;
    }
    this.sendField(f, next);
    this.hud.set(this.cols(f, next), eqBandText(this.bandWith(b, f, next)));
  }

  private endField(): void {
    this.live = -1;
    this.hud.dismiss();
  }

  private drop(): void {
    if (this.live < 0) {
      return;
    }
    const s = this.snap;
    if (s !== null) {
      this.pane.send(this.acts, this.name, false,
        (): EqOutcome => this.pane.rows.restore(this.slot, s));
    }
    this.endField();
  }

  back(): boolean {
    if (this.live < 0) {
      return false;
    }
    this.drop();
    return true;
  }

  typed(i: number): boolean {
    return this.pane.rows.hasEntry(this.slot) && i >= 1 && i < fieldTitles.length;
  }

  private entryFor(i: number, adjust: boolean): EqEntry | null {
    const b = this.band();
    if (b === null) {
      return null;
    }
    const f = this.fieldOf(i);
    return new EqEntry(
      fieldTitles[i],
      eqEntryText(f, this.numberOf(b, f)),
      false,
      f === EqField.Gain ? '-.' : (f === EqField.Q ? '.' : ''),
      f === EqField.Freq ? 'hz' : (f === EqField.Gain ? 'db' : ''),
      digitsOf(f),
      1,
      ENTRY_MAX,
      (s: string): string | null => eqParse(f, false, s) === null ? eqRangeText(f, false) : null,
      (text: string): void => {
        const v = eqParse(f, false, text);
        if (v !== null && this.band() !== null && this.pane.gen(this.name) === this.gen0) {
          this.sendField(f, v);
        }
      },
      true,
      adjust,
    );
  }

  hold(i: number): boolean {
    this.drop();
    const e = this.entryFor(i, false);
    return e !== null && this.pane.rows.entry(e);
  }

  holdNumber(): boolean {
    if (!this.hud.shown) {
      return false;
    }
    const i = this.live;
    this.endField();
    const e = this.entryFor(i, true);
    return e !== null && this.pane.rows.entry(e);
  }

  scrim(): boolean {
    if (this.live < 0) {
      return false;
    }
    this.drop();
    return true;
  }

  gone(): boolean {
    const p = this.pane.pivotOf(this.slot);
    return p === null || this.n >= p.bands.length;
  }

  dismiss(): void {
    this.drop();
    this.hud.dismiss();
  }
}

/**
 * `EqRowsPane` (EqRowsPane.kt:110): an EQ page's pane.
 */
export class EqRowsPane implements EqPane {
  readonly header: string;
  readonly rows: EqRows;
  private readonly owed: Map<string, Set<string>> = new Map<string, Set<string>>();
  private readonly runs: Map<string, Run> = new Map<string, Run>();
  private readonly gens: Map<string, number> = new Map<string, number>();
  private ppu: number = 0;
  private open: Opened | null = null;
  private cuts: number = 0;
  private watchers: Array<() => boolean> = [];

  constructor(header: string, rows: EqRows) {
    this.header = header;
    this.rows = rows;
  }

  /** `pivots` (EqRowsPane.kt:111): the pivots and their lines, right now. */
  pivots(): RowPivot<EqLine>[] {
    this.pump();
    const ps = this.rows.pivots();
    const out: RowPivot<EqLine>[] = [];
    for (let i = 0; i < ps.length; i++) {
      out.push(new RowPivot<EqLine>(ps[i].name, this.linesOf(ps[i])));
    }
    return out;
  }

  private pivotNamed(name: string): EqPivot | null {
    const ps = this.rows.pivots();
    for (let i = 0; i < ps.length; i++) {
      if (ps[i].name === name) {
        return ps[i];
      }
    }
    return null;
  }

  pivotOf(slot: string): EqPivot | null {
    const ps = this.rows.pivots();
    for (let i = 0; i < ps.length; i++) {
      if (ps[i].slot === slot) {
        return ps[i];
      }
    }
    return null;
  }

  gen(name: string): number {
    const g = this.gens.get(name);
    return g === undefined ? 0 : g;
  }

  private titleOf(p: EqPivot, r: EqRow): string {
    if (r.title !== null) {
      return r.title;
    }
    switch (r.kind) {
      case EqKind.On:
        return this.header;
      case EqKind.Mode:
        return 'mode';
      case EqKind.Profile:
        return 'profile';
      case EqKind.Preset:
        return 'preset';
      case EqKind.SavePreset:
        return 'save preset';
      case EqKind.DeletePreset:
        return DELETE;
      case EqKind.RenamePreset:
        return RENAME;
      case EqKind.ExportPreset:
        return 'export preset';
      case EqKind.Import:
        return 'import';
      case EqKind.Preamp:
      case EqKind.AutoPreamp:
        return 'preamp';
      case EqKind.Total:
        return 'total';
      case EqKind.Peak:
        return PEAK_GAIN;
      case EqKind.Band:
        return (r.band + 1).toString();
      case EqKind.Gain: {
        const g = getOrNull(p.gains, r.band);
        return g === null ? '' : eqFreqText(eqGridMilliHz(g.grid), g.grid);
      }
      case EqKind.AddBand:
        return 'add band';
      case EqKind.RemoveBand:
        return 'remove band';
      case EqKind.ResetCustom:
        return RESET;
      case EqKind.UpdatePreset:
        return UPDATE;
      default:
        return '';
    }
  }

  private valueOf(p: EqPivot, r: EqRow): string {
    switch (r.kind) {
      case EqKind.Preamp:
        return eqGainText(p.preamp10, false);
      case EqKind.AutoPreamp:
        return eqGainText(p.autoPreamp10, false);
      case EqKind.Band: {
        const b = getOrNull(p.bands, r.band);
        return b === null ? '' : eqBandText(b);
      }
      case EqKind.Gain: {
        const g = getOrNull(p.gains, r.band);
        return g === null ? '' : eqGainText(g.gain10, true);
      }
      case EqKind.RemoveBand:
        return p.bands.length.toString();
      case EqKind.Total: {
        const l = p.levels;
        return l === null ? r.value : this.totalText(p, l);
      }
      case EqKind.Peak: {
        const l = p.levels;
        return l === null ? r.value : this.peakText(l);
      }
      default:
        return r.value;
    }
  }

  private totalText(p: EqPivot, l: EqLevels): string {
    if (eqOff(l, p.correction)) {
      return `${EQ_OFF_AT} ${eqCapText(l)}`;
    }
    if (l.dop) {
      return EQ_OFF_DOP;
    }
    if (l.level === 1) {
      return eqGainText(p.preamp10, false);
    }
    return l.preamp10 === null ? '' : eqGainText(l.preamp10, false);
  }

  private peakText(l: EqLevels): string {
    if (l.level === CAP_OFF) {
      return eqGainText(0, true);
    }
    if (l.level === 1) {
      return l.alonePeak10 === null ? '' : eqGainText(l.alonePeak10, true);
    }
    if (l.dop) {
      return eqGainText(DOP_TRIM10 * l.dopTrim, true);
    }
    return l.peak10 === null ? '' : eqGainText(l.peak10, true);
  }

  peakLine(p: EqPivot): string {
    const l = p.levels;
    if (l === null) {
      return '';
    }
    if (!p.rows.some((r: EqRow): boolean => r.kind === EqKind.Peak)) {
      return '';
    }
    if (eqOff(l, p.correction)) {
      return this.totalText(p, l);
    }
    const v = this.peakText(l);
    return v.length === 0 ? '' : `${PEAK_GAIN} ${v}`;
  }

  private linesOf(p: EqPivot): EqPaneLine[] {
    const out: EqPaneLine[] = [];
    for (let i = 0; i < p.rows.length; i++) {
      const r = p.rows[i];
      out.push(new EqPaneLine(eqKey(p.slot, r.kind, r.band), r.kind, r.band, this.titleOf(p, r),
        this.valueOf(p, r), r.kind === EqKind.Band ? getOrNull(p.bands, r.band) : null));
    }
    return out;
  }

  private keysOf(name: string): Set<string> {
    const out = new Set<string>();
    const p = this.pivotNamed(name);
    if (p === null) {
      return out;
    }
    for (let i = 0; i < p.rows.length; i++) {
      out.add(eqKey(p.slot, p.rows[i].kind, p.rows[i].band));
    }
    return out;
  }

  private listed(p: EqPivot, l: EqPaneLine): boolean {
    return p.rows.some((r: EqRow): boolean => r.kind === l.kind && r.band === l.band);
  }

  numberOf(p: EqPivot, l: EqPaneLine): number | null {
    if (!this.listed(p, l)) {
      return null;
    }
    if (l.kind === EqKind.Preamp) {
      return p.preamp10;
    }
    if (l.kind === EqKind.Gain) {
      const g = getOrNull(p.gains, l.band);
      return g === null ? null : g.gain10;
    }
    return null;
  }

  private shownText(p: EqPaneLine, m: EqMeasure): string {
    const b = p.bandValue;
    if (p.kind === EqKind.Band && b !== null) {
      return eqBandText(b);
    }
    if (p.value.length === 0) {
      return p.value;
    }
    const l = valueLines(m.rows, p.title, p.value, true);
    return l.length === HALF ? l[0] + '\n' + l[1] : p.value;
  }

  /** `ink` (EqRowsPane.kt:204-257): the line's measured ink. */
  ink(line: EqLine, m: EqMeasure): EqInk {
    const l = line as EqPaneLine;
    const s = m.s;
    const r = m.rows;
    this.ppu = s.ppu;
    const value = this.shownText(l, m);
    const lines: string[] = value.length === 0 ? [] : value.split('\n');
    const gap = px(Tok.eqValueGap, s.ppu);
    const split = (bold: boolean): string[] => {
      if (lines.length !== 1) {
        return [l.title];
      }
      const left = penFloor(r.right64 - r.value64(value, bold));
      const collides = (t: string): boolean => penFloor(r.left64 + r.title64(t)) + gap > left;
      if (!collides(l.title)) {
        return [l.title];
      }
      const tl = titleLines(r, l.title, [value], true);
      return collides(wideLine(r, tl)) ? [l.title] : tl;
    };
    const h = r.pitch;
    const asc = Metrics.ascent(r.titlePx);
    const desc = Metrics.descent(r.titlePx);
    const base = Math.trunc((h - asc - desc) / HALF) + asc;
    const titleInk = (tl: string[]): TitleInk => {
      const tpitch = tl.length < HALF ? 0 : px(Tok.settingsTitlePitch, s.ppu);
      const tbase = Math.trunc((h - asc - tpitch - desc) / HALF) + asc;
      const words: Word[] = [];
      const bases: number[] = [];
      for (let i = 0; i < tl.length; i++) {
        words.push(m.word(tl[i], Roles.pageRowTitle));
        bases.push(tbase + i * tpitch);
      }
      return new TitleInk(words, bases, r.left64 + r.title64(wideLine(r, tl)));
    };
    const light = split(false);
    const bold = split(true);
    const title = titleInk(light);
    let bases: number[];
    if (lines.length === HALF) {
      const vasc = Metrics.ascent(r.valuePx);
      const p = px(Tok.saverAlbumPitch, s.ppu);
      const b0 = Math.trunc((h - vasc - p - Metrics.descent(r.valuePx)) / HALF) + vasc;
      bases = [b0, b0 + p];
    } else {
      bases = [base];
    }
    const v = Roles.settingsValue;
    const boldRole = new Role(v.size, Accent.boldWeight(v.weight, m.accentOff), v.cased, v.alpha,
      v.tracking);
    const valueWords: Word[] = [];
    const editWords: Word[] = [];
    for (let i = 0; i < lines.length; i++) {
      valueWords.push(m.word(lines[i], Roles.settingsValue));
      editWords.push(m.word(lines[i], boldRole));
    }
    return new EqRowInk(h, s.ppu, title, sameLines(bold, light) ? title : titleInk(bold),
      r.left64, r.titlePx, gap, valueWords, editWords, r.right64, bases, m.accent);
  }

  /** `line` (EqRowsPane.kt:259-289): draw one line. */
  line(canvas: drawing.Canvas, line: EqLine, ink: EqInk, look: EqLook,
    glow: RowGlow | null): void {
    const k = ink as EqRowInk;
    const e = look.enter;
    const l = look.look;
    const shift = e.shift;
    const t = l.edit ? k.editTitle : k.title;
    if (glow !== null) {
      const texts: HomeGlowText[] = [];
      for (let i = 0; i < t.words.length; i++) {
        texts.push(new HomeGlowText(t.words[i], k.titleX64 + shift, t.base[i], k.titlePx));
      }
      const edges = new Edges(0, 0, Math.trunc(canvas.getWidth()), k.height);
      pressGlow(canvas, glow.glow, texts, edges, k.ppu, glow.level);
    }
    const tx = penPx(k.titleX64 + shift);
    const ta = f(l.title * e.alpha);
    const brush = new drawing.Brush();
    brush.setColor(Ink.WHITE);
    brush.setAlpha(alpha255(ta));
    canvas.attachBrush(brush);
    for (let i = 0; i < t.words.length; i++) {
      drawWord(canvas, brush, t.words[i], tx, t.base[i]);
    }
    canvas.detachBrush();
    if (k.value.length === 0) {
      return;
    }
    const words = l.edit ? k.edit : k.value;
    const color = l.edit ? k.accent : Ink.WHITE;
    const slot = penFloor(t.wide64 + shift) + k.gap;
    const va = f(l.value * e.alpha);
    clipped(canvas, slot, 0, canvas.getWidth(), k.height, (): void => {
      const b = new drawing.Brush();
      b.setColor(color);
      b.setAlpha(alpha255(va));
      canvas.attachBrush(b);
      for (let i = 0; i < words.length; i++) {
        const x = penPx(k.right64 + shift - pen64Px(words[i].width));
        drawWord(canvas, b, words[i], x, k.valueBase[i]);
      }
      canvas.detachBrush();
    });
  }

  /** `enter` (EqRowsPane.kt:291-303): how far a line has entered. */
  enter(pivot: string, line: EqLine, now: number): RowEnter {
    const o = this.owed.get(pivot);
    if (o !== undefined && !o.has(line.key)) {
      this.owed.delete(pivot);
      const owed: Set<string> = o;
      const added = new Set<string>();
      this.keysOf(pivot).forEach((k: string): void => {
        if (!owed.has(k)) {
          added.add(k);
        }
      });
      this.runs.set(pivot, new Run(added, now));
    }
    const run = this.runs.get(pivot);
    if (run === undefined || !run.keys.has(line.key)) {
      return RowEnter.Rest;
    }
    const t = f(f(now - run.at) / f(Tok.motion_listChange));
    if (t >= 1) {
      return RowEnter.Rest;
    }
    const a = Curves.easeOut.at(t < 0 ? 0 : t);
    return new RowEnter(a, pen64(f(f(1 - a) * f(Tok.motion_listChangeShift)), this.ppu));
  }

  /** `moving` (EqRowsPane.kt:305-308): is anything in the pane still moving? */
  moving(now: number): boolean {
    this.pump();
    const dead: string[] = [];
    this.runs.forEach((r: Run, k: string): void => {
      if (now - r.at >= Tok.motion_listChange) {
        dead.push(k);
      }
    });
    for (let i = 0; i < dead.length; i++) {
      this.runs.delete(dead[i]);
    }
    return this.runs.size > 0;
  }

  /** `rest` (EqPage.kt:70): the pane settled; the original's default is a no-op. */
  rest(now: number): void {
  }

  /** `opened` (EqRowsPane.kt:310-315): the page was opened. */
  opened(): void {
    const names: string[] = [];
    this.gens.forEach((_v: number, k: string): void => {
      names.push(k);
    });
    const ps = this.rows.pivots();
    for (let i = 0; i < ps.length; i++) {
      names.push(ps[i].name);
    }
    for (let i = 0; i < names.length; i++) {
      this.gens.set(names[i], this.gen(names[i]) + 1);
    }
    this.owed.clear();
    this.runs.clear();
    this.open = null;
  }

  /** `cut` (EqRowsPane.kt:317-319): one more cut gesture. */
  cut(): void {
    this.cuts++;
  }

  /** `left` (EqRowsPane.kt:321-329): the page left this pivot. */
  left(pivot: string): void {
    this.gens.set(pivot, this.gen(pivot) + 1);
    this.owed.delete(pivot);
    const o = this.open;
    if (o !== null && o.pivot === pivot) {
      this.open = null;
      o.acts.close();
    }
  }

  /** `settle` (EqRowsPane.kt:331-337): a write landed; which lines entered with it. */
  private settle(name: string, r: EqOutcome, now: number): void {
    const o = this.owed.get(name);
    this.owed.delete(name);
    if (r !== EqOutcome.Done) {
      this.runs.delete(name);
      return;
    }
    if (o === undefined) {
      return;
    }
    const owed: Set<string> = o;
    const added = new Set<string>();
    this.keysOf(name).forEach((k: string): void => {
      if (!owed.has(k)) {
        added.add(k);
      }
    });
    if (added.size > 0) {
      this.runs.set(name, new Run(added, now));
    }
  }

  /** `send` (EqRowsPane.kt:339-346): write through the app and settle the rows. */
  send(acts: EqActs, name: string, enters: boolean, call: () => EqOutcome,
    after?: (r: EqOutcome) => void): void {
    if (enters) {
      this.owed.set(name, this.keysOf(name));
    }
    acts.launch((): void => {
      const r = call();
      if (enters) {
        this.settle(name, r, acts.now());
      }
      if (r === EqOutcome.NoSpace) {
        acts.toast(TOO_MANY, '');
      }
      if (after !== undefined) {
        after(r);
      }
    });
  }

  /** `showSheet` (EqRowsPane.kt:348-374): show a sheet and keep it from outliving its pivot. */
  private showSheet(p: EqPivot, acts: EqActs, sheet: SettingSheet, pick: (i: number) => boolean,
    closed: () => void, keep: boolean = false): boolean {
    const o = new Opened(p.name, p.slot, acts);
    const shown = acts.sheet(sheet, (i: number): boolean => {
      const taken = pick(i);
      if (taken && this.open === o) {
        this.open = null;
      }
      return taken;
    }, (): void => {
      if (this.open === o) {
        this.open = null;
      }
      closed();
    }, keep);
    if (!shown) {
      return false;
    }
    this.open = o;
    this.watch((): boolean => {
      const still = this.open === o;
      const here = this.pivotOf(o.slot) !== null;
      if (still && here) {
        return false;
      }
      if (this.open === o) {
        this.open = null;
        o.acts.close();
      }
      return true;
    });
    return true;
  }

  /** `tap` (EqRowsPane.kt:376-411): what a tap on a line does. */
  tap(pivot: string, line: EqLine, acts: EqActs): boolean {
    if (!(line instanceof EqPaneLine)) {
      return false;
    }
    const l = line as EqPaneLine;
    const p = this.pivotNamed(pivot);
    if (p === null) {
      return false;
    }
    switch (l.kind) {
      case EqKind.On:
      case EqKind.Mode:
      case EqKind.Profile:
      case EqKind.Preset:
        return this.pick(p, l, acts);
      case EqKind.Preamp:
      case EqKind.Gain:
        return acts.adjust((hud: AdjustHud, end: (ok: boolean) => void): EqRowAdjust =>
          new PaneAdjust(this, p.name, p.slot, l, hud, end, acts));
      case EqKind.Band:
        return l.band >= 0 && l.band < p.bands.length &&
          acts.fields(new BandSheet(this, p.name, p.slot, l.band, acts));
      case EqKind.AddBand:
        this.add(p, acts);
        return true;
      case EqKind.RemoveBand:
        this.remove(p, acts);
        return true;
      case EqKind.SavePreset: {
        let saved: EqSaved | null = null;
        this.send(acts, p.name, false, (): EqOutcome => {
          const s = this.rows.save(p.slot);
          saved = s;
          return s.outcome;
        }, (r: EqOutcome): void => {
          if (r !== EqOutcome.Done && r !== EqOutcome.Stale && r !== EqOutcome.Refused &&
            r !== EqOutcome.NoSpace) {
            acts.toast(NOT_SAVED, (saved as EqSaved).name);
          }
        });
        return true;
      }
      case EqKind.DeletePreset:
        return this.delete(p, acts);
      case EqKind.ResetCustom:
        return this.reset(p, acts);
      case EqKind.RenamePreset: {
        const ref = this.presetOf(p);
        return ref === null ? false : this.rename(p, ref.key, ref.name, ref.name, acts);
      }
      case EqKind.Import:
        this.rows.import(p.slot);
        return true;
      case EqKind.ExportPreset:
        this.rows.export(p.slot);
        return true;
      case EqKind.UpdatePreset:
        return this.update(p, l.value, acts);
      default:
        return false;
    }
  }

  /** `hold` (EqRowsPane.kt:413-429): a long press on a numeric row asks for a value. */
  hold(pivot: string, line: EqLine, acts: EqActs): boolean {
    if (!(line instanceof EqPaneLine)) {
      return false;
    }
    const l = line as EqPaneLine;
    if (l.kind !== EqKind.Preamp && l.kind !== EqKind.Gain) {
      return false;
    }
    const p = this.pivotNamed(pivot);
    if (p === null) {
      return false;
    }
    if (!this.rows.hasEntry(p.slot)) {
      return false;
    }
    if (this.numberOf(p, l) === null) {
      return false;
    }
    const g = this.gen(p.name);
    return this.showSheet(p, acts,
      new SettingSheet(MenuForm.Sheet, l.title, [TYPE_VALUE], [], [], 0, false, -1, -1, -1, false, true),
      (i: number): boolean => {
        acts.handOff();
        if (this.gen(p.name) === g && this.pivotOf(p.slot) !== null) {
          const e = this.valueEntry(p.name, p.slot, l, acts);
          if (e !== null) {
            this.rows.entry(e);
          }
        }
        return false;
      }, (): void => {
      }, true);
  }

  /** `pick` (EqRowsPane.kt:431-458): the on / mode / profile / preset chooser. */
  private pick(p: EqPivot, l: EqPaneLine, acts: EqActs): boolean {
    let choices: EqChoice[];
    if (l.kind === EqKind.On) {
      choices = [new EqChoice(ON, ON), new EqChoice(OFF, OFF)];
    } else if (l.kind === EqKind.Mode) {
      choices = [new EqChoice(PARAMETRIC, PARAMETRIC), new EqChoice(GRAPHIC, GRAPHIC)];
    } else {
      choices = this.rows.choices(p.slot, l.kind);
    }
    const title = (l.kind === EqKind.Profile || l.kind === EqKind.Preset) && p.headset !== null
      ? `${l.title} ${p.headset}` : l.title;
    const cur = this.rows.current(p.slot, l.kind);
    const at = choices.findIndex((c: EqChoice): boolean => c.key === cur);
    const sheet = new SettingSheet(MenuForm.Sheet, title,
      choices.map((c: EqChoice): string => c.label), [],
      choices.map((c: EqChoice): boolean => c.key.indexOf('/') >= 0), 0, false, -1,
      Math.max(at, 0), at, true, true);
    return this.showSheet(p, acts, sheet, (i: number): boolean => {
      const c = getOrNull(choices, i);
      if (c !== null && c.key !== this.rows.current(p.slot, l.kind)) {
        this.send(acts, p.name, false, (): EqOutcome => {
          if (l.kind === EqKind.On) {
            return this.rows.on(p.slot, c.key === ON);
          }
          if (l.kind === EqKind.Mode) {
            return this.rows.mode(p.slot, c.key === GRAPHIC);
          }
          return this.rows.pick(p.slot, l.kind, c.key);
        });
      }
      return true;
    }, (): void => {
    });
  }

  /** `add` (EqRowsPane.kt:460-476): add a band, then open it for editing. */
  private add(p: EqPivot, acts: EqActs): void {
    const n = p.bands.length;
    const t0 = p.target;
    const g = this.gen(p.name);
    const c = this.cuts;
    this.send(acts, p.name, true, (): EqOutcome => this.rows.add(p.slot, FRESH_BAND),
      (r: EqOutcome): void => {
        if (r !== EqOutcome.Done || this.gen(p.name) !== g) {
          return;
        }
        acts.focus(eqKey(p.slot, EqKind.Band, n));
        this.watch((): boolean => {
          const raw = this.pivotOf(p.slot);
          const q = (raw !== null && this.gen(p.name) === g) ? raw : null;
          if (q !== null && q.target === t0 && q.bands.length <= n) {
            return false;
          }
          if (q !== null && q.target === t0 && q.bands.length > n && this.cuts === c) {
            acts.fields(new BandSheet(this, q.name, q.slot, n, acts));
          }
          return true;
        });
      });
  }

  /** `remove` (EqRowsPane.kt:478-486): remove the last band. */
  private remove(p: EqPivot, acts: EqActs): void {
    const left = p.bands.length - 1;
    const g = this.gen(p.name);
    this.send(acts, p.name, true, (): EqOutcome => this.rows.remove(p.slot),
      (r: EqOutcome): void => {
        if (r === EqOutcome.Done && this.gen(p.name) === g) {
          acts.focus(eqKey(p.slot, left > 1 ? EqKind.RemoveBand : EqKind.AddBand));
        }
      });
  }

  /** `presetOf` (EqRowsPane.kt:488-496): the preset this page shows, and its name. */
  private presetOf(p: EqPivot): PresetRef | null {
    const kind = p.rows.some((r: EqRow): boolean => r.kind === EqKind.Preset) ? EqKind.Preset
      : EqKind.Profile;
    const key = this.rows.current(p.slot, kind);
    if (key === null) {
      return null;
    }
    const list = this.rows.choices(p.slot, kind);
    let label = key;
    for (let i = 0; i < list.length; i++) {
      if (list[i].key === key) {
        label = list[i].label;
        break;
      }
    }
    return new PresetRef(key, label);
  }

  /** `delete` (EqRowsPane.kt:498-512): ask, then delete the preset. */
  private delete(p: EqPivot, acts: EqActs): boolean {
    const ref = this.presetOf(p);
    if (ref === null) {
      return false;
    }
    const key = ref.key;
    const name = ref.name;
    return this.showSheet(p, acts,
      new SettingSheet(MenuForm.Dlg, DELETE_ASK, [DELETE, KEEP], [], [], 0, false, -1, 1, -1, false,
        false, true),
      (i: number): boolean => {
        if (i === 0) {
          this.send(acts, p.name, false, (): EqOutcome => this.rows.delete(p.slot, key),
            (r: EqOutcome): void => {
              if (r === EqOutcome.Failed) {
                acts.toast(NOT_DELETED, name);
              }
            });
        }
        return true;
      }, (): void => {
      });
  }

  /** `update` (EqRowsPane.kt:514-527): ask, then save the preset over itself. */
  private update(p: EqPivot, name: string, acts: EqActs): boolean {
    const items: string[] = [name, UPDATE, KEEP];
    return this.showSheet(p, acts,
      new SettingSheet(MenuForm.Dlg, UPDATE_ASK, items, [], [], 1, false, 0, items.length - 1, -1,
        false, false, true, null, [], true),
      (i: number): boolean => {
        if (i === 1) {
          this.send(acts, p.name, false, (): EqOutcome => this.rows.update(p.slot, name),
            (r: EqOutcome): void => {
              if (r === EqOutcome.Refused || r === EqOutcome.Failed) {
                acts.toast(NOT_SAVED, name);
              }
            });
        }
        return true;
      }, (): void => {
      });
  }

  /** `reset` (EqRowsPane.kt:529-540): ask, then drop the custom curve. */
  private reset(p: EqPivot, acts: EqActs): boolean {
    return this.showSheet(p, acts,
      new SettingSheet(MenuForm.Dlg, RESET_ASK, [RESET, KEEP_CUSTOM], [], [], 0, false, -1, 1, -1,
        false, false, true),
      (i: number): boolean => {
        if (i === 0) {
          this.send(acts, p.name, false, (): EqOutcome => this.rows.resetCustom(p.slot));
        }
        return true;
      }, (): void => {
      });
  }

  /** `rename` (EqRowsPane.kt:542-555): ask for a name, and say why it was refused. */
  private rename(p: EqPivot, key: string, name: string, start: string, acts: EqActs,
    g: number = this.gen(p.name)): boolean {
    if (!this.rows.hasEntry(p.slot)) {
      return false;
    }
    return this.rows.entry(new EqEntry(RENAME, start, true, '', '', 0, 1, NAME_MAX,
      (s: string): string | null => this.rows.renameRefusal(p.slot, key, s),
      (text: string): void => {
        if (text !== name && this.pivotOf(p.slot) !== null && this.gen(p.name) === g) {
          this.send(acts, p.name, false, (): EqOutcome => this.rows.rename(p.slot, key, text),
            (r: EqOutcome): void => {
              if (r === EqOutcome.NameTaken) {
                acts.toast(RENAME, NAME_TAKEN);
                if (this.gen(p.name) === g) {
                  this.rename(p, key, name, text, acts, g);
                }
              } else if (r === EqOutcome.NameNotAllowed) {
                acts.toast(RENAME, NAME_NOT_ALLOWED);
                if (this.gen(p.name) === g) {
                  this.rename(p, key, name, text, acts, g);
                }
              } else if (r === EqOutcome.Failed) {
                acts.toast(NOT_RENAMED, name);
              }
            });
        }
      }));
  }

  /** `sendNumber` (EqRowsPane.kt:557-559): write one preamp / gain number. */
  sendNumber(acts: EqActs, name: string, slot: string, l: EqPaneLine, v: number): void {
    this.send(acts, name, true, (): EqOutcome =>
      l.kind === EqKind.Preamp ? this.rows.preamp(slot, v) : this.rows.gain(slot, l.band, v));
  }

  /** `valueEntry` (EqRowsPane.kt:560-563): the keyboard entry for one preamp / gain row. */
  valueEntry(name: string, slot: string, l: EqPaneLine, acts: EqActs): EqEntry | null {
    const p = this.pivotOf(slot);
    if (p === null) {
      return null;
    }
    const v = this.numberOf(p, l);
    if (v === null) {
      return null;
    }
    const pre = l.kind === EqKind.Preamp;
    const g = this.gen(name);
    return new EqEntry(l.kind === EqKind.Gain ? GAIN : l.title, eqEntryText(EqField.Gain, v),
      false, '-.', 'db', 1, 1, ENTRY_MAX,
      (s: string): string | null =>
        eqParse(EqField.Gain, pre, s) === null ? eqRangeText(EqField.Gain, pre) : null,
      (text: string): void => {
        const n = eqParse(EqField.Gain, pre, text);
        const q = this.pivotOf(slot);
        if (n !== null && q !== null && this.gen(name) === g && this.numberOf(q, l) !== null) {
          this.sendNumber(acts, name, slot, l, n);
        }
      });
  }

  /**
   * `watch(step)`: a wait the original left to a coroutine.
   *
   * `step` runs at once and again on every `pump()`; answering false keeps it.
   */
  watch(step: () => boolean): void {
    if (!step()) {
      this.watchers.push(step);
    }
  }

  /** `pump()`: run every pending wait once, the way a snapshot change would have. */
  private pump(): void {
    if (this.watchers.length === 0) {
      return;
    }
    const due = this.watchers;
    this.watchers = [];
    for (let i = 0; i < due.length; i++) {
      const w = due[i];
      if (!w()) {
        this.watchers.push(w);
      }
    }
  }
}
