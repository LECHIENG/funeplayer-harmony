// Ported 1:1 from kit/screens/.../host/MusicEntry.kt (GPL-3.0-or-later).
//
// The entry helpers: how a pushed entry records where it came from, which push
// morph kind a hub/artist/album-col transition gets, which held letter column
// fires, and which pop morph kind a turn lands on. These are routing decisions
// only — no drawing, no Compose state.
//
// Fidelity notes.
//   * Kotlin's `is MusicPage.Album` / `as? Model` become `kind` checks and
//     `instanceof` guards against the Harmony model classes.
//   * `MusicEntry` itself is the saved-frame record already ported in
//     `kit/screens/host/MusicModels.ets`; this file builds the helper layer on
//     top of it and does not redeclare the record.
//   * The two row-resolution helpers (`hubRowAt`, `playlistsRowAt`) depend on
//     the draw half: the row `RowModel` builder and the word-fit measure live
//     in the hub/list paints, which are not ported yet. Until that half lands
//     they degrade to `-1` (no row), never throwing.

import { Row } from '../../api/Library';
import { MusicEntry } from '../host/MusicModels';
import { MoveKind, NpForm } from '../../motion/PageMove';
import { Turn } from '../../stack/PageStack';
import {
  ALBUMS, HUB_ALBUMS, MusicPage, PageModel, PageModels, PushFrom, albumHeader,
  headerWord, pushFrom,
} from './MusicPage';
import { HubModel } from './hub/HubModel';
import { SEARCH_ALBUMS } from './hub/HubSet';

/**
 * `musicEntry`: build the entry for a page being pushed.
 *
 * The source record (`from`) is resolved from the entry currently on top, so a
 * pop can morph back to the row/pivot the push came from. `tile` records whether
 * the push came out of an album tile, which the album pop kind reads back.
 */
export function musicEntry(entry: number, page: MusicPage, kind: MoveKind,
  top: MusicEntry | null, models: PageModels, row: number = -1,
  head: Row | null = null): MusicEntry {
  let from: PushFrom | null = null;
  if (top !== null) {
    const under = models.get(top.entry);
    const pivot = under === null ? -1 : under.pivot;
    from = pushFrom(top.entry, top.page, pivot, row);
  }
  const tile = page.kind === MusicPage.ALBUM
    && (kind === MoveKind.T3m || kind === MoveKind.T3a);
  return new MusicEntry(entry, page, from, tile, head);
}

/**
 * `albumPushKind`: the morph kind when pushing an album from a row.
 *
 * The order of the tests is the behaviour: an artist row that boxes its head
 * morphs as a box (`T3z`); a cell already in the under page morphs as a cell
 * (`T3a`); the albums grid tile from hub/search morphs as a tile (`T3m`);
 * everything else is the plain `T3`.
 */
export function albumPushKind(top: MusicEntry | null, models: PageModels,
  head: Row, hubTile: boolean): MoveKind {
  const src = top;
  if (src === null) {
    return MoveKind.T3;
  }
  const under = models.get(src.entry);
  const page = src.page;
  if (page.kind === MusicPage.ARTIST && under !== null && under.boxed(head) === true) {
    return MoveKind.T3z;
  }
  if ((page.kind === MusicPage.ALBUM_COL || page.kind === MusicPage.ARTIST)
    && under !== null && under.cell(head.id) === true) {
    return MoveKind.T3a;
  }
  if (page.equals(MusicPage.hub()) && under !== null && under.pivot === HUB_ALBUMS && hubTile) {
    return MoveKind.T3m;
  }
  if (page.kind === MusicPage.SEARCH && under !== null
    && under.pivot === SEARCH_ALBUMS && hubTile) {
    return MoveKind.T3m;
  }
  return MoveKind.T3;
}

/** `colPushKind`: a column pick pushes `T3c`, otherwise the plain `T3`. */
export function colPushKind(pick: boolean): MoveKind {
  return pick ? MoveKind.T3c : MoveKind.T3;
}

/**
 * `hubRowAt`: the row a hub tap landed on, or `-1` when the row's word does
 * not fit on screen.
 *
 * The draw half (hub `RowModel` builder, geometry, ink and word measure) is not
 * ported yet; this degrades to `-1` until the hub draw lands. The signature and
 * the model argument stay as the Android port so the host call site does not
 * change when the draw half fills in.
 */
