// Ported 1:1 from kit/screens/.../music/hub/Hub.kt lines 228-328
// (GPL-3.0-or-later).
//
// One pivot's worth of state: what it is showing, how far it is scrolled, which
// cell has focus, what is pressed, and the covers it has read. `HubState` holds
// one of these per pivot; `HubModel` drives them.
//
// Fidelity notes.
//   * `mutableStateOf`/`mutableIntStateOf`/`mutableStateMapOf` become plain
//     fields. The port redraws from one frame callback, so there is no snapshot to
//     notify; every read the original does through `by` reads the field.
//   * `private set` is not reproduced: the host that writes those fields
//     (`loads`, `gen`, `paging`, `col`) is this port's own code.
//   * `row(index)` is the original's three-way fallback: the whole listing when it
//     was read in one go, else the paging window.
//   * `focusAfterScroll(focus.row, track)` is `focusAfterScrollTrack` (kit/Focus.ets)
//     because the port's RowTrack is the same type the original's is.

import { ArtRef, Kind, Listing, Row, libraryView } from '../../../api/Library';
import { FocusTrack, focusAfterScrollTrack } from '../../../Focus';
import { GlowPair } from '../../../Glow';
import { LitRow } from '../../../PressSlots';
import { TailPress } from '../TailPress';
import type { TailHost } from '../TailPress';
import { Tok } from '../../../../gen/Tok';
import { RowSpec, RowTrack } from '../../../np/ThumbFade';
import { Anchor } from '../MusicPage';
import { Paging } from '../Paging';
import {
  FAVS_CELL, HUB_FOLDERS, HUB_GENRES, HUB_PLAYLISTS, HubMap, NO_CELL, NOW_CELL, hubGrid,
  hubListing, hubMap,
} from './HubMap';
import { MusicSet } from './HubSet';
import type { HubSet } from './HubSet';
import { LibraryMark } from './HubTypes';

export class HubPane implements TailHost {
  /** `pivot`: which pivot this pane belongs to. */
  readonly pivot: number;
  /** `listing`: what it is showing. */
  listing: Listing;
  /** `sections`: the per-row section byte, or null before the first read. */
  sections: number[] | null = null;
  /** `map`: the row/column layout built from `sections`. */
  map: HubMap | null = null;
  /** `paging`: the window for listings too long to read at once. */
  paging: Paging;
  /** `whole`: the listing, when it was short enough to read in one go. */
  whole: Row[] | null = null;
  /** `pending`: a row to find again once the library answers. */
  pending: Anchor | null = null;
  /** `heldAt`: the scroll offset when `pending` was taken. */
  heldAt: number = 0;
  /** `heldOn`: the card state when `pending` was taken. */
  heldOn: LibraryMark | null = null;
  /** `favorites`: how many songs are in favorites (the playlists pivot's row 1). */
  favorites: number = 0;
  /** `folders`: how many leading rows are folders (the folder pivot's lead rows). */
  folders: number = 0;
  /** `loads`: bumped on every invalidation, so a stale read can be spotted. */
  loads: number = 0;
  /** `gen`: the library generation this pane's contents came from. */
  gen: number = -1;
  /** `track`: the scroll offset in px, as the original's `RowTrack.q` is. */
  readonly track: RowTrack;
  /** `ppu`: pixels per unit, from the last layout. */
  ppu: number = 0;
  /** `counted`: the map `counts` was last taken from. */
  counted: HubMap | null = null;
  /** `focus`: the focused row, plus the cross fade. */
  readonly focus: FocusTrack;
  /** `col`: the focused column. */
  col: number = 0;
  /** `keptCol`: the column to snap back to when a press is released. */
  private keptCol: number = 0;
  /** `press`: the press rings, with the rows-page tail on a tap (`TailPress`). */
  readonly press: TailPress;
  /**
   * `lit`: the cell a press landed on, flashed to full alpha until the focus
   * cross-fade ends — the rows pages' `LitRow` (RowsPage.kt:94).
   */
  readonly lit: LitRow = new LitRow();
  /** `focusEnd`: when the focus cross-fade the press started ends. */
  private focusEnd: number = 0;
  /** `litUntil`: the last moment the flash is still on. */
  private litUntil: number = -1;
  /** `glow`: the two glow slots behind the rings. */
  readonly glow: GlowPair = new GlowPair();
  /** `thumbs`: covers read for one row, by row id. */
  readonly thumbs: Map<number, (ArtRef | null)[]> = new Map<number, (ArtRef | null)[]>();
  /** `firsts`: the first cover's track id, by row id. */
  readonly firsts: Map<number, number> = new Map<number, number>();
  /** `thumbsRead`: bumped on every thumbnail batch. */
  thumbsRead: number = 0;
  /** `down`: the cell a finger went down on, or -1. */
  down: number = -1;
  /** `downCol`: that cell's column. */
  downCol: number = 0;
  /** `downX`: where the finger went down, in units. */
  downX: number = 0;
  /** `ring`: is a long press armed? */
  ring: boolean = false;
  /** `lists`: which library revision the playlists were read at. */
  lists: number = -1;
  /** `favs`: which favorites revision. */
  favs: number = -1;
  /**
   * `cols`: how many columns a grid pivot's map is built with. The host hands it
   * in from `HubGrid` (the count depends on the window width); it is remembered
   * so a `stale()` re-read keeps the same shape.
   */
  cols: number = 2;
  /**
   * `set`: the pivot table this pane is read through, or null before the model
   * hands it over.
   *
   * The original's pane never holds the set: `Hub.kt`'s `read`/`write` ask the
   * model for `role(p)`, `grid(p)` and `set.lead(p, atRoot)`. This port reads
   * synchronously from inside the pane, so the model hands the set over once and
   * `swap()` hands the new one over with the new listings. A null set reads as
   * the library's own pivots, which is what the pane guessed before the model
   * existed.
   */
  set: HubSet | null = null;

