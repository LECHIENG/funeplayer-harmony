// Ported 1:1 from kit/screens/.../settings/RowsPage.kt (GPL-3.0-or-later) — the
// generic rows page.
//
// What this file is. `RowsPage<R>` is the base every page that shows pivots of
// rows stands on: the pivot machinery (switching / side / canSwitch /
// motionActive / haltList / switchTo / drag / release / dragX / land), the panes,
// focus, aim, lift, editing and the per-row look a painter reads. `EqModel`
// extends it with `R = EqLine`. The settings page's `SettingsModel` already
// carries the same logic specialized to `SettingRow` (it was ported as the model
// itself, `SettingsModel.ets`), so this file is the generic base the EQ page
// needs and `SettingsModel` is not moved onto it here — that collapse is a later
// slice with runtime evidence, since the settings page is live.
//
// Where the shared types live. The types both files read — `RowPivot` /
// `pivotNames` / `RowsPane` (RowsPage.kt:28-43) and `settingRowAt` /
// `clampFocusToView` / `ensureVisible` / `SettingLook` / `settingsLift` /
// `AimKind` (SettingsModel.kt:80-130) — are declared here, next to the base that
// uses them. The original keeps them in the other file because both are in one
// package and read each other freely; ArkTS modules cannot import each other, so
// `SettingsModel.ets` imports them from here and re-exports them for the modules
// that already ask it for them. Until 2026-12-12 the two files imported each
// other, which only worked while `SettingsModel.ets` was the module the graph
// entered first.
//
// What is not ported, and why — the same omissions `SettingsModel.ets` records.
// `RowsPage` owns its list through `lists: List<ListTouch>`, a Compose
// `LazyListState` the layer scrolls and the model aims at; the port has no such
// list, so `haltList` / `landAim` / `reset`'s dragging test are no-ops and the
// aim's driver has nowhere to dispatch to. `state()` / `restoreState()` /
// `restored` are not ported (the stack never restores a rows page here), and
// `wake: Channel<Unit>` is the `wakes` counter `poke()` bumps.
//
// Fidelity notes.
//   * `pivots` (a property with a setter) is the `groups` getter plus
//     `setPivots(v)`, the way `SettingsModel` already ports it.
//   * `internal open val listView` / `protected open val slack` are methods
//     (`listView()` / `slack()`), so a subclass can override them.
//   * `it.rows == g.rows` (List equality) is `sameRows`, a reference compare —
//     `EqLine` is an interface, so Kotlin's `==` on it is identity.
//   * `Int.MAX_VALUE` is 2147483647.
//   * `fit` on a `listView` pivot with no rows would index an empty array in
//     Kotlin; the port reads 0 instead of throwing.
//   * `by mutableIntStateOf` / `mutableStateOf` become plain fields.
//   * `setPivots` ends with `poke()`, as `SettingsModel`'s does.

import { Glow } from '../../../Glow';
import { LitRow } from '../../../PressSlots';
import { ThumbFade } from '../../../np/ThumbFade';
import { PivotMotion, lerp } from '../../../motion/Motion';
import { Curve, Curves } from '../../../motion/Curves';
import { PageKind } from '../../../stack/PageStack';
import { FocusTrack } from '../../../Focus';
import { px } from '../../../Fonts';
import { Tok } from '../../../../gen/Tok';
import { MusicPage } from '../MusicPage';
import { PivotPage, pivotSwitchEnd } from '../PivotPage';

const INT_MAX = 2147483647;

/** `RowPivot` (RowsPage.kt:28): one pivot's name and its rows. */
export class RowPivot<R> {
  readonly name: string;
  readonly rows: R[];

  constructor(name: string, rows: R[]) {
    this.name = name;
    this.rows = rows;
  }
}

/** `pivotNames` (RowsPage.kt:30): the strip's words; a lone unnamed pivot draws none. */
export function pivotNames<R>(pivots: RowPivot<R>[]): string[] {
  if (pivots.length === 1 && pivots[0].name === '') {
    return [];
  }
  return pivots.map((p: RowPivot<R>): string => p.name);
}

/** `RowsPane` (RowsPage.kt:32-43): one pivot's scroll, focus and lift state. */
export class RowsPane {
  /** `focus`: the focused row, attached to this pane. */
  readonly focus: FocusTrack = new FocusTrack();
  /** `px`: the scroll offset, in pixels. */
  px: number = 0;
  /** `key`: the row the focus was last set to. */
  key: string | null = null;
  /** `restoreU`: a restored offset in design units, rescaled by `scale`. */
  restoreU: number | null = null;
  /** `reach`: how far the list may lift for an open sheet. */
  reach: number = 0;
  /** `dropping`: the lift is on its way back. */
  dropping: boolean = false;
  /** `rest`: the offset the pane settled on before the last refit. */
  rest: number = 0;
  /** `fitAt`: the offset `rest` was taken at, or -1 when a scroll moved it. */
  fitAt: number = 0;
  /** `offset`: the scroll the pane had when its rows were replaced. */
  offset: number | null = null;
  /** `was`: how many rows the pane had before they were replaced, or -1. */
  was: number = -1;

