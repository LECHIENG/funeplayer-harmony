// Ported 1:1 from kit/screens/.../music/hub/Hub.kt lines 370-1063
// (GPL-3.0-or-later).
//
// The hub page's model: which pivot is showing, what a tap on any cell means,
// what a long press opens, how the folder stack moves, and what the status line
// says. `HubState` holds what survives a page switch; this class is the verb set
// on top of it.
//
// What is here and what is not.
//   * Here: every decision — `role`, `grid`, `leadRow`, `gridRow`, `act`,
//     `target`, `onLabel`, `jumpTo`, `focusSection`, `avail`, `revised`,
//     `enter`/`up`/`settleFolder`, `regrid`, `select`/`switchTo`, the pivot
//     motion verbs, the search field verbs, `line`/`foundText`/`ready`.
//   * Not here yet: the library read path — `base`, `read`, `write`, `load`,
//     `migrate`, `anchorAt`, `restoreRow`, `retry`, `show`, `thumbs`,
//     `play`, and `folderOrder` which only `write` calls (Hub.kt
//     793-1057). Those need a live `LibraryView`; they are the
//     next step and are listed here so nothing looks finished that is not.
//
// Fidelity notes.
//   * `mutableStateOf` and friends become plain fields (one frame callback).
//   * Two name clashes with ArkTS rules, both renamed and marked at the site:
//     `found` is a field *and* a method in the original, so the method is
//     `foundText`; `land(now)` (the search landing) collides with `land()` (the
//     pivot switch ending), so it is `landSearch`.
//   * `suspend` is dropped everywhere it survives: the port's library answers
//     synchronously, so an `await` would only add a tick.

import {
  ArtRef, Card, Kind, LibraryCaps, LibraryState, Listing, Row, ScanProgress, TrackIds,
} from '../../../api/Library';
import type { LibraryView } from '../../../api/Library';
import { ArtKey } from '../../../art/Art';
import type { ArtImage } from '../../../art/Art';
import { JumpGrid, JumpScroll, jumpScroll } from '../../../JumpGrid';
import { fxMul, fxU } from '../../../Fonts';
import { PivotMotion } from '../../../motion/Motion';
import { ThumbFade } from '../../../np/ThumbFade';
import { PlayerState } from '../../../np/Track';
import { RowKind, RowModel } from '../../../Rows';
import { Section } from '../../../Section';
import { PageKind } from '../../../stack/PageStack';
import type { ListTouch } from '../../../touch/Arbiter';
import { HUB_ALBUMS, MusicPage } from '../MusicPage';
import { PivotPage, pivotSwitchEnd } from '../PivotPage';
import { favsAct, favsTarget, listAct, listTarget, favsRow, listRow, nowRow } from '../lists/PlaylistRows';
import { SheetFrom, SheetKind, SheetTarget } from '../overlay/Sheets';
import { SearchQuery, searchBytes } from '../search/SearchQuery';
import {
  FAVS_CELL, HUB_ARTISTS, HUB_FOLDERS, HUB_GENRES, HUB_PLAYLISTS, HUB_SONGS,
  LABEL_CELL, NO_CELL, NOW_CELL, HubPlaying, hubCollection, hubMap, hubThumbs, letterOf, songsLabel,
} from './HubMap';
import {
  MusicSet, QUERY_CELL, SearchSet, cardLine, hubLineOf, hubPick, HubPick, scanShown, scanSongs,
} from './HubSet';
import type { HubSet } from './HubSet';
import { HubPane } from './HubPane';
import { HubState } from './HubState';
import { FolderLevel, HubAct, HubFollow, HubPlace, LibraryMark } from './HubTypes';

/** `Section.count`: how many first-letter sections a library can have. */
const SECTION_COUNT: number = 38;

export class HubModel extends PivotPage {
  private readonly st: HubState;
  /** `playing`: what the player is on, so the hub can ring it. */
  playing: HubPlaying = new HubPlaying();
  /** `scanning`: the library is scanning, so the status line says so. */
  scanning: boolean = false;
  /** `found`: how many songs the scan has found so far. */
  found: number = 0;
  /** `generation`: the library generation the maps were built from. */
  generation: number = -1;
  /** `revisions`: the playlists/favorites revision pair last read. */
  revisions: number[] = [-1, -1];
  /** `restoring`: a saved anchor has not been applied yet. */
  restoring: boolean = true;
  /** `cols`: how many columns the grid pivot uses. */
  cols: number = 1;
  /** `jump`: the section list the scrubber draws. */
  readonly jump: JumpGrid = new JumpGrid();
  /** `switchAt`: when the current pivot switch started, or null. */
  switchAt: number | null = null;
  /** `switchFrom`: the pivot the switch came from. */
  switchFrom: number = 0;
  /** `switchFade`: the thumb fade level when the switch started. */
  switchFade: number = 1;
  /** `motion`: the page's horizontal offset while switching. */
  readonly motion: PivotMotion = new PivotMotion();
  /** `drags`: bumped on every drag frame, so the host redraws. */
  drags: number = 0;
  /** `aimAt`: bumped on every scroll-to request. */
  aimAt: number = 0;
  /** `aim`: the row the list should scroll to. */
  aim: number = 0;
  /** `aimCut`: bumped to cancel a pending aim. */
  aimCut: number = 0;
  /** `aimJump`: the section-scrub request, when one is in flight. */
  aimJump: JumpScroll | null = null;
  /** `aimU`: how far into `aimJump` the scrubber is. */
  aimU: number = 0;
  /** `jumpPick`: which jump cell is held, or -1. */
  jumpPick: number = -1;
  /** `colPick`: which letter column is held, or -1. */
  colPick: number = -1;
  /** `hidden`: when the page was last hidden, or -1. */
  hidden: number = -1;
  /** `noted`: a playlist to keep in view across a library change. */
  noted: HubFollow | null = null;
  /** `pivots`: bumped whenever the pivot changes, so a stale follow is dropped. */
  private pivots: number = 0;
  /**
   * `search`: the field, when this hub is a search page.
   *
   * Note what the original does: this is a `val`, so it is built once, from the
   * set the model was constructed with. A later `swap` replaces the set but not
   * this object, and `done()` keeps driving the old one. That is the shipped
   * behaviour, so it is the ported behaviour.
   */
  private readonly q: SearchQuery | null;
  /**
   * `lists`: the row lists a gesture arbiter must route a finger to.
   *
   * The host builds one `ListTouch` per pane and hands the array over; until it
   * does, `haltList` / `toTop` read as idle, which is the truth for a hub whose
   * lists have not been built yet.
   */
  private listTouches: ListTouch[] = [];

