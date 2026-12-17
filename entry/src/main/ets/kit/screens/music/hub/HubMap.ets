// Ported 1:1 from kit/screens/.../music/hub/Hub.kt lines 69-196 (GPL-3.0-or-later).
//
// What is here: the pivot table (HUB_*), the cell encoding, `HubMap` (the
// row/column/section index every hub frame is drawn from), `hubMap` (which
// builds it from a section list) and `HubPlaying` (what is lit on the grid).
//
// Every integer is exact. `letterOf` relies on the Int.MIN_VALUE bias being
// reproduced bit for bit: cells below `Int.MIN_VALUE + Section.count` are
// letter headers, everything else is a row index. Getting the bias wrong by one
// turns the last kanji letter into a data row, so this is verified against the
// original Kotlin rather than eyeballed (tools/gen/verify_hub.mjs).
import { Listing } from '../../../api/Library';
import { TrackIds } from '../../../api/Library';
import { Section } from '../../../Section';
import { HUB_ALBUMS, MusicPage, pivotsOf } from '../MusicPage';

/** `HUB_ARTISTS`, `HUB_PLAYLISTS`, `HUB_SONGS`, `HUB_GENRES`, `HUB_FOLDERS`. */
const HUB_WORDS: string[] = pivotsOf(MusicPage.hub());
export const HUB_ARTISTS: number = HUB_WORDS.indexOf('artists');
export const HUB_PLAYLISTS: number = HUB_WORDS.indexOf('playlists');
export const HUB_SONGS: number = HUB_WORDS.indexOf('songs');
export const HUB_GENRES: number = HUB_WORDS.indexOf('genres');
export const HUB_FOLDERS: number = HUB_WORDS.indexOf('folders');
export const HUB_COUNT: number = HUB_WORDS.length;

/** `NO_CELL`: no cell here (past the end of a short row). */
export const NO_CELL: number = 2147483647;
/** `LABEL_CELL`: the row's own section header. */
export const LABEL_CELL: number = -1;
/** `NOW_CELL`: the continue-playing card, ahead of the letters. */
export const NOW_CELL: number = LABEL_CELL - 1;
/** `FAVS_CELL`: the favourites tile, ahead of the letters. */
export const FAVS_CELL: number = NOW_CELL - 1;

const INT_MIN: number = -2147483648;

/** `letterCell`: encode section `n` as a header cell. */
export function letterCell(letter: number): number {
  return INT_MIN + letter;
}

/** `letterOf`: the section a header cell stands for, or -1 for a data cell. */
export function letterOf(cell: number): number {
  return cell < INT_MIN + Section.count ? cell - INT_MIN : -1;
}

/** `hubListing`: the listing a pivot shows at `folder`. */
export function hubListing(pivot: number, folder: number): Listing {
  if (pivot === HUB_ALBUMS) {
    return Listing.albums();
  }
  if (pivot === HUB_ARTISTS) {
    return Listing.artists();
  }
  if (pivot === HUB_PLAYLISTS) {
    return Listing.playlists();
  }
  if (pivot === HUB_SONGS) {
    return Listing.songs();
  }
  if (pivot === HUB_GENRES) {
    return Listing.genres();
  }
  return Listing.folder(folder);
}

/** `hubCollection`: does this pivot lay out as a tile collection? */
export function hubCollection(pivot: number): boolean {
  return pivot === HUB_ARTISTS || pivot === HUB_GENRES || pivot === HUB_PLAYLISTS;
}

/** `hubGrid`: does this pivot lay out as a grid of album tiles? */
export function hubGrid(pivot: number): boolean {
  return pivot === HUB_ALBUMS;
}

/** `hubThumbs`: does this pivot draw round thumbnails? */
export function hubThumbs(pivot: number): boolean {
  return pivot === HUB_ARTISTS || pivot === HUB_GENRES;
}