  constructor() {
    this.focus.attach();
  }
}

/** `settingRowAt` (SettingsModel.kt:80): the row whose top is at or above `y`, or -1 below the content. */
export function settingRowAt(tops: number[], content: number, y: number): number {
  let idx = -1;
  for (let i = 0; i < tops.length; i++) {
    if (tops[i] <= y) {
      idx = i;
    }
  }
  return y < content ? idx : -1;
}

/** `clampFocusToView` (SettingsModel.kt:86): the focus row, moved into the window when it is outside it. */
export function clampFocusToView(focus: number, tops: number[], heights: number[], off: number,
  view: number): number {
  const n = tops.length;
  if (n === 0 || focus < 0 || focus >= n) {
    return focus;
  }
  const top = off;
  const bottom = off + view;
  const content = tops[n - 1] + heights[n - 1];
  const rt = tops[focus];
  if (rt >= top && rt + heights[focus] <= bottom) {
    return focus;
  }
  const nearest = (from: number): number => {
    return from >= 0 && from < n ? from : -1;
  };
  let t = focus;
  if (rt < top) {
    let i = Math.max(0, settingRowAt(tops, content, top));
    if (tops[i] < top) {
      i++;
    }
    t = nearest(i);
  } else {
    let i = settingRowAt(tops, content, bottom);
    if (i < 0) {
      i = n - 1;
    }
    if (tops[i] + heights[i] > bottom) {
      i--;
    }
    t = nearest(i);
  }
  return t >= 0 ? t : focus;
}

/** `ensureVisible` (SettingsModel.kt:108): the scroll that brings `top`/`h` into the window. */
export function ensureVisible(top: number, h: number, off: number, view: number, limit: number): number {
  let want = off;
  if (top < off) {
    want = top;
  } else if (top + h > off + view) {
    want = top + h - view;
  }
  return Math.min(Math.max(want, 0), Math.max(0, limit));
}

/** `SettingLook` (SettingsModel.kt:117): how much of each part of a row shows. */
export class SettingLook {
  readonly title: number;
  readonly value: number;
  readonly sub: number;
  readonly swatch: number;
  readonly glow: number | null;
  readonly edit: boolean;

  constructor(title: number, value: number, sub: number, swatch: number, glow: number | null,
    edit: boolean = false) {
    this.title = Math.fround(title);
    this.value = Math.fround(value);
    this.sub = Math.fround(sub);
    this.swatch = Math.fround(swatch);
    this.glow = glow === null ? null : Math.fround(glow);
    this.edit = edit;
  }
}

/** `settingsLift` (SettingsModel.kt:119): how far the list lifts to make room for an open sheet. */
export function settingsLift(tops: number[], heights: number[], focus: number, off: number,
  contentTop: number, panelTop: number, gutter: number): number {
  if (focus < 0 || focus >= tops.length) {
    return 0;
  }
  const top = tops[focus];
  const need = contentTop + top + heights[focus] - off - panelTop;
  if (need - (top - off) > gutter) {
    return 0;
  }
  const by = Math.min(need, top - off);
  if (by <= 0) {
    return 0;
  }
  for (let i = 0; i < tops.length; i++) {
    if (tops[i] >= off + by) {
      return tops[i] - off;
    }
  }
  return 0;
}

/** `AimKind` (SettingsModel.kt:130): what the list is doing while a row is carried. */
export enum AimKind {
  None,
  Into,
  Lift,
  Drop,
}