  constructor(entry: number, page: MusicPage, st?: HubState) {
    super(entry, page);
    this.st = st === undefined ? new HubState() : st;
    const first = this.st.set;
    this.q = first instanceof MusicSet ? null : new SearchQuery((first as SearchSet).text());
    // The panes were built before this model existed, so each guessed the
    // library's own pivots. Hand the set over and read them again through it —
    // `read`/`write` (Hub.kt:810-868) ask the model for the role, the grid pivot
    // and the lead cells, and the pane now holds what the model would answer.
    for (let p = 0; p < this.st.panes.length; p++) {
      const pn = this.st.panes[p];
      pn.set = first;
      pn.rebuild();
    }
    const m0 = this.pane().map;
    this.cols = m0 === null ? 1 : m0.cols;
  }

  /** `panes`: one per pivot, in pivot order. */
  panes(): HubPane[] {
    return this.st.panes;
  }

  /** `pane`: the pane of the pivot that is showing. */
  pane(): HubPane {
    return this.st.panes[this.pivot];
  }

  /** `set`: the pivots this hub is showing. */
  set(): HubSet {
    return this.st.set;
  }

  /** `folder`: the folder the folder pivot is showing. */
  folder(): number {
    return this.st.folder;
  }

  /** `atRoot`: is the folder pivot at the root? */
  atRoot(): boolean {
    return this.st.folder === this.st.base;
  }

  /** `path`: the folder breadcrumb, outermost first. */
  path(): string[] {
    return this.st.levels.map((l: FolderLevel): string => l.name);
  }

  /** `carded`: the hub is showing a card/scan notice instead of the grid. */
  carded(): boolean {
    return this.set() instanceof MusicSet && cardLine(this.card).length > 0;
  }

  /** `songs`: how many songs the library holds, or -1. */
  songs(): number {
    return this.st.songs;
  }

  /** `fade`: the shared scrollbar fade. */
  fade(): ThumbFade {
    return this.st.fade;
  }

  /** `kind`: how the page stack treats this pivot. */
  kindOf(): PageKind {
    return this.set().kind(this.pivot);
  }

  /** `role(p)`: which library listing pivot `p` reads. */
  role(p: number): number {
    return this.set().role(p);
  }

  /** `grid(p)`: is pivot `p` drawn as a grid? */
  grid(p: number): boolean {
    return p === this.set().grid();
  }

  /** `leadRow(p, r)`: is row `r` a lead row (a full-width header)? */
  leadRow(p: number, r: number): boolean {
    const m = this.st.panes[p].map;
    return m === null ? false : m.isLead(r);
  }

  /** `gridRow(p, r)`: a row of the grid, as opposed to a lead row. */
  gridRow(p: number, r: number): boolean {
    return this.grid(p) && !this.leadRow(p, r);
  }

  /** `search`: the field, when this hub is a search page. */
  search(): SearchQuery | null {
    return this.q;
  }

  /** `committed()`: the query that was accepted, or "". */
  committed(): string {
    const s = this.set();
    return s instanceof MusicSet ? '' : (s as SearchSet).text();
  }

  /** `queryText()`: what the field shows — the live text, or the committed one. */
  queryText(): string {
    const q = this.search();
    if (q === null) {
      return '';
    }
    return q.open ? q.text : this.committed();
  }

  /** `openField()`: focus the field, or re-show it if it is already open. */
  openField(): void {
    const q = this.search();
    if (q === null) {
      return;
    }
    if (q.open) {
      q.show();
      return;
    }
    q.openField(this.committed());
  }

  /** `typed(t)`: the field's text changed. */
  typed(t: string): void {
    const q = this.search();
    if (q === null) {
      return;
    }
    q.text = t;
    q.fresh = false;
  }

  /** `blur()`: the field lost focus. */
  blur(): void {
    const q = this.search();
    if (q !== null) {
      q.shut(this.committed());
    }
  }

  /** `closeField()`: dismiss the field; true when there is no query left. */
  closeField(): boolean {
    const q = this.search();
    if (q === null) {
      return false;
    }
    q.shut(this.committed());
    return this.committed().length === 0;
  }