/** `songsLabel`: "1 song" / "n songs". */
export function songsLabel(n: number): string {
  return n === 1 ? n.toString() + ' song' : n.toString() + ' songs';
}

/**
 * `HubMap`: the grid index.
 *
 * `cells` is the flat cell list: `lead` special cells first (the now-playing
 * card, the favourites tile), then per row either a header cell followed by its
 * rows, or just rows. `first[s]` remembers where section `s` first appears,
 * `pos[i]` where row `i` landed. `count` is the number of rows on screen.
 */
export class HubMap {
  private readonly flat: number[];
  readonly cols: number;
  private readonly first: number[];
  private readonly pos: number[];
  /** `lead`: how many single-cell rows sit above the letters. */
  readonly lead: number;
  /** `count`: the number of rows, lead rows included. */
  readonly count: number;

  constructor(cells: number[], cols: number, first: number[], pos: number[], lead: number = 0) {
    this.flat = cells;
    this.cols = cols;
    this.first = first;
    this.pos = pos;
    this.lead = lead;
    this.count = lead + Math.floor((cells.length - lead + cols - 1) / cols);
  }

  /** `size`: how many cells there are, headers included. */
  get size(): number {
    return this.flat.length;
  }

  private start(row: number): number {
    return row < this.lead ? row : this.lead + (row - this.lead) * this.cols;
  }

  private rowOfCell(i: number): number {
    return i < this.lead ? i : this.lead + Math.floor((i - this.lead) / this.cols);
  }

  private colOfCell(i: number): number {
    return i < this.lead ? 0 : (i - this.lead) % this.cols;
  }

  /** `cells(row)`: how many cells row `row` holds. */
  cells(row: number): number {
    if (row < 0) {
      return 0;
    }
    if (row < this.lead) {
      return 1;
    }
    const n = this.flat.length - this.start(row);
    if (n < 0) {
      return 0;
    }
    return n > this.cols ? this.cols : n;
  }

  /** `at(row, col)`: the cell, or `NO_CELL`. */
  at(row: number, col: number = 0): number {
    if (row < 0 || col < 0 || col >= this.cols || col >= this.cells(row)) {
      return NO_CELL;
    }
    return this.flat[this.start(row) + col];
  }

  /** `isLead`: is this one of the single-cell rows above the letters? */
  isLead(row: number): boolean {
    return row >= 0 && row < this.lead;
  }

  /** `has`: does section `s` appear at all? */
  has(section: number): boolean {
    return section >= 0 && section < this.first.length && this.first[section] >= 0;
  }

  /** `rowOf`: the row section `s` starts on, or -1. */
  rowOf(section: number): number {
    return this.has(section) ? this.rowOfCell(this.first[section]) : -1;
  }

  /** `colOf`: the column section `s` starts in, or 0. */
  colOf(section: number): number {
    return this.has(section) ? this.colOfCell(this.first[section]) : 0;
  }

  /** `avail`: which sections are present, indexed by section. */
  avail(): boolean[] {
    const out: boolean[] = [];
    for (let i = 0; i < Section.count; i++) {
      out.push(this.has(i));
    }
    return out;
  }

  /** `isLetter`: does this cell hold a section header? */
  isLetter(row: number, col: number = 0): boolean {
    return letterOf(this.at(row, col)) >= 0;
  }

  /** `rowOfIndex`: the row data row `index` sits on, or -1. */
  rowOfIndex(index: number): number {
    return index >= 0 && index < this.pos.length ? this.rowOfCell(this.pos[index]) : -1;
  }

  /** `colOfIndex`: the column data row `index` sits in, or 0. */
  colOfIndex(index: number): number {
    return index >= 0 && index < this.pos.length ? this.colOfCell(this.pos[index]) : 0;
  }

  /** `indexAt`: the data row at this cell, or -1 for headers/empties. */
  indexAt(row: number, col: number = 0): number {
    const v = this.at(row, col);
    return v >= 0 && v !== NO_CELL ? v : -1;
  }

