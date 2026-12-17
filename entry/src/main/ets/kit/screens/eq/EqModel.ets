// Ported 1:1 from kit/screens/src/main/kotlin/net/seilent/funekit/screens/eq/EqModel.kt
// (GPL-3.0-or-later) — the model behind an EQ page.
//
// What this file is. `EqModel` is the page model: one pivot, the rows the app's
// `EqRows` gives it. It stands on `RowsPage<EqLine>` and adds what an EQ page
// needs — the key a line answers to, the two invariants a table of pivots must
// keep, what happens when the page lands or leaves, and the "focus this key as
// soon as it shows up" promise.
//
// What is ported here. All of `EqModel.kt` (67 lines): `id`, the `left` /
// `moving` callbacks, `owed` / `want`, `keyOf`, `accept`, `moved`, `landed`,
// `focusKey`, `focusAt`, `listView`, `leave`, `animating`, `state`. Nothing is
// wired: no host builds one, and the EQ page's `EqDraw` / `EqPaint` / `EqLayer`
// are later slices.
//
// Fidelity notes.
//   * `RowsPage<EqLine>(entry, page)` takes the page id itself in the original.
//     The port's base takes a `MusicPage` tag (there is no `PageId` marker —
//     `EqPage.ets` says so), so the constructor takes the `EqId` and the tag
//     separately and keeps `id` for everything the original's `id` does.
//   * `internal var left` / `internal var moving` are public fields holding
//     arrows; `internal fun leave()` is a public method (ArkTS has no internal).
//   * `require(cond) { msg }` is `if (!cond) throw new Error(msg)`.
//   * `override val listView` is `listView()`, the base's method.
//   * `override fun state(): List<Any> = super.state().take(1)` reads the port's
//     `PageModel.state(): Object[] | null` — null stays null.
//   * `moved` / `landed` / `accept` are `protected` in the base, and stay so.

import { EqId, EqLine } from './EqPage';
import { MusicPage } from '../music/MusicPage';
import { RowsPage } from '../music/settings/RowsPage';
import { AimKind, RowPivot, ensureVisible } from '../music/settings/SettingsModel';

/** `EqModel` (EqModel.kt:8): one pivot, the rows the app's `EqRows` gives it. */
export class EqModel extends RowsPage<EqLine> {
  /** `id` (EqModel.kt:9). */
  readonly id: EqId;
  /** `left` (EqModel.kt:10): the host's "the page left this pivot". */
  left: (from: string) => void = (from: string): void => {
  };
  /** `moving` (EqModel.kt:11): the host's "is the pane still moving?". */
  moving: (now: number) => boolean = (now: number): boolean => false;
  private owed: string | null = null;
  private want: string | null = null;

  constructor(entry: number, id: EqId, page: MusicPage) {
    super(entry, page);
    this.id = id;
  }

  /** `keyOf` (EqModel.kt:15). */
  keyOf(r: EqLine): string {
    return r.key;
  }

  /** `accept` (EqModel.kt:17-21): every key once, every pivot name once. */
  protected accept(v: RowPivot<EqLine>[]): void {
    const keys = new Set<string>();
    let count: number = 0;
    for (let i = 0; i < v.length; i++) {
      const rows: EqLine[] = v[i].rows;
      for (let j = 0; j < rows.length; j++) {
        keys.add(rows[j].key);
        count++;
      }
    }
    if (keys.size !== count) {
      throw new Error('an eq page lists each key once');
    }
    const names = new Set<string>();
    for (let i = 0; i < v.length; i++) {
      names.add(v[i].name);
    }
    if (names.size !== v.length) {
      throw new Error('an eq page names each pivot once');
    }
  }

  /** `moved` (EqModel.kt:23-31): the page landed on, or left, a pivot. */
  protected moved(from: string, landing: boolean): void {
    this.stopAim();
    const pn = this.pane;
    pn.px = 0;
    pn.key = null;
    this.setFocus(pn, this.rows(this.pivot), 0, 0, false);
    this.want = null;
    if (landing) {
      this.owed = from;
    } else {
      this.left(from);
    }
  }

  /** `landed` (EqModel.kt:33-39): a wanted key that is there now gets focus. */
  protected landed(): void {
    const k: string | null = this.want;
    if (k === null) {
      return;
    }
    const rows: EqLine[] = this.rows(this.pivot);
    const i: number = rows.findIndex((r: EqLine): boolean => r.key === k);
    if (i < 0) {
      return;
    }
    this.want = null;
    this.focusAt(i);
  }

  /** `focusKey` (EqModel.kt:41-49): focus the row with this key, now or when it lands. */
  focusKey(key: string): void {
    const rows: EqLine[] = this.rows(this.pivot);
    const i: number = rows.findIndex((r: EqLine): boolean => r.key === key);
    if (i < 0) {
      this.want = key;
      return;
    }
    this.want = null;
    this.focusAt(i);
  }

  /** `focusAt` (EqModel.kt:51-54): focus row `i` and aim it into the window. */
  private focusAt(i: number): void {
    this.setFocus(this.pane, this.rows(this.pivot), i, 0, false);
    this.aimTo(ensureVisible(this.tops(this.pivot)[i], this.heights(this.pivot)[i], this.target(),
      this.view, this.limit(this.pivot)), AimKind.Into);
  }

  /** `listView` (EqModel.kt:56): an EQ page's rows replace themselves in place. */
  listView(): boolean {
    return true;
  }

  /** `leave` (EqModel.kt:58-62): the page is going away; settle what it owed. */
  leave(): void {
    const from: string | null = this.owed;
    if (from === null) {
      return;
    }
    this.owed = null;
    this.left(from);
  }

  /** `animating` (EqModel.kt:64): the base, or the pane the host drives. */
  animating(now: number): boolean {
    return super.animating(now) || this.moving(now);
  }

  /** `state` (EqModel.kt:66): the page saves its first pivot only. */
  state(): Object[] | null {
    const v: Object[] | null = super.state();
    return v === null ? null : v.slice(0, 1);
  }
}