  /** `swap(t)`: commit a new query and re-list every pivot for it. */
  private swap(t: string): void {
    this.dropNote();
    this.st.set = new SearchSet(t);
    for (let p = 0; p < this.st.panes.length; p++) {
      const pn = this.st.panes[p];
      pn.set = this.st.set;
      pn.into(this.set().listing(p, 0));
    }
  }

  /** `done()`: accept what was typed; false when the query is empty. */
  done(): boolean {
    const q = this.search();
    if (q === null) {
      return false;
    }
    const t = q.text;
    if (searchBytes(t) < 1) {
      return false;
    }
    const same = t === this.committed();
    if (!same) {
      this.swap(t);
    }
    q.shut(t);
    q.committed(true);
    return true;
  }

  /** `hits(p)`: how many sections pivot `p` matched, or -1 before its read. */
  hits(p: number): number {
    const s = this.st.panes[p].sections;
    return s === null ? -1 : s.length;
  }

  /** `foundText(p)`: "no artists found", when a search matched nothing. */
  foundText(p: number): string {
    if (this.search() !== null && this.st.panes[p].map !== null && this.hits(p) === 0) {
      return `no ${this.set().pivots()[p]} found`;
    }
    return '';
  }

  /**
   * `landSearch(now)`: the search results arrived; show the first pivot that
   * matched and put focus at its top.
   */
  landSearch(now: number): boolean {
    const q = this.search();
    if (q === null) {
      return false;
    }
    const empty = this.st.panes.some((pn: HubPane): boolean => pn.map === null);
    if (!q.landing || empty) {
      return false;
    }
    let to = 0;
    for (let i = 0; i < this.st.panes.length; i++) {
      if (this.hits(i) > 0) {
        to = i;
        break;
      }
    }
    this.select(to);
    const pn = this.pane();
    pn.setFocus(0, 0, now, false);
    pn.col = 0;
    pn.track.q = 0;
    q.landing = false;
    return true;
  }

  /** `state()`: what the page stack must keep to restore this page. */
  state(): Object[] | null {
    const q = this.search();
    return q === null ? null : [this.committed()];
  }

  /** `restoreState(v)`: put back a committed query. */
  restoreState(v: Object[]): void {
    const q = this.search();
    if (q === null || v.length === 0) {
      return;
    }
    const t: string = String(v[0]);
    if (t === this.committed()) {
      return;
    }
    this.swap(t);
    q.shut(t);
  }

  /** `line(p)`: the status line under the grid. */
  line(p: number): string {
    if (this.carded()) {
      return cardLine(this.card);
    }
    const m = this.st.panes[p].map;
    return hubLineOf(this.set(), p, this.scanning, this.found, this.st.songs,
      m === null ? 0 : m.count, this.generation);
  }

  /**
   * `ready()`: is there anything to draw?
   *
   * An empty search, a card notice and a scan notice are all "ready" — they are
   * the content. Otherwise the first row that maps to a real index has to have
   * been read.
   */
  ready(): boolean {
    if (this.search() !== null && this.committed().length === 0) {
      return true;
    }
    if (this.carded() || scanShown(this.scanning, scanSongs(this.generation, this.st.songs))) {
      return true;
    }
    const pn = this.pane();
    const m = pn.map;
    if (m === null) {
      return false;
    }
    for (let row = pn.track.first; row < m.count; row++) {
      const idx = m.indices(row, row);
      if (idx === null) {
        continue;
      }
      return pn.row(idx[0]) !== null;
    }
    return true;
  }

  /** `poke()`: wake the pump. */
  poke(): void {
    this.wakeSends = this.wakeSends + 1;
  }

  /** How many times the pump was poked; the host's wake channel, counted. */
  wakeSends: number = 0;

  /** `animating(now)`: is anything on this page still moving? */
  animating(now: number): boolean {
    const pn = this.pane();
    const m = pn.map;
    return this.switching(now) || this.motion.active(now) || pn.focus.animating(now)
      || pn.press.staleIn(pn.track.first, pn.track.rowAt(pn.track.q + pn.track.view - 1),
        m === null ? 1 : m.cols, now)
      || pn.glow.glow.moving(now) || pn.glow.back.moving(now) || this.st.fade.fading(now);
  }

  /** `wakeAt(now)`: the next frame that would change something, if any. */
  wakeAt(now: number): number | null {
    const a = this.pane().press.due(now);
    const b = this.st.fade.wakeAt(now);
    const list: number[] = [];
    if (a !== null) {
      list.push(a);
    }
    if (b >= 0) {
      list.push(b);
    }
    let best: number | null = null;
    for (const v of list) {
      best = best === null ? v : Math.min(best, v);
    }
    return best;
  }

  /** `tick(now, thumb, moving)`: advance the fade and drop rings that went out. */
  tick(now: number, thumb: boolean, moving: boolean): void {
    this.st.fade.track(thumb, moving, now);
    const pn = this.pane();
    const glows = [pn.glow.glow, pn.glow.back];
    for (const g of glows) {
      if (g.key === null) {
        continue;
      }
      const i = pn.item(g.key, 0);
      if (!pn.press.framed(i, now) && pn.press.lit(i, now) === 0) {
        g.clear();
      }
    }
  }