  /** `indices`: the inclusive data-row span these rows cover, or null. */
  indices(firstRow: number, lastRow: number): number[] | null {
    let lo = 2147483647;
    let hi = -1;
    const from = firstRow > 0 ? firstRow : 0;
    const to = Math.min(this.count - 1, lastRow);
    for (let r = from; r <= to; r++) {
      const n = this.cells(r);
      for (let c = 0; c < n; c++) {
        const i = this.indexAt(r, c);
        if (i < 0) {
          continue;
        }
        if (i < lo) {
          lo = i;
        }
        if (i > hi) {
          hi = i;
        }
      }
    }
    return hi < 0 ? null : [lo, hi];
  }

  /**
   * `sectionAt`: the section a cell belongs to. A header answers itself; a data
   * row answers its own section; an empty cell answers the next header below it,
   * or 0 if there is none.
   */
  sectionAt(row: number, col: number, sections: number[]): number {
    const v = this.at(row, col);
    const l = letterOf(v);
    if (l >= 0) {
      return l;
    }
    if (v >= 0 && v !== NO_CELL) {
      return v < sections.length ? sections[v] : 0;
    }
    for (let r = row + 1; r < this.count; r++) {
      const x = letterOf(this.at(r, 0));
      if (x >= 0) {
        return x;
      }
    }
    return 0;
  }
}

/**
 * `hubMap`: build the grid index for `sections`.
 *
 * Every section change inside the divided prefix emits a header cell. `divided`
 * lets the caller stop drawing headers partway (the tail keeps raw indices).
 */
export function hubMap(sections: number[], cols: number = 1, lead: number[] = [],
  divided: number = -1): HubMap {
  const cut = divided < 0 ? sections.length : divided;
  const cells: number[] = [];
  const first: number[] = [];
  for (let i = 0; i < Section.count; i++) {
    first.push(-1);
  }
  const pos: number[] = [];
  for (let i = 0; i < sections.length; i++) {
    pos.push(0);
  }
  for (const l of lead) {
    cells.push(l);
  }
  let prev = -1;
  for (let i = 0; i < sections.length; i++) {
    if (i < cut) {
      const sec = sections[i];
      if (sec !== prev && sec >= 0 && sec < first.length) {
        if (first[sec] < 0) {
          first[sec] = cells.length;
        }
        cells.push(letterCell(sec));
        prev = sec;
      }
    }
    pos[i] = cells.length;
    cells.push(i);
  }
  return new HubMap(cells, cols, first, pos, lead.length);
}

/**
 * `HubPlaying`: what the grid lights up - the track on air plus the ids it
 * belongs to, and the list it was started from.
 */
export class HubPlaying {
  readonly track: number | null;
  readonly ids: TrackIds | null;
  readonly origin: Listing | null;
  readonly queue: number;

  constructor(track: number | null = null, ids: TrackIds | null = null,
    origin: Listing | null = null, queue: number = 0) {
    this.track = track;
    this.ids = ids;
    this.origin = origin;
    this.queue = queue;
  }

  artist(id: number): boolean {
    return this.ids !== null && this.ids.artists.indexOf(id) >= 0;
  }

  album(id: number): boolean {
    return this.ids !== null && this.ids.album === id;
  }

  genre(id: number): boolean {
    return this.ids !== null && this.ids.genre === id;
  }

  folder(id: number): boolean {
    return this.ids !== null && this.ids.folders.indexOf(id) >= 0;
  }

  song(id: number): boolean {
    return this.track === id;
  }

  list(id: number): boolean {
    return this.queue > 0 && this.origin !== null
      && this.origin.kind === Listing.PLAYLIST_TRACKS && this.origin.id === id;
  }

  favorites(): boolean {
    return this.queue > 0 && this.origin !== null && this.origin.kind === Listing.FAVORITES;
  }
}