/** `it.rows == g.rows`: two row lists hold the same rows, in the same order. */
function sameRows<R>(a: R[], b: R[]): boolean {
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

/** `RowsPage<R>` (RowsPage.kt:45): a page of pivots, each a list of rows. */
export abstract class RowsPage<R> extends PivotPage {
  /** 列表超滚位移（px），由 layer.t.over 写入。 */
  over: number = 0;
  /** `groups` (RowsPage.kt:46): the pivots, in order. */
  private groups_: RowPivot<R>[] = [];
  private readonly panes: Map<string, RowsPane> = new Map<string, RowsPane>();
  private held: string | null = null;
  private last_: string | null = null;
  /** `lit` (RowsPage.kt:94): the row that was just activated, and its flash. */
  readonly lit: LitRow = new LitRow();
  /** `glow` (RowsPage.kt:95): the press glow that follows the row. */
  readonly glow: Glow = new Glow();
  /** `fade` (RowsPage.kt:96): the scrollbar's fade. */
  readonly fade: ThumbFade = new ThumbFade();
  /** `resets` (RowsPage.kt:97): how many times the showing list was reset. */
  resets: number = 0;
  private view_: number = 0;
  private refit: boolean = false;
  private ppu_: number = 0;
  /** `heightOf` (RowsPage.kt:108): one row's height in px; the draw installs it. */
  heightOf: (r: R) => number = (r: R): number => 0;
  private focusEnd: number = 0;
  private litUntil: number = 0;
  private switchAt_: number | null = null;
  private switchFrom_: number = 0;
  /** `switchFade` (RowsPage.kt:120): the scrollbar's fade when the switch began. */
  switchFade: number = 1;
  /** `motion` (RowsPage.kt:117): the pivot transition. */
  readonly motion: PivotMotion = new PivotMotion();
  /** `drags` (RowsPage.kt:118). */
  drags: number = 0;
  private aimAt_: number = 0;
  private aim_: number = 0;
  private aimCut_: number = 0;
  private aimMs_: number = Tok.motion_scroll;
  private aimCurve_: Curve = Curves.easeIn;
  private aimKind_: AimKind = AimKind.None;
  /** `editing` (RowsPage.kt:135): the key of the row whose sheet is open. */
  editing: string | null = null;
  private lifted: RowsPane | null = null;
  /** `liftable` (RowsPage.kt:138): may the list lift for an open sheet? */
  liftable: boolean = false;
  /** `wakes`: how many times the frame pump was asked to wake. */
  wakes: number = 0;

  constructor(entry: number, page: MusicPage) {
    super(entry, page);
  }

  get groups(): RowPivot<R>[] {
    return this.groups_;
  }

  /** `switchAt` (RowsPage.kt:111): when the running switch started. */
  get switchAt(): number | null {
    return this.switchAt_;
  }

  /** `switchFrom` (RowsPage.kt:112): the pivot a running switch leaves. */
  get switchFrom(): number {
    return this.switchFrom_;
  }

  /** `view` (RowsPage.kt:99-104): the visible band; a new one asks for a refit. */
  get view(): number {
    return this.view_;
  }

  set view(v: number) {
    if (v === this.view_) {
      return;
    }
    this.view_ = v;
    this.refit = true;
  }

  /** `ppu` (RowsPage.kt:106): the scale the offsets are stored at. */
  get ppu(): number {
    return this.ppu_;
  }

  /** `aimAt` (RowsPage.kt:122): bumped every time a new aim starts. */
  get aimAt(): number {
    return this.aimAt_;
  }

  /** `aim` (RowsPage.kt:124): where the list is heading. */
  get aim(): number {
    return this.aim_;
  }

  /** `aimCut` (RowsPage.kt:126): bumped every time a running aim is cut. */
  get aimCut(): number {
    return this.aimCut_;
  }

  /** `aimMs` (RowsPage.kt:128): how long the running aim takes. */
  get aimMs(): number {
    return this.aimMs_;
  }

  /** `aimCurve` (RowsPage.kt:130). */
  get aimCurve(): Curve {
    return this.aimCurve_;
  }

  /** `aimKind` (RowsPage.kt:132): what the list is doing while a row is carried. */
  get aimKind(): AimKind {
    return this.aimKind_;
  }

  /** `names` (RowsPage.kt:144): the strip's words. */
  names(): string[] {
    return pivotNames(this.groups_);
  }

  /** `keyOf` (RowsPage.kt:146): the key a row answers to. */
  abstract keyOf(r: R): string;

  /** `slack` (RowsPage.kt:148): how much the list may overscroll at rest. */
  slack(): number {
    return 0;
  }

  /** `listView` (RowsPage.kt:150): does a pivot's rows replace themselves in place? */
  listView(): boolean {
    return false;
  }

  /** `pressLook` (RowsPage.kt:152): does a press on this row light it? */
  pressLook(r: R): boolean {
    return true;
  }

  /** `accept` (RowsPage.kt:154): a subclass may veto the new table. */
  protected accept(v: RowPivot<R>[]): void {
  }

  /** `moved` (RowsPage.kt:156): the page left a pivot, or landed on a new one. */
  protected moved(from: string, landing: boolean): void {
  }

  /** `landed` (RowsPage.kt:158): the new table is in place. */
  protected landed(): void {
  }

  /** `writable` (RowsPage.kt:160): may this row be edited? */
  writable(r: R): boolean {
    return true;
  }

  /** `holds` (RowsPage.kt:162): is the row with this key held down? */
  holds(key: string): boolean {
    return this.rows(this.pivot).some((r: R): boolean => this.keyOf(r) === key && this.writable(r));
  }

  /** `rows(p)` (RowsPage.kt:164): a pivot's rows, empty when there is no such pivot. */
  rows(p: number): R[] {
    const g: RowPivot<R> | undefined = this.groups_[p];
    return g === undefined ? [] : g.rows;
  }

  /** `pane(p)` (RowsPage.kt:166): the pivot's pane, made on first ask. */
  paneOf(p: number): RowsPane {
    const g: RowPivot<R> | undefined = this.groups_[p];
    const name: string = g === undefined ? '' : g.name;
    let pn: RowsPane | undefined = this.panes.get(name);
    if (pn === undefined) {
      pn = new RowsPane();
      this.panes.set(name, pn);
    }
    return pn;
  }

  /** `pane` (RowsPage.kt:168): the showing pivot's pane. */
  get pane(): RowsPane {
    return this.paneOf(this.pivot);
  }

  /** `heights(p)` (RowsPage.kt:170). */
  heights(p: number): number[] {
    const rows: R[] = this.rows(p);
    const out: number[] = [];
    for (let i = 0; i < rows.length; i++) {
      out.push(this.heightOf(rows[i]));
    }
    return out;
  }

  /** `tops(p)` (RowsPage.kt:172-181): each row's top, in list px. */
  tops(p: number): number[] {
    const h: number[] = this.heights(p);
    const t: number[] = [];
    let y: number = 0;
    for (let i = 0; i < h.length; i++) {
      t.push(y);
      y += h[i];
    }
    return t;
  }

  /** `content(p)` (RowsPage.kt:183): the list's height. */
  content(p: number): number {
    const h: number[] = this.heights(p);
    let y: number = 0;
    for (let i = 0; i < h.length; i++) {
      y += h[i];
    }
    return y;
  }

  /** `base(p)` (RowsPage.kt:185-188): how far the list may scroll at rest. */
  base(p: number): number {
    const over: number = this.content(p) - this.view_;
    return over <= this.slack() ? 0 : over;
  }

  /** `limit(p)` (RowsPage.kt:190): the scroll's upper bound, lift included. */
  limit(p: number): number {
    return Math.max(this.base(p), this.paneOf(p).reach);
  }

  /** `listHeight(p)` (RowsPage.kt:192). */
  listHeight(p: number): number {
    return this.base(p) === 0 ? Math.max(this.view_, this.content(p)) : this.view_;
  }

  /** `pad(p)` (RowsPage.kt:194): the blank under the rows a lift leaves. */
  pad(p: number): number {
    const pn: RowsPane = this.paneOf(p);
    return pn.reach > this.base(p) ? pn.reach + this.listHeight(p) - this.content(p) : 0;
  }

  /** `poke()` (RowsPage.kt:196-198): wake the frame pump. */
  poke(): void {
    this.wakes++;
  }

  /**
   * `scale(to)` (RowsPage.kt:200-222): rescale every stored offset to a new ppu,
   * then refit the panes a new `view` left stale.
   */
  scale(to: number): void {
    if (to !== this.ppu_) {
      const was: number = this.ppu_;
      this.panes.forEach((pn: RowsPane): void => {
        const u: number | null = pn.restoreU;
        if (u !== null) {
          pn.px = px(u, to);
          pn.restoreU = null;
        } else if (was > 0) {
          pn.px = px(pn.px / was, to);
        }
        if (was > 0) {
          pn.rest = px(pn.rest / was, to);
          if (pn.fitAt >= 0) {
            pn.fitAt = px(pn.fitAt / was, to);
          }
          pn.reach = px(pn.reach / was, to);
        }
      });
      if (was > 0) {
        this.aim_ = px(this.aim_ / was, to);
      }
      this.ppu_ = to;
    }
    if (!this.refit) {
      return;
    }
    this.refit = false;
    for (let p = 0; p < this.groups_.length; p++) {
      // 端口性能补丁（证据：冷 push 的 side split ends=36ms，其中 132 行的
      // settingInk 全来自这段对每个枢轴的 fit）：一个从未滚动、聚焦或抬升
      // 的非列表 pane，fit 是恒等式（px 0→0，rest/fitAt 不变），唯一作用
      // 是把该枢轴每一行的 ink 在这一帧算完。跳过它把这笔账推迟到该枢轴
      // 第一次被画的那一帧；有滚动/恢复/聚焦状态的 pane 照旧 fit。
      if (p !== this.pivot && !this.listView() && this.panePristine(p)) {
        continue;
      }
      this.fit(p);
    }
  }

  /**
   * `panePristine(p)`：pane 是否还停在构造默认值——从未滚动（px/rest/fitAt）、
   * 从未聚焦（key/focus.row）、没有恢复偏移（restoreU/offset/was）、没有抬升
   * （reach/dropping）。这样的 pane 的 `fit` 可被证明是恒等式，见 `scale`。
   */
  private panePristine(p: number): boolean {
    const pn: RowsPane = this.paneOf(p);
    return pn.px === 0 && pn.rest === 0 && pn.fitAt === 0 && pn.key === null
      && pn.restoreU === null && pn.reach === 0 && pn.offset === null
      && pn.was < 0 && !pn.dropping && pn.focus.row === 0;
  }

  /** `fit(p)` (RowsPage.kt:224-240): keep the focused row inside the window. */
  private fit(p: number): void {
    const rows: R[] = this.rows(p);
    if (rows.length === 0 && !this.listView()) {
      return;
    }
    const pn: RowsPane = this.paneOf(p);
    const shown: boolean = p === this.pivot;
    const at: number = shown ? this.target() : pn.px;
    if (at !== pn.fitAt) {
      pn.rest = at;
    }
    const f: number = this.focusRow(p);
    const t: number[] = this.tops(p);
    const h: number[] = this.heights(p);
    const top: number = f < t.length ? t[f] : 0;
    const hh: number = f < h.length ? h[f] : 0;
    const lo: number = rows.length === 0 ? 0 : top + hh - this.view_;
    const hi: number = this.listView() ? INT_MAX : top;
    if (shown && this.aimKind_ !== AimKind.None) {
      this.stopAim();
      this.settle();
    }
    pn.px = Math.min(Math.max(pn.rest, lo), hi);
    pn.px = Math.min(Math.max(pn.px, 0), this.limit(p));
    pn.fitAt = pn.px;
  }

  /** `setFocus(pn, rows, i, now, animate)` (RowsPage.kt:242-247). */
  protected setFocus(pn: RowsPane, rows: R[], i: number, now: number, animate: boolean): void {
    if (i < 0 || i >= rows.length) {
      return;
    }
    if (i !== pn.focus.row) {
      this.focusEnd = now + (animate ? Math.trunc(Tok.motion_focusAlpha) : 0);
    }
    pn.focus.set(i, rows.length, now, animate);
    pn.key = this.keyOf(rows[i]);
  }

  /** `resync()` (RowsPage.kt:249-270): land a held pivot, then re-home focus. */
  private resync(): void {
    const held: string | null = this.held;
    if (held !== null) {
      const at: number = this.groups_.findIndex((g: RowPivot<R>): boolean => g.name === held);
      if (at >= 0) {
        this.pivot = at;
        this.held = null;
        this.last_ = this.groups_[at].name;
      }
    }
    for (let p = 0; p < this.groups_.length; p++) {
      const pn: RowsPane = this.paneOf(p);
      const rows: R[] = this.rows(p);
      if (pn.was >= 0) {
        this.reset(p, pn, rows);
        continue;
      }
      const k: string | null = pn.key;
      if (k === null) {
        continue;
      }
      const i: number = rows.findIndex((r: R): boolean => this.keyOf(r) === k);
      const to: number = i >= 0 ? i : Math.min(Math.max(pn.focus.row, 0), Math.max(0, rows.length - 1));
      if (to !== pn.focus.row) {
        pn.focus.set(to, rows.length, 0, false);
      }
    }
  }

  /**
   * `reset(p, pn, rows)` (RowsPage.kt:272-287): a pane whose rows were replaced
   * keeps its row and its scroll where they were, when it can.
   */
  private reset(p: number, pn: RowsPane, rows: R[]): void {
    const k: string | null = pn.key;
    const i: number = k === null ? -1 : rows.findIndex((r: R): boolean => this.keyOf(r) === k);
    const shown: boolean = p === this.pivot;
    // RowsPage.kt:276: `lists.firstOrNull()?.moving` is null here, so only the
    // aim counts as "moving"; RowsPage.kt:280's dragging test has no list either.
    const moving: boolean = shown && this.aimKind_ !== AimKind.None;
    if (moving && i >= 0 && i === pn.focus.row && rows.length >= pn.was) {
      return;
    }
    const to: number = i >= 0 ? i : Math.min(Math.max(pn.focus.row, 0), Math.max(0, rows.length - 1));
    if (to !== pn.focus.row) {
      pn.focus.set(to, rows.length, 0, false);
    }
    const off: number | null = pn.offset;
    const at: number = (i >= 0 && off !== null) ? this.tops(p)[i] - off : pn.px;
    pn.px = Math.min(Math.max(at, 0), this.limit(p));
    if (!shown) {
      return;
    }
    if (this.aimKind_ !== AimKind.None) {
      this.stopAim();
    }
    this.haltList();
    this.resets++;
  }

  /** `openAt(name)` (RowsPage.kt:289-292): show the named pivot when it lands. */
  openAt(name: string): void {
    this.held = name;
    this.resync();
  }

  /** `focusRow(p)` (RowsPage.kt:294-300). */
  focusRow(p: number): number {
    const pn: RowsPane = this.paneOf(p);
    const rows: R[] = this.rows(p);
    const last: number = Math.max(0, rows.length - 1);
    const k: string | null = pn.key;
    if (k === null) {
      return Math.min(Math.max(pn.focus.row, 0), last);
    }
    const i: number = rows.findIndex((r: R): boolean => this.keyOf(r) === k);
    return i >= 0 ? i : Math.min(Math.max(pn.focus.row, 0), last);
  }

  /** `down(r, now)` (RowsPage.kt:302-316): a finger landed on row `r`. */
  down(r: number, now: number): void {
    const rows: R[] = this.rows(this.pivot);
    if (r < 0 || r >= rows.length) {
      return;
    }
    this.lit.up();
    this.glow.clear();
    const pn: RowsPane = this.pane;
    const was: number = pn.focus.row;
    this.setFocus(pn, rows, r, now, true);
    pn.focus.setUnpress(was);
    if (!this.pressLook(rows[r])) {
      this.lit.drop();
      return;
    }
    this.lit.down(r, this.focusEnd);
    this.glow.down(r, now);
  }

  /** `cancel(now)` (RowsPage.kt:318-322). */
  cancel(now: number): void {
    this.lit.up();
    this.litUntil = Math.max(this.litUntil, this.focusEnd);
    this.glow.fade(now);
  }

  /** `cut()` (RowsPage.kt:324-327). */
  cut(): void {
    this.lit.up();
    this.glow.clear();
  }

  /** `tap(r, now)` (RowsPage.kt:329-338): the row was tapped; aim it into view. */
  tap(r: number, now: number): R | null {
    const rows: R[] = this.rows(this.pivot);
    if (r < 0 || r >= rows.length) {
      return null;
    }
    this.lit.up();
    this.glow.idleUp(now);
    this.litUntil = Math.max(this.litUntil, this.focusEnd);
    const t: number[] = this.tops(this.pivot);
    const h: number[] = this.heights(this.pivot);
    this.aimTo(ensureVisible(t[r], h[r], this.target(), this.view_, this.limit(this.pivot)),
      AimKind.Into);
    return rows[r];
  }

  /** `afterScroll(off, now)` (RowsPage.kt:340-349). */
  afterScroll(off: number, now: number): void {
    const pn: RowsPane = this.pane;
    pn.focus.dropUnpress();
    pn.px = off;
    pn.fitAt = -1;
    const rows: R[] = this.rows(this.pivot);
    const f: number = this.focusRow(this.pivot);
    const to: number = clampFocusToView(f, this.tops(this.pivot), this.heights(this.pivot), off,
      this.view_);
    if (to !== f) {
      this.setFocus(pn, rows, to, now, false);
    }
  }

  /** `target()` (RowsPage.kt:351). */
  target(): number {
    return this.aimKind_ !== AimKind.None ? this.aim_ : this.pane.px;
  }

  /** `aimTo(q, kind, ms, curve)` (RowsPage.kt:353-361). */
  aimTo(q: number, kind: AimKind, ms: number = Tok.motion_scroll, curve: Curve = Curves.easeIn): void {
    if (q === this.target()) {
      return;
    }
    this.pane.fitAt = -1;
    this.aim_ = q;
    this.aimMs_ = ms;
    this.aimCurve_ = curve;
    this.aimKind_ = kind;
    this.aimAt_++;
  }

  /** `aimEnded(at)` (RowsPage.kt:363-367). */
  aimEnded(at: number): void {
    if (at !== this.aimAt_) {
      return;
    }
    this.aimKind_ = AimKind.None;
    this.settle();
  }

  /** `stopAim()` (RowsPage.kt:369-372). */
  stopAim(): void {
    this.aimKind_ = AimKind.None;
    this.aimCut_++;
  }

  /**
   * `landAim()` (RowsPage.kt:374-379). The original hands the remaining delta to
   * the list's own scroll state; the port has no list to hand it to, so the aim
   * simply ends.
   */
  landAim(): void {
    if (this.aimKind_ !== AimKind.Drop && this.aimKind_ !== AimKind.Into) {
      return;
    }
    this.stopAim();
    this.settle();
  }

  /** `switching(now)` (RowsPage.kt:381). */
  switching(now: number): boolean {
    return this.switchAt_ !== null && now - this.switchAt_ < pivotSwitchEnd();
  }

  /** `side(now)` (RowsPage.kt:383-387). */
  side(now: number): number {
    if (this.switchAt_ === null || !this.switching(now)) {
      return this.pivot;
    }
    return this.motion.entering(now) ? this.pivot : this.switchFrom_;
  }

  /** `canSwitch(d)` (RowsPage.kt:388). */
  canSwitch(d: number): boolean {
    const to: number = this.pivot + d;
    return to >= 0 && to < this.groups_.length;
  }

  /** `motionActive(now)` (RowsPage.kt:390). */
  motionActive(now: number): boolean {
    return this.motion.active(now);
  }

  /** `haltList()` (RowsPage.kt:392-394): the port has no list touch to halt. */
  haltList(): void {
  }

  /** `switchTo(p, now)` (RowsPage.kt:396-414). */
  switchTo(p: number, now: number): boolean {
    const to: number = Math.min(Math.max(p, 0), Math.max(0, this.groups_.length - 1));
    if (to === this.pivot) {
      return false;
    }
    const from: number = this.motion.dragging ? this.motion.offset : 0.0;
    const left: string | null = this.pivot < this.groups_.length ? this.groups_[this.pivot].name : null;
    this.lit.drop();
    this.glow.clear();
    this.held = null;
    this.switchFrom_ = this.pivot;
    this.switchDir = to > this.pivot ? 1 : -1;
    this.switchFade = this.fade.at(now);
    this.show(to, now);
    this.last_ = this.groups_[to].name;
    if (left !== null) {
      this.moved(left, false);
    }
    this.fade.show(now);
    this.switchAt_ = now;
    this.motion.begin(now, this.switchDir, from);
    return true;
  }

  /** `drag(dxU, now)` (RowsPage.kt:416-420). */
  drag(dxU: number, now: number): void {
    if (!this.motion.dragging && this.motion.active(now)) {
      this.land();
    }
    this.motion.drag(dxU);
    this.drags++;
  }

  /** `release(now)` (RowsPage.kt:422-426). */
  release(now: number): void {
    if (!this.motion.dragging) {
      return;
    }
    this.motion.release(now);
    this.drags++;
  }

  /** `unpress(now)` (RowsPage.kt:428-434): a press that held focus ends. */
  unpress(now: number): void {
    const pn: RowsPane = this.pane;
    const rows: R[] = this.rows(this.pivot);
    if (!pn.focus.unpress(rows.length, now)) {
      return;
    }
    this.focusEnd = now;
    pn.key = this.keyOf(rows[pn.focus.row]);
  }

  /** `dropUnpress()` (RowsPage.kt:436). */
  dropUnpress(): void {
    this.panes.forEach((pn: RowsPane): void => {
      pn.focus.dropUnpress();
    });
  }

  /** `dragX(now, ppu)` (RowsPage.kt:438). */
  dragX(now: number, ppu: number): number {
    return this.switching(now) ? 0 : this.motion.dx(now, ppu);
  }

  /**
   * `show(p, now)` (RowsPage.kt:440-450): the pivot moves, the incoming pane
   * takes focus and scrolls its focused row into the window.
   */
  private show(p: number, now: number): void {
    this.pivot = p;
    const pn: RowsPane = this.paneOf(p);
    const rows: R[] = this.rows(p);
    if (rows.length === 0) {
      return;
    }
    const f: number = this.focusRow(p);
    this.setFocus(pn, rows, f, now, false);
    const top: number = this.tops(p)[f];
    const h: number = this.heights(p)[f];
    const want: number = Math.min(Math.max(pn.px, top + h - this.view_), top);
    pn.px = Math.min(Math.max(want, 0), this.limit(p));
  }

  /** `land()` (RowsPage.kt:452-455). */
  land(): void {
    this.switchAt_ = null;
    this.motion.end();
  }

  /** `edit(key, lift)` (RowsPage.kt:457-460). */
  edit(key: string | null, lift: boolean): void {
    this.editing = key;
    this.liftable = lift;
  }

  /** `lift(contentTop, panelTop)` (RowsPage.kt:462-474). */
  lift(contentTop: number, panelTop: number): boolean {
    if (!this.liftable) {
      return false;
    }
    const f: number = this.focusRow(this.pivot);
    const by: number = settingsLift(this.tops(this.pivot), this.heights(this.pivot), f,
      this.target(), contentTop, panelTop, px(Tok.gutter, this.ppu_));
    if (by <= 0) {
      return false;
    }
    const pn: RowsPane = this.pane;
    const was: RowsPane | null = this.lifted;
    if (was !== null && was !== pn) {
      was.reach = 0;
    }
    this.lifted = pn;
    pn.dropping = false;
    pn.reach = this.target() + by;
    this.aimTo(pn.reach, AimKind.Lift);
    return true;
  }

  /**
   * `drop(ms)` (RowsPage.kt:476-498) and `drop()` (RowsPage.kt:581-584).
   *
   * The original overloads the two: one lets a lifted list fall back, the other
   * is the page leaving the stack. ArkTS has no overloads, so `ms` is optional:
   * without it this is the page's own `drop`, which only clears the glow.
   */
  drop(ms?: number): void {
    if (ms === undefined) {
      this.glow.clear();
      return;
    }
    const pn: RowsPane | null = this.lifted;
    if (pn === null) {
      return;
    }
    if (pn !== this.pane || pn.reach === 0) {
      pn.reach = 0;
      this.lifted = null;
      return;
    }
    const base: number = this.base(this.pivot);
    if (Math.max(pn.px, this.target()) <= base) {
      pn.reach = 0;
      this.lifted = null;
      return;
    }
    pn.dropping = true;
    if (this.aimKind_ === AimKind.Drop && ms < this.aimMs_) {
      pn.fitAt = -1;
      this.aimMs_ = ms;
      this.aimAt_++;
    } else {
      this.aimTo(Math.min(this.target(), base), AimKind.Drop, ms, Curves.decel);
    }
    if (this.aimKind_ === AimKind.None) {
      this.settle();
    }
  }

  /** `settle()` (RowsPage.kt:500-506). */
  private settle(): void {
    const pn: RowsPane | null = this.lifted;
    if (pn === null || !pn.dropping) {
      return;
    }
    pn.dropping = false;
    pn.reach = 0;
    this.lifted = null;
  }

  /** `endEdit()` (RowsPage.kt:508-511). */
  endEdit(): void {
    this.editing = null;
    this.liftable = false;
  }

  /** `toTop(now)` (RowsPage.kt:513-519). */
  toTop(now: number): boolean {
    const rows: R[] = this.rows(this.pivot);
    if (rows.length === 0 || (this.focusRow(this.pivot) === 0 && this.pane.px === 0)) {
      return false;
    }
    this.setFocus(this.pane, rows, 0, now, false);
    this.aimTo(0, AimKind.Into);
    return true;
  }

  /**
   * `look(p, r, now)` (RowsPage.kt:521-538): how much of each part of row `r`
   * shows. `pn.focus.revision` / `lit.revision` are read for recomposition keys
   * and have no reader here.
   */
  look(p: number, r: number, now: number): SettingLook {
    const pn: RowsPane = this.paneOf(p);
    const mix: number = pn.focus.rowAlpha(r, now, 1, 0);
    const live: boolean = p === this.pivot;
    const title: number = live && this.lit.on(r, now) ? Tok.alpha_full
      : lerp(Tok.type_settingsItem_alphaDim, Tok.type_settingsItem_alpha, mix);
    const row: R | undefined = this.rows(p)[r];
    const edit: boolean = this.editing !== null && row !== undefined
      && this.keyOf(row) === this.editing;
    const va: number = lerp(Tok.settingsValueDim, Tok.settingsValueFocused, mix);
    return new SettingLook(title, edit ? Tok.alpha_full : va,
      lerp(Tok.type_settingsSub_alphaDim, Tok.type_settingsSub_alpha, mix),
      va / Tok.settingsValueFocused, live && this.glow.key === r ? this.glow.level(now) : null,
      edit);
  }

  /** `tick(now, thumb, moving)` (RowsPage.kt:540-544). */
  tick(now: number, thumb: boolean, moving: boolean): void {
    this.fade.track(thumb, moving, now);
    const k: number | null = this.glow.key;
    if (k !== null && !this.lit.on(k, now) && !this.glow.live(now)) {
      this.glow.clear();
    }
  }

  /** `animating(now)` (RowsPage.kt:546): is anything on the page still moving? */
  animating(now: number): boolean {
    return this.switching(now) || this.motion.active(now) || this.pane.focus.animating(now)
      || this.glow.moving(now) || this.fade.fading(now);
  }

  /**
   * `wakeAt(now)` (RowsPage.kt:548): the next moment the page needs a frame —
   * the lit row's flash, the glow's idle end, or the scrollbar's fade.
   */
  wakeAt(now: number): number | null {
    let best: number | null = null;
    if (this.litUntil > now) {
      best = this.litUntil;
    }
    const g: number | null = this.glow.due(now);
    if (g !== null && (best === null || g < best)) {
      best = g;
    }
    const fd: number = this.fade.wakeAt(now);
    if (fd >= 0 && (best === null || fd < best)) {
      best = fd;
    }
    return best;
  }

  /** `kind` (RowsPage.kt:142): a rows page moves like a hub page. */
  kindOf(): PageKind {
    return PageKind.Hub;
  }

  /**
   * `pivots` setter (RowsPage.kt:48-100): the new table of pivots.
   *
   * `restored` / `state()` are not ported, so the empty-table branch only keeps
   * the name of the pivot that was showing.
   */
  setPivots(v: RowPivot<R>[]): void {
    if (v === this.groups_) {
      return;
    }
    this.accept(v);
    const was: string | undefined = this.pivot < this.groups_.length
      ? this.groups_[this.pivot].name : undefined;
    const from: string | undefined = this.switchFrom_ < this.groups_.length
      ? this.groups_[this.switchFrom_].name : undefined;
    let kept: string | null = null;
    const cur: RowPivot<R> | undefined = this.groups_[this.pivot];
    if (cur !== undefined) {
      const pn: RowsPane | undefined = this.panes.get(cur.name);
      const k: string | null = pn === undefined ? null : pn.key;
      if (k !== null && this.rows(this.pivot).some((r: R): boolean => this.keyOf(r) === k)) {
        kept = k;
      }
    }
    const left: string | null = this.last_;
    const before: number[] = this.tops(this.pivot);
    if (this.listView()) {
      for (let p = 0; p < this.groups_.length; p++) {
        const g: RowPivot<R> = this.groups_[p];
        if (g.rows.length === 0 || v.some((n: RowPivot<R>): boolean =>
          n.name === g.name && sameRows(n.rows, g.rows))) {
          continue;
        }
        const pn: RowsPane = this.paneOf(p);
        pn.was = g.rows.length;
        pn.offset = this.tops(p)[this.focusRow(p)] - pn.px;
      }
    }
    if (v.length === 0 && this.held === null && was !== undefined) {
      this.held = was;
    }
    this.groups_ = v;
    const at: number = v.findIndex((g: RowPivot<R>): boolean => g.name === was);
    const max: number = Math.max(0, v.length - 1);
    this.pivot = at >= 0 ? at : Math.min(Math.max(this.pivot, 0), max);
    const back: number = v.findIndex((g: RowPivot<R>): boolean => g.name === from);
    this.switchFrom_ = back >= 0 ? back : Math.min(Math.max(this.switchFrom_, 0), max);
    this.resync();
    this.panes.forEach((pn: RowsPane): void => {
      pn.was = -1;
      pn.offset = null;
    });
    const after: number[] = this.tops(this.pivot);
    let same: boolean = after.length === before.length;
    for (let i = 0; same && i < after.length; i++) {
      same = after[i] === before[i];
    }
    if (!this.listView() && !same) {
      this.resets++;
    }
    const now: RowPivot<R> | undefined = this.groups_[this.pivot];
    if (kept !== null && now !== undefined && now.name === was) {
      const rows: R[] = this.rows(this.pivot);
      if (!rows.some((r: R): boolean => this.keyOf(r) === kept)) {
        const pn: RowsPane = this.pane;
        if (pn.focus.row >= 0 && pn.focus.row < rows.length) {
          pn.key = this.keyOf(rows[pn.focus.row]);
        }
      }
    }
    if (now !== undefined) {
      this.last_ = now.name;
      if (left !== null && now.name !== left) {
        this.moved(left, true);
      }
    }
    this.landed();
    this.poke();
  }
}