  /** `switching(now)`: is a pivot switch still in flight? */
  switching(now: number): boolean {
    const at = this.switchAt;
    return at === null ? false : now - at < pivotSwitchEnd();
  }

  /** `canSwitch(d)`: is there a pivot `d` away? */
  canSwitch(d: number): boolean {
    return this.pivot + d >= 0 && this.pivot + d < this.st.panes.length;
  }

  /** `motionActive(now)`. */
  motionActive(now: number): boolean {
    return this.motion.active(now);
  }

  /** `haltList()`: stop the showing pivot's list. */
  haltList(): void {
    const t = this.listTouches.length > this.pivot ? this.listTouches[this.pivot] : null;
    if (t !== null && t !== undefined) {
      t.halt();
    }
  }

  /** `switchTo(p, now)`: slide to pivot `p`. */
  switchTo(p: number, now: number): boolean {
    const to = Math.min(Math.max(p, 0), this.st.panes.length - 1);
    if (to === this.pivot) {
      return false;
    }
    this.dropNote();
    const from = this.motion.dragging ? this.motion.offset : 0;
    const pn = this.pane();
    pn.press.reset();
    pn.glow.off();
    this.switchFrom = this.pivot;
    this.switchDir = to > this.pivot ? 1 : -1;
    this.switchFade = this.st.fade.at(now);
    this.pivot = to;
    this.st.fade.show(now);
    this.switchAt = now;
    this.motion.begin(now, this.switchDir, from);
    return true;
  }

  /** `land()`: the switch is over. */
  land(): void {
    this.switchAt = null;
    this.motion.end();
  }

  /** `select(p)`: jump to pivot `p` with no animation. */
  select(p: number): void {
    const to = Math.min(Math.max(p, 0), this.st.panes.length - 1);
    if (to !== this.pivot) {
      this.dropNote();
    }
    this.pivot = to;
    this.land();
  }

  /** `dropNote()`: forget the playlist being followed. */
  private dropNote(): void {
    this.noted = null;
    this.pivots = this.pivots + 1;
  }

  /** `followFrom(id, ppu)`: start following a playlist row through a reload. */
  followFrom(id: number, ppu: number): HubFollow | null {
    if (!(this.set() instanceof MusicSet)) {
      return null;
    }
    const pn = this.st.panes[HUB_PLAYLISTS];
    const m = pn.map;
    if (m === null) {
      return null;
    }
    let row = -1;
    for (let r = 0; r < m.count; r++) {
      const rr = pn.row(m.indexAt(r));
      if (rr !== null && rr.kind === Kind.Playlist && rr.id === id) {
        row = r;
        break;
      }
    }
    if (row < 0) {
      return null;
    }
    return new HubFollow(id, m.indexAt(row), (pn.track.q - pn.track.topOf(row)) / ppu, this.pivots);
  }

  /** `follow(f, r0)`: keep a followed playlist's row in view after a reload. */
  follow(f: HubFollow, r0: number): void {
    if (!(this.set() instanceof MusicSet) || f.pivots !== this.pivots) {
      return;
    }
    this.noted = f;
    const pn = this.st.panes[HUB_PLAYLISTS];
    if (pn.gen >= 0 && pn.lists > r0) {
      pn.stale();
    }
  }

  /** `drag(dxU)`: the finger moved `dxU` units horizontally. */
  drag(dxU: number, now: number): void {
    if (!this.motion.dragging && this.motion.active(now)) {
      this.land();
    }
    this.motion.drag(dxU);
    this.drags = this.drags + 1;
  }

  /** `release(now)`: the finger lifted. */
  release(now: number): void {
    if (!this.motion.dragging) {
      return;
    }
    this.motion.release(now);
    this.drags = this.drags + 1;
  }

  /** `unpress(now)`: the showing pane's press ended. */
  unpress(now: number): void {
    this.pane().unpress(now);
  }

  /** `dropUnpress()`: forget every pane's held press. */
  dropUnpress(): void {
    for (const pn of this.st.panes) {
      pn.focus.dropUnpress();
    }
  }

  /** `dragX(now, ppu)`: the page's horizontal offset in pixels. */
  dragX(now: number, ppu: number): number {
    return this.switching(now) ? 0 : this.motion.dx(now, ppu);
  }

  /** `toTop(now)`: the showing pivot was asked for again — scroll it home. */
  toTop(now: number): boolean {
    const pn = this.pane();
    const m = pn.map;
    if (m === null) {
      return false;
    }
    if (m.count === 0) {
      return false;
    }
    const lead = this.onLabel(this.pivot, 0) ? 1 : 0;
    if (pn.focus.row === lead && pn.col === 0 && pn.track.q === 0) {
      return false;
    }
    this.haltList();
    pn.setFocus(lead, 0, now, false);
    this.aimTo(0);
    return true;
  }

  /** `aimTo(q)`: ask the list to scroll to row offset `q`. */
  aimTo(q: number): void {
    this.aimJump = null;
    this.aim = q;
    this.aimAt = this.aimAt + 1;
  }

  /** `jumpAim(j, u)`: ask the list to follow a section scrub. */
  jumpAim(j: JumpScroll, u: number): void {
    this.aimJump = j;
    this.aimU = u;
    this.aim = Math.round(j.to * u);
    this.aimAt = this.aimAt + 1;
  }

  /** `stopAim()`: cancel a pending aim. */
  stopAim(): void {
    this.aimCut = this.aimCut + 1;
  }

