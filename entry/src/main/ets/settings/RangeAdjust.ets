// Ported 1:1 from kit/screens/.../settings/SettingsPage.kt:6 (`SettingAdjust`),
// kit/screens/.../settings/RangeAdjust.kt (`RangeAdjust`) and
// app/.../settings/PlayerRows.kt:18-24,46-54 (the balance adjust), GPL-3.0-or-later.
//
// What the original splits in three files, the port keeps in one, because the
// three are one behaviour: a range row without swatches opens the adjust
// overlay, and the only row that answers one is `balance`.
//
// Fidelity notes.
//   * `SettingsRows` (the app's settings store) is not ported. `RangeAdjust`
//     takes the same five calls through the narrow `RangeRows` interface, so the
//     host can wire it when the store lands.
//   * `scope.launch(FailFast, CoroutineStart.UNDISPATCHED) { … }` has no port:
//     the store's `set` is synchronous here, so the body runs in the same order
//     inline — write, drop the pending entry, adopt once nothing is pending.
//   * `require(it.cols.size == cols)` stays a throw: a range row keeps its
//     column count for its edit.
//   * `number(side)` needs `rows.entry`, which no ported store has; the host's
//     `hasEntry` answers false, so it returns false like a row without one.

import { hilog } from '@kit.PerformanceAnalysisKit';
import { AdjustCol, AdjustHit, AdjustHud } from '../kit/np/AdjustHud';
import {
  RowPivot, SettingRow, SettingsModel,
} from '../kit/screens/music/settings/SettingsModel';
import { SettingKey, balanceText } from './SettingsModel';

const DOMAIN: number = 0x0F0F;
const TAG: string = 'FunePrefs';

/** `SettingAdjust` (SettingsPage.kt:6): what a range row's adjust shows. */
export class SettingAdjust {
  readonly cols: AdjustCol[];
  readonly line1: string;
  readonly line2: string;

  constructor(cols: AdjustCol[], line1: string, line2: string) {
    this.cols = cols;
    this.line1 = line1;
    this.line2 = line2;
  }
}

/** `LEFT_DB` / `RIGHT_DB` (PlayerRows.kt:18-19). */
const LEFT_DB: string = 'left db';
const RIGHT_DB: string = 'right db';

/** `halfDb(h)` (PlayerRows.kt:21-24): half-decibels, one decimal. */
function halfDb(h: number): string {
  const n: number = h < 0 ? -h : h;
  return (h < 0 ? '-' : '') + Math.trunc(n / 2).toString() + (n % 2 === 1 ? '.5' : '.0');
}

/**
 * `PlayerRows.adjust(row, level)` (PlayerRows.kt:46-54): the balance row's two
 * columns, or null for every other range row.
 */
export function adjustOf(row: SettingRow, level: number): SettingAdjust | null {
  if (row.key !== SettingKey.Balance) {
    return null;
  }
  const lim: number = row.max;
  const cols: AdjustCol[] = [
    new AdjustCol(halfDb(level > 0 ? -level : 0), LEFT_DB, level > 0, level >= 0 && level < lim),
    new AdjustCol(halfDb(level < 0 ? level : 0), RIGHT_DB, level < 0, level <= 0 && level > -lim),
  ];
  return new SettingAdjust(cols, row.title.toLowerCase(), balanceText(level));
}

/** `RowAdjust` (SettingsPage.kt): what the host's adjust overlay drives. */
export interface RowAdjust {
  readonly hud: AdjustHud;
  readonly key: string;

  open(now: number): boolean;

  tap(h: number): void;

  back(): void;

  revert(): void;

  number(side: number): boolean;

  /**
   * `key(d)` (RowAdjust.kt:16): a volume key while the adjust is open. The row's
   * own `key` property already owns the name, so it is `keyPress` here.
   */
  keyPress(d: number): boolean;

  landed(): void;

  finish(): void;
}

/** The five `SettingsRows` calls `RangeAdjust` makes; the store itself is not ported. */
export interface RangeRows {
  adjust(row: SettingRow, level: number): SettingAdjust | null;

  set(key: string, value: string): void;

  hasEntry(row: SettingRow): boolean;

  entry(row: SettingRow, side: number): void;

  pivots(): RowPivot<SettingRow>[];
}

/** `RangeAdjust` (RangeAdjust.kt:10-105). */
export class RangeAdjust implements RowAdjust {
  readonly hud: AdjustHud;
  readonly from: number;
  private readonly rows: RangeRows;
  private readonly m: SettingsModel;
  private readonly end: (typed: boolean) => void;
  private row: SettingRow;
  private level: number;
  private readonly pending: number[] = [];
  private done: boolean = false;
  private cols: number = 0;

  constructor(row: SettingRow, rows: RangeRows, m: SettingsModel, hud: AdjustHud, from: number,
    end: (typed: boolean) => void) {
    this.row = row;
    this.rows = rows;
    this.m = m;
    this.hud = hud;
    this.from = from;
    this.end = end;
    this.level = row.level;
  }

  get key(): string {
    return this.row.key;
  }