  constructor(pivot: number, first?: Listing) {
    this.pivot = pivot;
    this.listing = first === undefined ? hubListing(pivot, 0) : first;
    this.paging = new Paging(this.listing);
    this.track = new RowTrack(1, 0);
    this.focus = new FocusTrack();
    this.focus.attach();
    this.press = new TailPress(this);
    // --- Build sections + HubMap synchronously ----------------------
    this.rebuild();
  }

  /**
   * `ListTouch`'s `rows` spec (HubPaint.kt:69) on this pane's track, plus the row
   * count. The original's host hands the spec to `rememberRowTouch`, which owns
   * the track; the port's pane owns its track, so the host applies it here.
   */
  applySpec(spec: RowSpec, count: number): void {
    // `max` reads `count`, so the count has to be in before the spec clamps `q`.
    this.track.count = count;
    this.track.resizeSpec(spec);
    this.track.countTo(count, this.track.first);
  }

  /**
   * `rebuild()`: re-read this pane's listing through the installed LibraryView
   * and rebuild the map.
   *
   * The shape is Hub.kt's `read` + `write` (Hub.kt:810-868): the section bytes
   * come from the view, the playlists and genres pivots carry no rail at all,
   * and a folder listing is only divided down to its folder rows.
   *
   * Two deliberate differences from the original, both because this port reads
   * synchronously and has no window driver wired yet: `whole` is filled for every
   * pivot (the original fills it only for folders and pages the rest through
   * `Paging`), and the folder-stack fix-ups `read` does through the model's
   * levels are not here.
   */
  rebuild(cols: number = this.cols): void {
    this.cols = cols;
    const v = libraryView();
    const set = this.set;
    // Hub.kt:812 — `if (set == HubSet.Music) role(p) else -1`: a search pane reads
    // the plain rail branch whatever its own pivot index happens to be, so its
    // index never has to collide with a library pivot's.
    const role: number = set === null || set instanceof MusicSet ? this.pivot : -1;
    // Hub.kt:865 — `if (grid(p)) cols else 1`, and `grid(p)` is the set's own grid
    // pivot: a search's albums pivot is its grid, the library's is `HUB_ALBUMS`.
    const mapCols = (set === null ? hubGrid(this.pivot) : this.pivot === set.grid()) ? cols : 1;
    if (v === null) {
      this.whole = [];
      this.sections = [];
      this.map = hubMap([], mapCols, [], -1);
      return;
    }
    const l = this.listing;
    const total: number = v.page(l, 0, 0).total;
    const rows: Row[] = v.page(l, 0, total).rows;
    const sections: number[] = [];
    let divided: number = 0;
    if (role === HUB_PLAYLISTS) {
      // Hub.kt:829-832 — no rail, and the favourites count rides along.
      for (let i = 0; i < total; i++) {
        sections.push(0);
      }
      this.favorites = v.page(Listing.favorites(), 0, 0).total;
    } else if (role === HUB_GENRES) {
      // Hub.kt:833 — no rail.
      for (let i = 0; i < total; i++) {
        sections.push(0);
      }
    } else if (role === HUB_FOLDERS) {
      // Hub.kt:826-827 — the view's sections, padded to the row count, divided
      // at the folder rows.
      const s: Uint8Array = v.sections(l);
      for (let i = 0; i < rows.length; i++) {
        sections.push(i < s.length ? s[i] : 0);
      }
      let folders: number = 0;
      for (let i = 0; i < rows.length; i++) {
        if (rows[i].kind === Kind.Folder) {
          folders++;
        }
      }
      divided = folders;
      this.folders = folders;
    } else {
      // Hub.kt:834 — every row is divided by the rail the view answered.
      const s: Uint8Array = v.sections(l);
      for (let i = 0; i < s.length; i++) {
        sections.push(s[i]);
      }
      divided = sections.length;
    }
    this.whole = rows;
    this.sections = sections;
    // `set.lead(p, atRoot)` (HubSet.kt:40-42): the playlists pivot reserves the
    // now-playing and favorites cells above its rows, a search pivot reserves the
    // query cell. `atRoot` is true here: the folder breadcrumb is not ported.
    const lead: number[] = set === null
      ? (this.pivot === HUB_PLAYLISTS ? [NOW_CELL, FAVS_CELL] : [])
      : set.lead(this.pivot, true);
    this.map = hubMap(sections, mapCols, lead, divided);
    this.firsts.clear();
    this.gen = v.generation();
  }