  /** `resetPresses()`: drop every ring and wake the pump. */
  resetPresses(): void {
    for (const p of this.st.panes) {
      p.press.reset();
      p.glow.off();
    }
    this.poke();
  }

  /** `onLabel(p, row)`: is this cell the folder breadcrumb at the root? */
  onLabel(p: number, row: number): boolean {
    return this.role(p) === HUB_FOLDERS && this.st.panes[p].cell(row, 0) === LABEL_CELL;
  }

  /** `jumpTo(section, now)`: focus the row of a section; the row, or null. */
  jumpTo(section: number, now: number): number | null {
    const pn = this.pane();
    const m = pn.map;
    if (m === null) {
      return null;
    }
    const row = m.rowOf(section);
    if (row < 0) {
      return null;
    }
    pn.setFocus(row, m.colOf(section), now, false);
    return row;
  }

  /** `focusSection()`: which section the focused cell is in, or -1. */
  focusSection(): number {
    const pn = this.pane();
    const m = pn.map;
    if (m === null || m.count === 0) {
      return -1;
    }
    return m.sectionAt(pn.focus.row, pn.col, pn.sections === null ? [] : pn.sections);
  }

  /** `avail()`: which sections have anything in them. */
  avail(): boolean[] {
    const m = this.pane().map;
    if (m !== null) {
      return m.avail();
    }
    const none: boolean[] = [];
    for (let i = 0; i < SECTION_COUNT; i++) {
      none.push(false);
    }
    return none;
  }

  /** `revised(lists, favs)`: the playlists changed, so the pane is stale. */
  revised(lists: number, favs: number): boolean {
    if (!(this.set() instanceof MusicSet)) {
      return false;
    }
    const pn = this.st.panes[HUB_PLAYLISTS];
    if (pn.map === null || pn.gen < 0 || (lists === pn.lists && favs === pn.favs)) {
      return false;
    }
    pn.stale();
    return true;
  }

  /**
   * `rowModel(p, r)`: the RowModel for one hub cell — HubPaint.kt:74-102.
   *
   * The playlists branch needs `nowRow` / `favsRow` / `listRow`, which are the
   * drawing half of the lists page and land with M5 (see PlaylistRows.ets), so a
   * playlists cell answers null here and draws nothing.
   */
  rowModel(p: number, r: number): RowModel | null {
    const pn = this.st.panes[p];
    const v = pn.cell(r, 0);
    const k = this.role(p);
    const collection = hubCollection(k);
    const l = letterOf(v);
    if (l >= 0) {
      // Divider: the letter, in a collection tile when the pivot is a collection.
      return new RowModel(RowKind.Divider, Section.letter(l), '', '', '', '', false, false,
        false, false, false, false, false, false, collection, k === HUB_SONGS);
    }
    if (v === NO_CELL || v === LABEL_CELL) {
      return null;
    }
    if (v === QUERY_CELL) {
      const q = this.search();
      return new RowModel(RowKind.Item, this.queryText(), '', '', '',
        q !== null && q.open ? q.word : '');
    }
    if (k === HUB_PLAYLISTS) {
      // HubPaint.kt:83-88: the two reserved cells, then the playlists.
      if (v === NOW_CELL) {
        return nowRow(this.playing.queue);
      }
      if (v === FAVS_CELL) {
        return favsRow(pn.favorites, this.playing.favorites());
      }
      const row = pn.row(v);
      return row === null ? null : listRow(row, this.playing.list(row.id));
    }
    const row = pn.row(v);
    if (row === null) {
      return null;
    }
    const pl = this.playing;
    if (k === HUB_ARTISTS) {
      // primary, collection, ring, accent
      return new RowModel(RowKind.Item, row.title, '', '', '', '', false, pl.artist(row.id),
        false, true, false, false, false, false, true);
    }
    if (k === HUB_SONGS) {
      // primary, secondary, album, song, accent
      return new RowModel(RowKind.Item, row.title, row.sub,
        row.album === null ? '' : row.album, '', '', false, pl.song(row.id), false, false,
        false, false, false, false, false, true);
    }
    if (k === HUB_GENRES) {
      // primary, collection, bold, ring, accent
      return new RowModel(RowKind.Item, row.title, '', '', '', '', false, pl.genre(row.id),
        true, true, false, false, false, false, true);
    }
    if (row.kind === Kind.Folder) {
      // primary, secondary = "n songs", bold, accent
      return new RowModel(RowKind.Item, row.title,
        songsLabel(row.count === null ? 0 : row.count), '', '', '', false, pl.folder(row.id), true);
    }
    // A song inside a folder listing: number, libSub, accent.
    return new RowModel(RowKind.Item, row.title, row.sub, '', `${v - pn.folders + 1}`, '',
      false, pl.song(row.id), false, false, false, false, false, false, false, false, true);
  }

  /**
   * `play(v, state)`: remember what is on air, so the hub can light its row —
   * Hub.kt:1050-1053. The port's `PlayerState` carries no `origin`, so
   * `HubPlaying.list()` and `favorites()` stay false here.
   */
  play(v: LibraryView, state: PlayerState): void {
    const t = state.track;
    this.playing = new HubPlaying(t, t === null ? null : v.trackIds(t), null, state.queueSize);
  }