  open(now: number): boolean {
    const a: SettingAdjust | null = this.rows.adjust(this.row, this.row.level);
    if (a === null) {
      return false;
    }
    this.cols = a.cols.length;
    this.hud.open(now, a.cols, a.line1, a.line2);
    return true;
  }

  tap(h: number): void {
    const mirror: boolean = this.cols > 1;
    let d: number = 0;
    if (h === AdjustHit.Exit) {
      this.end(false);
      return;
    } else if (h === AdjustHit.Up0) {
      d = mirror ? -this.row.step : this.row.step;
    } else if (h === AdjustHit.Down0) {
      d = mirror ? this.row.step : -this.row.step;
    } else if (h === AdjustHit.Up1) {
      d = this.row.step;
    } else if (h === AdjustHit.Down1) {
      d = -this.row.step;
    } else {
      return;
    }
    const v: number = Math.min(Math.max(this.level + d, this.row.min), this.row.max);
    if (v === this.level) {
      return;
    }
    this.level = v;
    this.pending.push(v);
    this.show();
    this.rows.set(this.row.key, v.toString());
    this.pending.splice(this.pending.indexOf(v), 1);
    if (this.pending.length === 0) {
      const r: SettingRow | null = this.firstOf(this.rows.pivots());
      if (r !== null) {
        this.adopt(r);
      }
    }
  }

  back(): void {
    this.revert();
    this.end(false);
  }

  revert(): void {
    this.rows.set(this.row.key, this.from.toString());
  }

  number(side: number): boolean {
    if (!this.rows.hasEntry(this.row)) {
      return false;
    }
    this.end(true);
    this.rows.entry(this.row, side);
    return true;
  }

  /**
   * `key(d)` (RowAdjust.kt:16): the interface's own default — a settings range
   * row does not answer a volume key, so the key goes on to the volume HUD.
   */
  keyPress(d: number): boolean {
    return false;
  }


  landed(): void {
    const r: SettingRow | null = this.firstOf(this.m.groups);
    if (r === null || r === this.row) {
      return;
    }
    this.row = r;
    if (this.pending.length === 0) {
      this.level = r.level;
    }
    this.show();
  }

  finish(): void {
    this.done = true;
  }

  private adopt(r: SettingRow): void {
    if (this.done) {
      return;
    }
    this.row = r;
    this.level = r.level;
    this.show();
  }

  private show(): void {
    if (this.done) {
      return;
    }
    const a: SettingAdjust | null = this.rows.adjust(this.row, this.level);
    if (a === null) {
      return;
    }
    if (a.cols.length !== this.cols) {
      throw new Error(`a range row keeps its column count for its edit: ${this.row.key} opened with `
        + `${this.cols} columns, now ${a.cols.length}`);
    }
    this.hud.set(a.cols, a.line2);
  }

  /** The first row with this key across the given pivots. */
  private firstOf(pivots: RowPivot<SettingRow>[]): SettingRow | null {
    for (let i = 0; i < pivots.length; i++) {
      const rs: SettingRow[] = pivots[i].rows;
      for (let j = 0; j < rs.length; j++) {
        if (rs[j].key === this.row.key) {
          return rs[j];
        }
      }
    }
    return null;
  }
}

/** The probe's store: the columns are the ported ones, nothing is persisted. */
class ProbeRows implements RangeRows {
  adjust(row: SettingRow, level: number): SettingAdjust | null {
    return adjustOf(row, level);
  }

  set(key: string, value: string): void {
    hilog.info(DOMAIN, TAG, 'range adjust set: key=%{public}s value=%{public}s (store not ported)',
      key, value);
  }

  hasEntry(row: SettingRow): boolean {
    return false;
  }

  entry(row: SettingRow, side: number): void {
    hilog.info(DOMAIN, TAG, 'range adjust entry: key=%{public}s side=%{public}d', row.key, side);
  }

  pivots(): RowPivot<SettingRow>[] {
    return [];
  }
}

/**
 * The model's probe: a range row's tap opens a throwaway hud and reports what
 * the row would show. The overlay half (`openAdjust` / `rangeEnd`, MusicHost.kt:
 * 1257-1279) is the next slice, so nothing is drawn.
 */
export function rangeAdjustProbe(row: SettingRow, m: SettingsModel, now: number): boolean {
  const src: RangeAdjust = new RangeAdjust(row, new ProbeRows(), m, new AdjustHud(), row.level,
    (typed: boolean): void => {
      hilog.info(DOMAIN, TAG, 'range adjust end: typed=%{public}s', typed ? 'y' : 'n');
    });
  const opened: boolean = src.open(now);
  const a: SettingAdjust | null = adjustOf(row, row.level);
  hilog.info(DOMAIN, TAG, 'range adjust: key=%{public}s opened=%{public}s cols=%{public}d '
    + 'line1=%{public}s line2=%{public}s', row.key, opened ? 'y' : 'n',
    a === null ? 0 : a.cols.length, a === null ? 'null' : a.line1,
    a === null ? 'null' : a.line2);
  return opened;
}