  /** `stale()`: the contents are out of date; force a re-read. */
  stale(cols: number = this.cols): void {
    this.gen = -1;
    this.loads = this.loads + 1;
    this.rebuild(cols);
  }

  /** `readThumbs(id, refs, first)`: record a batch of covers for one row. */
  readThumbs(id: number, refs: (ArtRef | null)[], first: number = -1): void {
    this.firsts.set(id, first);
    this.thumbs.set(id, refs);
    this.thumbsRead = this.thumbsRead + 1;
  }

  /** `row(index)`: the row at an absolute index, from whichever read holds it. */
  row(index: number): Row | null {
    if (index < 0) {
      return null;
    }
    if (this.whole !== null && index < this.whole.length) {
      return this.whole[index];
    }
    const w = this.paging.window();
    return w === null ? null : w.row(index);
  }

  /** `cell(row, col)`: the cell value, or `NO_CELL` before the map exists. */
  cell(row: number, col: number): number {
    return this.map === null ? NO_CELL : this.map.at(row, col);
  }

  /** `into(l, bump)`: switch to another listing and drop everything read for it. */
  into(l: Listing, bump: boolean = true): void {
    this.listing = l;
    this.paging = new Paging(l);
    this.sections = null;
    this.map = null;
    this.whole = null;
    this.pending = null;
    this.heldOn = null;
    this.thumbs.clear();
    this.firsts.clear();
    this.counted = null;
    if (bump) {
      this.loads = this.loads + 1;
    }
  }

  /** `item(row, col)`: the flat item index a press ring is keyed on. */
  item(row: number, col: number): number {
    return row * (this.map === null ? 1 : this.map.cols) + col;
  }

  /** `setFocus(row, col, now, animate)`: move focus, clamping both axes. */
  setFocus(row: number, col: number, now: number, animate: boolean): void {
    const m = this.map;
    if (m === null) {
      return;
    }
    if (m.count === 0) {
      this.focus.attach();
      this.col = 0;
      return;
    }
    const r = Math.min(Math.max(row, 0), m.count - 1);
    this.focus.set(r, m.count, now, animate);
    this.col = Math.min(Math.max(col, 0), Math.max(0, m.cells(r) - 1));
  }

  /** `focusDown(row, col, now)`: focus a cell that is being pressed. */
  focusDown(row: number, col: number, now: number): void {
    const r = this.focus.row;
    const c = this.col;
    this.setFocus(row, col, now, true);
    this.focus.setUnpress(r);
    this.keptCol = c;
  }

  /** `unpress(now)`: snap focus back to the row the finger was on. */
  unpress(now: number): void {
    const m = this.map;
    if (m === null) {
      return;
    }
    if (this.focus.unpress(m.count, now)) {
      this.col = Math.min(this.keptCol, Math.max(0, m.cells(this.focus.row) - 1));
    }
  }

  /** `afterScroll(now)`: keep focus inside the band that is on screen. */
  afterScroll(now: number): void {
    this.focus.dropUnpress();
    const m = this.map;
    if (m === null) {
      return;
    }
    const r = focusAfterScrollTrack(this.focus.row, this.track);
    if (r === this.focus.row) {
      return;
    }
    this.focus.set(r, m.count, now, false);
    this.col = Math.min(this.col, Math.max(0, m.cells(r) - 1));
  }

  /**
   * `tailDown` (`TailPress`): a press landed on the flat item `key`; the cell
   * flashes to full alpha until the focus cross-fade ends (RowsPage.kt:302-315).
   */
  tailDown(key: number, now: number): void {
    this.focusEnd = now + Math.trunc(Tok.motion_focusAlpha);
    this.lit.up();
    this.lit.down(key, this.focusEnd);
    this.litUntil = Math.max(this.litUntil, this.focusEnd);
  }

  /** `tailTap` (`TailPress`): the cell was activated; the flash ends at `focusEnd`. */
  tailTap(now: number): void {
    this.lit.up();
    this.litUntil = Math.max(this.litUntil, this.focusEnd);
  }

  /** `tailUp` (`TailPress`): the press was cancelled, or the activation taken back. */
  tailUp(now: number): void {
    this.lit.up();
    this.litUntil = Math.max(this.litUntil, this.focusEnd);
  }

  /** `tailDrop` (`TailPress`): nothing animates any more. */
  tailDrop(): void {
    this.lit.drop();
    this.litUntil = -1;
  }
}