  /**
   * `thumbs(v, p, firstRow, lastRow, most)`: the covers behind the artist and
   * genre rows in that window — Hub.kt:1026-1040.
   *
   * Each row reads its own albums listing (`ArtistAlbums` / `GenreAlbums`) and
   * keeps the `Row.art` refs plus the first album's id, so a pane never reads
   * the same row twice (`firsts` is the memo). Putting them on screen is the
   * hub's drawing half and lands with M4.
   */
  thumbs(v: LibraryView, p: number, firstRow: number, lastRow: number, most: number,
    caps: LibraryCaps = new LibraryCaps()): void {
    const k = this.role(p);
    if (!hubThumbs(k)) {
      return;
    }
    if (k === HUB_GENRES && !caps.genreAlbums) {
      return;
    }
    const pn = this.st.panes[p];
    const m = pn.map;
    if (m === null) {
      return;
    }
    const from: number = Math.max(0, firstRow);
    const to: number = Math.min(m.count - 1, lastRow);
    for (let row = from; row <= to; row++) {
      const r = pn.row(m.indexAt(row));
      if (r === null) {
        continue;
      }
      if (pn.firsts.has(r.id)) {
        continue;
      }
      const l = k === HUB_ARTISTS ? Listing.artistAlbums(r.id) : Listing.genreAlbums(r.id);
      const rows: Row[] = v.page(l, 0, most).rows;
      const refs: (ArtRef | null)[] = [];
      for (let i = 0; i < rows.length; i++) {
        refs.push(rows[i].art);
      }
      pn.readThumbs(r.id, refs, rows.length > 0 ? rows[0].id : -1);
    }
  }

  /**
   * `art`: the covers the grid draws, by `ArtKey.Cover(ref, px)` — Hub.kt:416.
   *
   * A key is absent until its cover has been read and holds null when the read
   * found nothing; `boxed` (HubPaint.kt:220) is what tells the two apart, so a
   * tile shows its name only once the cover is known to be missing.
   */
  readonly art: Map<string, ArtImage | null> = new Map<string, ArtImage | null>();

  /**
   * `art(v, cache, ref, px)` — Hub.kt:1034-1046: read one cover into the map.
   *
   * The original is `suspend` and reads through `cache.cover(ref, px) { v.art(ref, px) }`.
   * The port's cover cache lives on the host (`LocalLibrary.cover`), so the read
   * is handed in as `load`. Returns true when the read refused, which is the
   * original's `refused`.
   */
  async readArt(ref: ArtRef, px: number,
    load: (ref: ArtRef, px: number) => Promise<ArtImage | null>,
    peek?: (ref: ArtRef, px: number) => ArtImage | null): Promise<boolean> {
    const k: string = ArtKey.cover(ref.toString(), px);
    if (this.art.has(k)) {
      return false;
    }
    if (peek !== undefined) {
      const hit: ArtImage | null = peek(ref, px);
      if (hit !== null) {
        this.art.set(k, hit);
        return false;
      }
    }
    try {
      const b: ArtImage | null = await load(ref, px);
      this.art.set(k, b);
      return false;
    } catch (e) {
      return true;
    }
  }

  /** `keepArt(keys)` — Hub.kt:1055-1057: drop every cover outside the window. */
  keepArt(keys: Set<string>): void {
    const all: string[] = Array.from(this.art.keys());
    for (let i = 0; i < all.length; i++) {
      if (!keys.has(all[i])) {
        this.art.delete(all[i]);
      }
    }
  }

  /**
   * `act(p, row, col, ring)`: what a tap on a cell means.
   *
   * The order of the tests is the whole behaviour: a letter cell jumps, the query
   * cell opens the field, empty and label cells do nothing, and only then does the
   * pivot decide. The playlists pivot has two sentinel rows before its rows; the
   * artists pivot plays on a long press but opens the artist on a tap; a folder
   * row enters; every other row plays.
   */
  act(p: number, row: number, col: number, ring: boolean): HubAct {
    const pn = this.st.panes[p];
    const v = pn.cell(row, col);
    const l = letterOf(v);
    if (l >= 0) {
      return HubAct.jump(l);
    }
    if (v === QUERY_CELL) {
      return HubAct.query();
    }
    if (v === NO_CELL || v === LABEL_CELL) {
      return HubAct.none();
    }
    const k = this.role(p);
    if (k === HUB_PLAYLISTS) {
      if (v === NOW_CELL) {
        return HubAct.nowPlaying();
      }
      if (v === FAVS_CELL) {
        return favsAct(pn.favorites, pn.gen, this.set().from());
      }
      const r0 = pn.row(v);
      return r0 === null ? HubAct.none() : listAct(r0, pn.gen, SheetFrom.Hub);
    }
    const r = pn.row(v);
    if (r === null) {
      return HubAct.none();
    }
    switch (k) {
      case HUB_ALBUMS:
        return HubAct.album(r.id);
      case HUB_ARTISTS:
        return ring ? HubAct.play(Listing.artistTracks(r.id), 0) : HubAct.artist(r.id);
      case HUB_SONGS:
        return HubAct.play(pn.listing, v);
      case HUB_GENRES:
        return HubAct.play(Listing.genreTracks(r.id), -1);
      default:
        return r.kind === Kind.Folder
          ? HubAct.enter(r.id, r.title)
          : HubAct.play(Listing.folderTracks(this.folder()), this.folderStart(pn, v));
    }
  }