export function hubRowAt(m: HubModel, d: Object, r: number): number {
  void m;
  void d;
  void r;
  return -1;
}

/**
 * `playlistsRowAt`: the row a playlists tap landed on, or `-1` when it does
 * not fit. Degraded to `-1` until the lists draw half lands.
 */
export function playlistsRowAt(m: Object, d: Object, r: number): number {
  void m;
  void d;
  void r;
  return -1;
}

/**
 * `colFire`: release the held letter column, returning its index, or `-1` when
 * the hold cannot fire (not on top, not at rest, an overlay is up, the pivot
 * is not the albums grid, or the section has no cell).
 *
 * The held index is cleared first, exactly as the original: even a rejected
 * fire releases the press.
 */
export function colFire(h: HubModel, onTop: boolean, rest: boolean, overlay: boolean): number {
  const l = h.colPick;
  h.colPick = -1;
  if (l < 0 || !onTop || !rest || overlay || h.pivot !== HUB_ALBUMS) {
    return -1;
  }
  const map = h.pane().map;
  if (map === null || !map.has(l)) {
    return -1;
  }
  return l;
}

/**
 * `musicPop`: the pop morph kind between two entries, with the under page's
 * model and the popping page's own model for the box/cell tests.
 */
export function musicPop(from: MusicEntry, to: MusicEntry, under: PageModel | null,
  own: PageModel | null): MoveKind {
  const p = from.page;
  const src = from.from;
  const head = from.head;
  if (p.kind === MusicPage.ALBUM && to.page.kind === MusicPage.ARTIST && head !== null) {
    const boxed = own !== null ? own.boxed(head) : null;
    const underBoxed = boxed === null && under !== null ? under.boxed(head) : boxed;
    if (underBoxed === true) {
      return MoveKind.T4z;
    }
  }
  if (p.kind === MusicPage.ALBUM && from.tile
    && (to.page.kind === MusicPage.ALBUM_COL || to.page.kind === MusicPage.ARTIST)
    && under !== null && under.cell(p.id) === true) {
    return MoveKind.T4a;
  }
  if (albumHeader(p) && src !== null && src.entry === to.entry
    && (under !== null && src.pivot === under.pivot) && src.word === ALBUMS) {
    return MoveKind.T4m;
  }
  return MoveKind.T4;
}

/**
 * `musicPopKind`: resolve the pop morph kind for a turn.
 *
 * A turn away from Now Playing pops `T8`; otherwise a real under page takes a
 * `musicPop` decision, a turn to nothing pops `T4`, a header word the home
 * screen still lists pops `T4h`, and anything else pops `T4n`. Returns `null`
 * when the turn has no source entry.
 */
export function musicPopKind<S>(t: Turn<S>, music: (s: S) => MusicEntry | null,
  models: PageModels, homeHas: (word: string) => boolean): MoveKind | null {
  const from = t.from;
  const p = from === null ? null : music(from);
  if (p === null) {
    return null;
  }
  const to = t.to;
  const under = to === null ? null : music(to);
  if (p.page.kind === MusicPage.NOW_PLAYING) {
    return MoveKind.T8;
  }
  if (under !== null) {
    return musicPop(p, under, models.get(under.entry), models.get(p.entry));
  }
  if (to !== null) {
    return MoveKind.T4;
  }
  const word = headerWord(p.page);
  if (word !== null && homeHas(word)) {
    return MoveKind.T4h;
  }
  return MoveKind.T4n;
}

/** `isNp`: is this entry the Now Playing page? */
export function isNp(e: MusicEntry): boolean {
  return e.page.kind === MusicPage.NOW_PLAYING;
}

/**
 * `npOpenForm`: the Now Playing form when opening it. Off the home screen it
 * opens as a page; on the home screen it opens as a front ring when the front
 * is already open, otherwise a ring.
 */
export function npOpenForm(atHome: boolean, front: boolean): NpForm {
  if (!atHome) {
    return NpForm.Page;
  }
  return front ? NpForm.Front : NpForm.Ring;
}

/** `npCloseForm`: the form when closing Now Playing; front only when the stack is empty and front is open. */
export function npCloseForm(stackEmpty: boolean, front: boolean): NpForm {
  return stackEmpty && front ? NpForm.Front : NpForm.Page;
}
