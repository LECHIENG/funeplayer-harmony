// Ported 1:1 from kit/screens/.../music/hub/HubSet.kt lines 11-75 and
// hub/StatusLine.kt lines 21-39 (GPL-3.0-or-later).
//
// The hub shows one of two sets of pivots: the library's own (albums, artists,
// playlists, songs, genres, folders) or a search's (artists, albums, songs).
// `HubSet` is the pivot table - which listing each pivot reads, which role
// (library pivot index) it behaves as, and which extra lead cells it puts above
// the letters. The status line under the grid is derived from the same table,
// so both live here and both are verified against the original Kotlin
// (tools/gen/verify_hub.mjs).
import { Card } from '../../../api/Library';
import { Listing } from '../../../api/Library';
import { Kind } from '../../../api/Library';
import { PageKind } from '../../../stack/PageStack';
import { HUB_ALBUMS, MusicPage, pivotsOf } from '../MusicPage';
import { SheetFrom } from '../overlay/Sheets';
import {
  FAVS_CELL, HUB_FOLDERS, HUB_GENRES, HUB_PLAYLISTS, HUB_ARTISTS, HUB_SONGS,
  LABEL_CELL, NOW_CELL, hubListing, songsLabel,
} from './HubMap';

/** `SEARCH_PIVOTS`, `SEARCH_ARTISTS`, `SEARCH_ALBUMS`, `SEARCH_SONGS`. */
const SEARCH_WORDS: string[] = pivotsOf(MusicPage.search(''));
export const SEARCH_ARTISTS: number = SEARCH_WORDS.indexOf('artists');
export const SEARCH_ALBUMS: number = SEARCH_WORDS.indexOf('albums');
export const SEARCH_SONGS: number = SEARCH_WORDS.indexOf('songs');

/** `QUERY_CELL`: the search box, one cell above the first letter. */
export const QUERY_CELL: number = FAVS_CELL - 1;

/**
 * `HubSet`: the pivot table.
 *
 * `grid` is the pivot that lays out as a grid of tiles; `from` is the page tag
 * a sheet records; `role` maps a pivot of this set onto a library pivot so one
 * set of drawing code serves both.
 */
export abstract class HubSet {
  abstract pivots(): string[];
  abstract grid(): number;
  abstract from(): SheetFrom;
  abstract role(pivot: number): number;
  abstract listing(pivot: number, folder: number): Listing;
  abstract lead(pivot: number, atRoot: boolean): number[];

  /** `kind`: the page form this pivot draws as. */
  kind(pivot: number): PageKind {
    return pivot === this.grid() ? PageKind.Grid : PageKind.Hub;
  }
}

/** `HubSet.Music`: the library's own pivots. */
export class MusicSet extends HubSet {
  private readonly words: string[] = pivotsOf(MusicPage.hub());

  pivots(): string[] {
    return this.words;
  }

  grid(): number {
    return HUB_ALBUMS;
  }

  from(): SheetFrom {
    return SheetFrom.Hub;
  }

  role(pivot: number): number {
    return pivot;
  }

  listing(pivot: number, folder: number): Listing {
    return hubListing(pivot, folder);
  }

  lead(pivot: number, atRoot: boolean): number[] {
    if (pivot === HUB_FOLDERS) {
      return atRoot ? [] : [LABEL_CELL];
    }
    if (pivot === HUB_PLAYLISTS) {
      return [NOW_CELL, FAVS_CELL];
    }
    return [];
  }
}

/** `HubSet.Search`: a query's pivots. `query` is fixed for the page's life. */
export class SearchSet extends HubSet {
  private readonly query: string;

  constructor(query: string) {
    super();
    this.query = query;
  }

  pivots(): string[] {
    return SEARCH_WORDS;
  }

  grid(): number {
    return SEARCH_ALBUMS;
  }

  from(): SheetFrom {
    return SheetFrom.Search;
  }

  role(pivot: number): number {
    if (pivot === SEARCH_ARTISTS) {
      return HUB_ARTISTS;
    }
    if (pivot === SEARCH_ALBUMS) {
      return HUB_ALBUMS;
    }
    return HUB_SONGS;
  }

  listing(pivot: number, folder: number): Listing {
    return Listing.search(this.query, this.kindOf(pivot));
  }

  lead(pivot: number, atRoot: boolean): number[] {
    return [QUERY_CELL];
  }

  /** `kindOf`: the kind filter this pivot searches for. */
  kindOf(pivot: number): Kind {
    if (pivot === SEARCH_ARTISTS) {
      return Kind.Artist;
    }
    if (pivot === SEARCH_ALBUMS) {
      return Kind.Album;
    }
    return Kind.Song;
  }

  /** `committed`: the query text. */
  text(): string {
    return this.query;
  }
}

/** `HubPick`: does a wheel step scroll, or defer to a page turn? */
export enum HubPick {
  Scroll,
  Defer,
}

/** `hubPick`: the albums grid in the library defers; everything else scrolls. */
export function hubPick(set: HubSet, pivot: number): HubPick {
  return (set instanceof MusicSet && pivot === set.grid()) ? HubPick.Defer : HubPick.Scroll;
}

/** `NO_CARD`, `CARD_ERROR`: the two status lines a missing card produces. */
export const NO_CARD: string = 'no card';
export const CARD_ERROR: string = 'card error';

/** `cardLine`: the line the card state forces, or "" when there is a card. */
export function cardLine(card: Card): string {
  if (card === Card.Out) {
    return NO_CARD;
  }
  if (card === Card.Error) {
    return CARD_ERROR;
  }
  return '';
}

/** `scanShown`: is the first scan still running with nothing to show? */
export function scanShown(scanning: boolean, songs: number): boolean {
  return scanning && songs === 0;
}

/** `scanSongs`: a generation-0 library has no song count yet. */
export function scanSongs(generation: number, songs: number): number {
  return generation === 0 ? 0 : songs;
}

/** `hubLine(pivot, ...)`: the line under the grid. */
export function hubLine(pivot: number, scanning: boolean, found: number, songs: number,
  rows: number, generation: number): string {
  if (scanShown(scanning, scanSongs(generation, songs))) {
    return 'scanning ' + songsLabel(found);
  }
  if (songs < 0 || pivot === HUB_PLAYLISTS) {
    return '';
  }
  if (rows > 0 || (pivot !== HUB_GENRES && songs > 0)) {
    return '';
  }
  return 'no ' + pivotsOf(MusicPage.hub())[pivot];
}

/** `hubLine(set, ...)`: the line for whichever set is showing. */
export function hubLineOf(set: HubSet, pivot: number, scanning: boolean, found: number,
  songs: number, rows: number, generation: number): string {
  if (set instanceof MusicSet) {
    return hubLine(pivot, scanning, found, songs, rows, generation);
  }
  if (scanShown(scanning, scanSongs(generation, songs))) {
    return 'scanning ' + songsLabel(found);
  }
  return '';
}