  /**
   * `target(p, row, col)`: what a long press opens.
   *
   * Null for a cell that is not a row (a letter, the query field, the label, the
   * now-playing row), and null while a notice is showing — a long press on a card
   * notice must not open a sheet about a row that is not there.
   */
  target(p: number, row: number, col: number): SheetTarget | null {
    if (this.carded() || scanShown(this.scanning, scanSongs(this.generation, this.st.songs))) {
      return null;
    }
    const pn = this.st.panes[p];
    const v = pn.cell(row, col);
    if (letterOf(v) >= 0 || v === NO_CELL || v === LABEL_CELL || v === NOW_CELL) {
      return null;
    }
    const g = pn.gen;
    const k = this.role(p);
    const from = this.set().from();
    if (k === HUB_PLAYLISTS && v === FAVS_CELL) {
      return favsTarget(pn.favorites, g, from);
    }
    const r = pn.row(v);
    if (r === null) {
      return null;
    }
    switch (k) {
      case HUB_ALBUMS:
        return new SheetTarget(SheetKind.Album, r.title, Listing.albumTracks(r.id), g, 0, null,
          Kind.Album, r.id, 0, false, -1, -1, 0, 0, true, null, from);
      case HUB_ARTISTS:
        return new SheetTarget(SheetKind.Artist, r.title, Listing.artistTracks(r.id), g, 0, null,
          Kind.Artist, r.id, 0, false, -1, -1, 0, 0, true, null, from);
      case HUB_SONGS:
        return new SheetTarget(SheetKind.Song, r.title, pn.listing, g, v, r.id, Kind.Song, r.id,
          0, false, -1, -1, 0, 0, true, null, from);
      case HUB_GENRES:
        return new SheetTarget(SheetKind.Genre, r.title, Listing.genreTracks(r.id), g, 0, null,
          null, r.id, 0, false, -1, -1, 0, 0, true, null, SheetFrom.Hub);
      case HUB_PLAYLISTS:
        return listTarget(r, g, SheetFrom.Hub);
      default:
        if (r.kind === Kind.Folder) {
          return new SheetTarget(SheetKind.Folder, r.title, Listing.folderTracks(r.id), g, 0, null,
            null, r.id, 0, false, -1, -1, 0, 0, true, null, SheetFrom.Hub);
        }
        return new SheetTarget(SheetKind.Song, r.title, Listing.folderTracks(this.folder()), g,
          this.folderStart(pn, v), r.id, Kind.Song, r.id, 0, false, -1, -1, 0, 0, true, null,
          SheetFrom.Hub);
    }
  }

  /**
   * `folderStart(pn, index)`: the track index a folder row's song would have.
   *
   * A folder listing interleaves folders and songs, and a folder row stands for
   * all of its songs, so the play index is the song count of the folders above it
   * plus its own offset.
   */
  private folderStart(pn: HubPane, index: number): number {
    const rows = pn.whole;
    if (rows === null) {
      return 0;
    }
    let folders = 0;
    let songs = 0;
    for (const r of rows) {
      if (r.kind === Kind.Folder) {
        folders = folders + 1;
        songs = songs + (r.count === null ? 0 : r.count);
      }
    }
    return songs + index - folders;
  }

  /** `enter(id, name)`: descend into a folder, remembering where the list was. */
  enter(id: number, name: string): void {
    const pn = this.st.panes[HUB_FOLDERS];
    const r = pn.row(pn.cell(pn.focus.row, 0));
    this.st.levels.push(new FolderLevel(this.st.folder, pn.track.q,
      r === null ? -1 : r.id, r === null ? null : r.kind, name));
    this.st.folder = id;
    this.st.settle = null;
    this.st.entered = true;
    pn.into(Listing.folder(id));
  }

  /** `up()`: go back one folder. False at the root or off the folder pivot. */
  up(): boolean {
    if (!(this.set() instanceof MusicSet) || this.pivot !== HUB_FOLDERS || this.atRoot()) {
      return false;
    }
    this.land();
    const at = this.st.levels.length > 0 ? this.st.levels.pop() : undefined;
    this.st.settleFrom = this.st.folder;
    this.st.folder = at === undefined ? this.st.base : at.parent;
    this.st.settle = at === undefined
      ? new FolderLevel(this.st.folder, -1, -1, null, '')
      : at;
    this.st.entered = false;
    this.st.panes[HUB_FOLDERS].into(Listing.folder(this.st.folder));
    return true;
  }

  /**
   * `settleFolder(view, pitch, now)`: where the folder list lands after a move.
   *
   * Three cases, in the original's order: a just-entered folder starts at the top;
   * a returned-to folder puts the row that was tapped back where it was, if it is
   * still on screen; otherwise the folder that went away is used to find the
   * nearest one. The returned offset is in pixels.
   */
  settleFolder(view: number, pitch: number, now: number): number | null {
    const pn = this.st.panes[HUB_FOLDERS];
    if (pn.map === null) {
      return null;
    }
    const at = this.st.settle;
    this.st.settle = null;
    const lead = this.atRoot() ? 0 : 1;
    if (this.st.entered) {
      this.st.entered = false;
      pn.setFocus(lead, 0, now, false);
      return Math.max(0, (pn.focus.row + 1) * pitch - view);
    }
    if (at === null) {
      return null;
    }
    const back = at.kind === null ? -1 : this.rowOfId(pn, at.key, at.kind);
    if (at.offset >= 0 && back >= 0 && back * pitch >= at.offset
      && (back + 1) * pitch <= at.offset + view) {
      pn.setFocus(back, 0, now, false);
      return at.offset;
    }
    const found = this.rowOfId(pn, this.st.settleFrom, Kind.Folder);
    const row = found >= 0 ? found : lead;
    pn.setFocus(row, 0, now, false);
    return Math.max(0, (pn.focus.row + 1) * pitch - view);
  }

