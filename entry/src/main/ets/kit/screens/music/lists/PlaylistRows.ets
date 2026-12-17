// Ported 1:1 from kit/screens/.../music/lists/PlaylistRows.kt lines 14-20,
// 30-33 and 34-41 (GPL-3.0-or-later).
//
// The two gates and the four helpers that turn a playlist row into either "play
// it" or "open its sheet". Only these are here: `PlaylistRows` itself and the
// RowModel builders (nowRow/favsRow/listRow) are the drawing half of the lists
// page and land with it.
//
// The rule being ported is a single one: a collection with no songs cannot be
// played, so the tap falls through to the sheet that offers to fill it.

import { Listing, Row } from '../../../api/Library';
import { RowModel } from '../../../Rows';
import { HubAct } from '../hub/HubTypes';
import { FAVORITES, NOW_PLAYING } from '../hub/HubTitles';
import { songsLabel } from '../hub/HubMap';
import { SheetFrom, SheetKind, SheetTarget } from '../overlay/Sheets';

/** `listKey(id)`: a playlist row's saved key — `(id shl 2) or 2`. */
export function listKey(id: number): number {
  return ((id << 2) | 2) >>> 0;
}

/** `nowRow(queue)`: the "now playing" row, carrying the queue length. */
export function nowRow(queue: number): RowModel {
  return new RowModel(0, NOW_PLAYING, songsLabel(queue), '', '', '', false, false, true,
    false, false, false, false, false, true);
}

/** `favsRow(n, accent)`: the "favorites" row. */
export function favsRow(n: number, accent: boolean): RowModel {
  return new RowModel(0, FAVORITES, songsLabel(n), '', '', '', false, accent, true,
    false, false, false, false, false, true);
}

/** `listRow(r, accent)`: one playlist row. */
export function listRow(r: Row, accent: boolean): RowModel {
  return new RowModel(0, r.title, songsLabel(r.count === null ? 0 : r.count), '', '', '',
    false, accent, true, false, false, false, false, false, true);
}

/**
 * `PlaylistRows` — PlaylistRows.kt:63-104: the two reserved rows plus the
 * playlists, and the four mappings (key / model / act / target) over them.
 *
 * The port has no value equality, so `find`/`key` work off the numbers only.
 */
export class PlaylistRows {
  readonly queue: number;
  readonly favorites: number;
  readonly lists: Row[];
  readonly origin: Listing | null;
  readonly generation: number;

  constructor(queue: number = 0, favorites: number = 0, lists: Row[] = [],
    origin: Listing | null = null, generation: number = 0) {
    this.queue = queue;
    this.favorites = favorites;
    this.lists = lists;
    this.origin = origin;
    this.generation = generation;
  }

  /** `size`: the two reserved rows plus every playlist. */
  get size(): number {
    return LIST_ROW + this.lists.length;
  }

  /** `list(row)`: the playlist at a row, or null for a reserved row. */
  list(row: number): Row | null {
    return row < LIST_ROW ? null : (row - LIST_ROW < this.lists.length
      ? this.lists[row - LIST_ROW] : null);
  }

  /** `key(row)`: the stable key of a row. */
  key(row: number): number {
    if (row === 0) {
      return NOW_KEY;
    }
    if (row === 1) {
      return FAVS_KEY;
    }
    const r = this.list(row);
    return r === null ? 0 : listKey(r.id);
  }

  /** `find(k)`: the row whose key is `k`, or -1. */
  find(k: number): number {
    for (let i = 0; i < this.size; i++) {
      if (this.key(i) === k) {
        return i;
      }
    }
    return -1;
  }

  /** `playing(l)`: is this listing the one the queue came from? */
  private playing(l: Listing): boolean {
    return this.queue > 0 && this.origin !== null && this.origin.equals(l);
  }

  /** `model(row)`: the row model at a row. */
  model(row: number): RowModel | null {
    if (row === 0) {
      return nowRow(this.queue);
    }
    if (row === 1) {
      return favsRow(this.favorites, this.playing(Listing.favorites()));
    }
    const r = this.list(row);
    return r === null ? null : listRow(r, this.playing(Listing.playlistTracks(r.id)));
  }

  /** `act(row, from)`: what a tap on a row means. */
  act(row: number, from: SheetFrom): HubAct {
    if (row === 0) {
      return HubAct.nowPlaying();
    }
    if (row === 1) {
      return favsAct(this.favorites, this.generation, from);
    }
    const r = this.list(row);
    return r === null ? HubAct.none() : listAct(r, this.generation, from);
  }

  /** `target(row, from)`: the sheet a long press opens. */
  target(row: number, from: SheetFrom): SheetTarget | null {
    if (row === 0) {
      return null;
    }
    if (row === 1) {
      return favsTarget(this.favorites, this.generation, from);
    }
    const r = this.list(row);
    return r === null ? null : listTarget(r, this.generation, from);
  }

  /** `count()`: "n playlists". */
  count(): string {
    return playlistsCount(this.lists.length);
  }
}

/** `NOW_KEY`/`FAVS_KEY`: the two sentinel ids the playlists pivot reserves. */
export const NOW_KEY: number = 1;
export const FAVS_KEY: number = 4;

/** `LIST_ROW`: how many reserved rows sit above the playlists. */
export const LIST_ROW: number = 2;

/** `favsPlay(n)`: favorites, if there is anything in them. */
export function favsPlay(n: number): Listing | null {
  return n > 0 ? Listing.favorites() : null;
}

/** `listPlay(r)`: a playlist, if it has any songs. */
export function listPlay(r: Row): Listing | null {
  return (r.count === null ? 0 : r.count) > 0 ? Listing.playlistTracks(r.id) : null;
}

/** `favsAct(n, g, from)`: tap on the favorites row. */
export function favsAct(n: number, g: number, from: SheetFrom): HubAct {
  const l = favsPlay(n);
  return l !== null ? HubAct.play(l, -1) : HubAct.openList(favsTarget(n, g, from));
}

/** `listAct(r, g, from)`: tap on a playlist row. */
export function listAct(r: Row, g: number, from: SheetFrom): HubAct {
  const l = listPlay(r);
  return l !== null ? HubAct.play(l, -1) : HubAct.openList(listTarget(r, g, from));
}

/**
 * `favsTarget(n, g, from)`: the favorites sheet.
 *
 * `SheetTarget`'s arguments are positional here (the original uses named ones):
 * kind, title, listing, generation, start, track, pin, id, songs, writable,
 * slot, cur, size, revision, library, pinned, from.
 */
export function favsTarget(n: number, g: number, from: SheetFrom): SheetTarget {
  return new SheetTarget(SheetKind.Favorites, FAVORITES, Listing.favorites(), g,
    0, null, null, 0, n, false, -1, -1, 0, 0, true, null, from);
}

/** `listTarget(r, g, from)`: the playlist sheet, carrying the row's count. */
export function listTarget(r: Row, g: number, from: SheetFrom): SheetTarget {
  return new SheetTarget(SheetKind.Playlist, r.title, Listing.playlistTracks(r.id), g,
    0, null, null, r.id, r.count === null ? 0 : r.count, r.writable, -1, -1, 0, 0,
    true, null, from);
}

/** `playlistsCount(n)`: "3 playlists", with the singular spelled out. */
export function playlistsCount(n: number): string {
  return `${n}${n === 1 ? ' playlist' : ' playlists'}`;
}