  /** `rowOfId(pn, id, kind)`: which row holds that row, as a map row. */
  private rowOfId(pn: HubPane, id: number, kind: Kind): number {
    const rows = pn.whole;
    if (rows === null) {
      return -1;
    }
    let idx = -1;
    for (let i = 0; i < rows.length; i++) {
      if (rows[i].id === id && rows[i].kind === kind) {
        idx = i;
        break;
      }
    }
    const m = pn.map;
    return m === null ? -1 : m.rowOfIndex(idx);
  }

  /** `regrid(c)`: change the grid's column count, keeping the focused item. */
  regrid(c: number): void {
    if (c === this.cols) {
      return;
    }
    this.cols = c;
    const pn = this.st.panes[this.set().grid()];
    const s = pn.sections;
    if (s === null) {
      return;
    }
    const old = pn.map;
    const cell = old === null ? NO_CELL : old.at(pn.focus.row, pn.col);
    const i = old === null ? -1 : old.indexAt(pn.focus.row, pn.col);
    const m = hubMap(s, c, this.set().lead(this.set().grid(), this.atRoot()));
    pn.map = m;
    const l = letterOf(cell);
    if (i >= 0) {
      pn.setFocus(m.rowOfIndex(i), m.colOfIndex(i), 0, false);
    } else if (l >= 0 && m.has(l)) {
      pn.setFocus(m.rowOf(l), m.colOf(l), 0, false);
    } else {
      pn.afterScroll(0);
    }
  }

  /** `hold(p, on)`: remember the scroll offset a pending jump was taken at. */
  hold(p: number, on: LibraryMark | null = null): void {
    const pn = this.st.panes[p];
    if (pn.pending === null) {
      return;
    }
    pn.heldAt = pn.track.q;
    pn.heldOn = on;
  }

  /** `kept(p)`: is the pending jump still where it was taken? */
  kept(p: number): boolean {
    const pn = this.st.panes[p];
    if (pn.track.q !== pn.heldAt) {
      pn.pending = null;
    }
    return pn.pending !== null;
  }

  /** `drop()`: the page is being discarded. */
  drop(): void {
    this.listTouches = [];
  }

  /** `lists = touches` (HubLayer.kt:327): the host's arbiter lists, one per pane. */
  setLists(lists: ListTouch[]): void {
    this.listTouches = lists;
  }

  /**
   * `m.lists[p]?.over`: pivot `p`'s list overscroll offset, in px.
   *
   * The original reads it off the `ListTouch` (`FuneList`'s `translationY = -touch.over`,
   * `hubTopRing(m, geo, t.over, …)`, `rowTapAt`'s `+ t.over`); a host that has not
   * built its lists yet answers 0, which is the same as no overscroll.
   */
  overOf(p: number): number {
    const t = this.listTouches.length > p ? this.listTouches[p] : null;
    return t === null || t === undefined ? 0 : t.over;
  }
}

/**
 * `hubPicked(m, letter, now)` — HubLayer.kt:222-228: what a letter picked in the
 * jump grid does to the hub.
 *
 * The albums grid defers: the letter becomes a column pick, which the host turns
 * into an album-column page once the overlay is down. Every other pivot scrolls,
 * so the letter waits in `jumpPick` until the page is dropped.
 */
export function hubPicked(m: HubModel, letter: number, now: number): void {
  if (hubPick(m.set(), m.pivot) === HubPick.Defer) {
    m.colPick = letter;
    return;
  }
  m.jumpPick = letter;
}

/**
 * `hubJumpScroll(m, section, now)` — HubLayer.kt:210-220: scroll the showing list
 * to a section's row.
 *
 * `m.lists.getOrNull(m.pivot)?.toRow(row)` is `m.pane().track.toRow(row)` here: the
 * port's `ListTouch` has no `toRow`, and the host writes into the pane's own track
 * — the same substitution `hubAim` documents for `ListTouch.toPx`.
 */
export function hubJumpScroll(m: HubModel, section: number, now: number): void {
  const row = m.jumpTo(section, now);
  if (row === null) {
    return;
  }
  const tr = m.pane().track;
  const u = m.pane().ppu;
  if (u <= 0) {
    tr.toRow(row);
  } else {
    m.jumpAim(jumpScroll(row, fxU(fxMul(tr.pitch64, tr.ppu64)) / u, tr.q / u, tr.max / u, 0), u);
  }
  m.poke();
}

/**
 * `hubPickAtDrop(m, now)` — HubLayer.kt:230-235: the letter a pick left behind
 * scrolls the hub, once.
 */
export function hubPickAtDrop(m: HubModel | null, now: number): void {
  const h = m;
  if (h === null) {
    return;
  }
  const p = h.jumpPick;
  h.jumpPick = -1;
  if (p >= 0) {
    hubJumpScroll(h, p, now);
  }
}
