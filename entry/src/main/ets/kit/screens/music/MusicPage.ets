// Ported 1:1 from kit/screens/.../music/MusicPage.kt and PageModels.kt
// (GPL-3.0-or-later).
//
// What a page is, what pivots it offers, and the per-page model the stack keeps.
// `MusicPage` is the `P` of `PageStack<P>`, so this file is the hinge between the
// page stack (kit/stack/PageStack.ets) and everything the screens draw.
//
// Fidelity notes.
//   * Kotlin's `sealed interface MusicPage` with `data object`/`data class`
//     variants becomes one class with a `kind` tag plus the payload, the shape
//     used everywhere else in this port. `equals`/`toString` compare the tag and
//     the variant's fields.
//   * `PageId` is a marker interface in the original; here it is the same tag
//     number, because a `MusicPage` *is* the id the stack keys on.
//   * `mutableIntStateOf`/`mutableStateOf` become plain fields with a `set`
//     path: the port redraws from a single frame callback, so there is no
//     Compose snapshot to notify. Every read the original does through `by`
//     reads the field directly.
//   * `HUB_ALBUMS` is the pivot index that makes the hub a grid; `pivot` starts
//     at 0, so a fresh hub page is the album grid.

import { Card, Kind, Listing, Row } from '../../api/Library';
import { PageKind } from '../../stack/PageStack';

/**
 * `ListTouch` from kit/kit/.../touch/Arbiter.kt, as the opaque handle a page
 * model hands the arbiter.
 *
 * The arbiter's list machinery (fling, coasting, row taps, `RowTrack`) is not
 * ported — see the note at the top of kit/touch/Arbiter.ets. A page that owns a
 * scrolling list returns these so the host can route a finger to the right one;
 * until lists are ported the base `PageModel.lists()` returns none, and a
 * subclass that overrides it will construct whatever type the arbiter lands on.
 */
export interface ListTouch {
  /** `kind`: which list this is, for the arbiter's switch. */
  readonly kind: number;
}

/** `ALBUMS`: the word the album pivot uses, and the header an album page shows. */
export const ALBUMS: string = 'albums';

/** `HUB_ALBUMS`: the pivot index of the albums grid. */
export const HUB_ALBUMS: number = 0;

/** `HUB_PIVOTS`, `SEARCH_PIVOTS`, `ARTIST_PIVOTS`, `HISTORY_PIVOTS`. */
const HUB_PIVOTS: string[] = [ALBUMS, 'artists', 'playlists', 'songs', 'genres', 'folders'];
const SEARCH_PIVOTS: string[] = ['artists', ALBUMS, 'songs'];
const ARTIST_PIVOTS: string[] = [ALBUMS, 'songs'];
const HISTORY_PIVOTS: string[] = ['recent', 'new'];

/** `MusicPage`: one destination. Tag plus the variant's payload. */
export class MusicPage {
  static readonly HUB: number = 0;
  static readonly ALBUM: number = 1;
  static readonly ALBUM_COL: number = 2;
  static readonly ARTIST: number = 3;
  static readonly QUEUE: number = 4;
  static readonly PLAYLISTS: number = 5;
  static readonly LIST_VIEW: number = 6;
  static readonly HISTORY: number = 7;
  static readonly SEARCH: number = 8;
  static readonly NOW_PLAYING: number = 9;
  static readonly SETTINGS: number = 10;
  static readonly EQ: number = 11;
  /** 鸿蒙专属：系统相册页，走和主菜单其余四项相同的 Canvas 栈与 T2/T4h 标题形变。 */
  static readonly PICTURES: number = 12;

  readonly kind: number;
  /** Album/Artist: the id. AlbumCol: the letter index. */
  readonly id: number;
  /** Search: the query. */
  readonly query: string;
  /** ListView: the listing. */
  readonly listing: Listing | null;
  /** Eq: the correction page's own id (`Screen.Eq(entry, EqId(CORRECTION_HEADER))`, Launcher.kt:1113). */
  readonly correction: boolean;

  constructor(kind: number, id: number = 0, query: string = '', listing: Listing | null = null,
    correction: boolean = false) {
    this.kind = kind;
    this.id = id;
    this.query = query;
    this.listing = listing;
    this.correction = correction;
  }

  static hub(): MusicPage {
    return new MusicPage(MusicPage.HUB);
  }

  static album(id: number): MusicPage {
    return new MusicPage(MusicPage.ALBUM, id);
  }

  static albumCol(letter: number): MusicPage {
    return new MusicPage(MusicPage.ALBUM_COL, letter);
  }

  static artist(id: number): MusicPage {
    return new MusicPage(MusicPage.ARTIST, id);
  }

  static queue(): MusicPage {
    return new MusicPage(MusicPage.QUEUE);
  }

  static playlists(): MusicPage {
    return new MusicPage(MusicPage.PLAYLISTS);
  }

  static listView(listing: Listing): MusicPage {
    return new MusicPage(MusicPage.LIST_VIEW, 0, '', listing);
  }

  static history(): MusicPage {
    return new MusicPage(MusicPage.HISTORY);
  }

  static search(query: string): MusicPage {
    return new MusicPage(MusicPage.SEARCH, 0, query);
  }

  static nowPlaying(): MusicPage {
    return new MusicPage(MusicPage.NOW_PLAYING);
  }

  static settings(): MusicPage {
    return new MusicPage(MusicPage.SETTINGS);
  }

  /** `Screen.Eq(stack.entry())` (Launcher.kt:1112): the EQ page, header `EQ_HEADER`. */
  static eq(): MusicPage {
    return new MusicPage(MusicPage.EQ);
  }

  /** `Screen.Eq(stack.entry(), EqId(CORRECTION_HEADER))` (Launcher.kt:1113): the correction page. */
  static correctionEq(): MusicPage {
    return new MusicPage(MusicPage.EQ, 0, '', null, true);
  }

  static pictures(): MusicPage {
    return new MusicPage(MusicPage.PICTURES);
  }

  equals(o: MusicPage | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    if (this.kind !== o.kind || this.id !== o.id || this.query !== o.query
      || this.correction !== o.correction) {
      return false;
    }
    if (this.listing === null || o.listing === null) {
      return this.listing === o.listing;
    }
    return this.listing.equals(o.listing);
  }

  toString(): string {
    switch (this.kind) {
      case MusicPage.HUB:
        return 'Hub';
      case MusicPage.ALBUM:
        return `Album(${this.id})`;
      case MusicPage.ALBUM_COL:
        return `AlbumCol(${this.id})`;
      case MusicPage.ARTIST:
        return `Artist(${this.id})`;
      case MusicPage.QUEUE:
        return 'Queue';
      case MusicPage.PLAYLISTS:
        return 'Playlists';
      case MusicPage.LIST_VIEW:
        return `ListView(${this.listing === null ? '' : this.listing.key()})`;
      case MusicPage.HISTORY:
        return 'History';
      case MusicPage.SEARCH:
        return `Search(${this.query})`;
      case MusicPage.SETTINGS:
        return 'Settings';
      case MusicPage.EQ:
        return this.correction ? 'Eq(correction)' : 'Eq';
      case MusicPage.PICTURES:
        return 'Pictures';
      default:
        return 'NowPlaying';
    }
  }
}

/** `MusicPage.pivots`: the pivot words this page offers, in order. */
export function pivotsOf(p: MusicPage): string[] {
  switch (p.kind) {
    case MusicPage.HUB:
      return HUB_PIVOTS;
    case MusicPage.SEARCH:
      return SEARCH_PIVOTS;
    case MusicPage.ARTIST:
      return ARTIST_PIVOTS;
    case MusicPage.HISTORY:
      return HISTORY_PIVOTS;
    default:
      return [];
  }
}

/** `MusicPage.albumHeader`: does this page head itself with "albums"? */
export function albumHeader(p: MusicPage): boolean {
  return p.kind === MusicPage.ALBUM || p.kind === MusicPage.ALBUM_COL;
}

/** `MusicPage.headerWord`: the word the chrome prints, or null for none. */
export function headerWord(p: MusicPage): string | null {
  switch (p.kind) {
    case MusicPage.HUB:
      return 'music';
    case MusicPage.SEARCH:
      return 'search';
    case MusicPage.PLAYLISTS:
      return 'playlists';
    case MusicPage.HISTORY:
      return 'history';
    case MusicPage.LIST_VIEW:
      // The port draws History with ListViewModel over Listing.history(); the
      // original History page has headerWord "history" and morphs out of the
      // home row, so keep that identity for the list stand-in too.
      return p.listing !== null && p.listing.kind === Listing.HISTORY ? 'history' : null;
    case MusicPage.QUEUE:
      return 'queue';
    case MusicPage.ALBUM:
    case MusicPage.ALBUM_COL:
      return ALBUMS;
    case MusicPage.SETTINGS:
      // The word itself is the kit's `SETTINGS`; the literal keeps this file free
      // of an import from the settings model, which imports this page.
      return 'settings';
    case MusicPage.PICTURES:
      return 'pictures';
    default:
      return null;
  }
}

/** `PushFrom`: where a page was pushed from, so a pop can morph back. */
export class PushFrom {
  readonly entry: number;
  readonly pivot: number;
  readonly word: string;
  readonly row: number;

  constructor(entry: number, pivot: number, word: string, row: number = -1) {
    this.entry = entry;
    this.pivot = pivot;
    this.word = word;
    this.row = row;
  }

  equals(o: PushFrom | null): boolean {
    if (o === null) {
      return false;
    }
    return this.entry === o.entry && this.pivot === o.pivot && this.word === o.word
      && this.row === o.row;
  }
}

/** `pushFrom`: the source record for a push, with the pivot word resolved. */
export function pushFrom(entry: number, page: MusicPage, pivot: number, row: number = -1): PushFrom {
  const names = pivotsOf(page);
  if (pivot >= 0 && pivot < names.length) {
    return new PushFrom(entry, pivot, names[pivot], row);
  }
  return new PushFrom(entry, -1, '', row);
}

/** `Anchor`: the row a page was left scrolled to, plus its offset. */
export class Anchor {
  readonly kind: Kind;
  readonly id: number;
  readonly off: number;
  readonly index: number;

  constructor(kind: Kind, id: number, off: number, index: number = -1) {
    this.kind = kind;
    this.id = id;
    this.off = Math.fround(off);
    this.index = index;
  }

  equals(o: Anchor | null): boolean {
    if (o === null) {
      return false;
    }
    return this.kind === o.kind && this.id === o.id
      && Math.fround(this.off) === Math.fround(o.off) && this.index === o.index;
  }
}

/**
 * `PageModel`: the state one page keeps across frames — which pivot is showing,
 * where it was scrolled, and whether the card went away under it.
 *
 * The original's `open` properties are plain overridable methods here; a
 * subclass overrides the ones it answers, exactly as it overrides the Kotlin
 * `open val`.
 */
export class PageModel {
  readonly entry: number;
  readonly page: MusicPage;
  /** `pivot`: which of the page's pivots is showing. */
  pivot: number = 0;
  /** `anchor`: where the list was scrolled to, if anywhere. */
  anchor: Anchor | null = null;
  /** `card`: the storage card's state, so the page can say the library is gone. */
  card: Card = Card.Present;

  constructor(entry: number, page: MusicPage) {
    this.entry = entry;
    this.page = page;
  }

  /** `kind`: how the page stack treats this page when moving. */
  kindOf(): PageKind {
    if (this.page.kind === MusicPage.HUB) {
      return this.pivot === HUB_ALBUMS ? PageKind.Grid : PageKind.Hub;
    }
    if (this.page.kind === MusicPage.SEARCH) {
      return PageKind.Hub;
    }
    return PageKind.Plain;
  }

  /** `lists`: the row lists a gesture arbiter must know about. */
  lists(): ListTouch[] {
    return [];
  }

  /** `ready`: is there anything to draw yet? */
  ready(): boolean {
    return true;
  }

  /** `cell(album)`: does the pivot draw this album as a grid cell? */
  cell(album: number): boolean {
    return false;
  }

  /** `boxed(head)`: does this pivot draw a row inside a box? Null means "ask the page under". */
  boxed(head: Row): boolean | null {
    return head.art === null ? true : null;
  }

  /** `state()`: the extra state this page saves; null means none. */
  state(): Object[] | null {
    return null;
  }

  /** `restoreState(v)`: put saved state back. */
  restoreState(v: Object[]): void {
  }

  /** `drop()`: the page is gone; release whatever it held. */
  drop(): void {
  }
}

/** `PageModels`: the live models, keyed by the stack entry that owns them. */
export class PageModels {
  private readonly models: Map<number, PageModel> = new Map<number, PageModel>();
  private readonly make: (entry: number, page: MusicPage) => PageModel;

  constructor(make?: (entry: number, page: MusicPage) => PageModel) {
    this.make = make === undefined
      ? (e: number, p: MusicPage): PageModel => new PageModel(e, p)
      : make;
  }

  /** `entries`: every entry that currently has a model. */
  entries(): Set<number> {
    return new Set<number>(this.models.keys());
  }

  /** `get(entry)`. */
  get(entry: number): PageModel | null {
    const m = this.models.get(entry);
    return m === undefined ? null : m;
  }

  /** `enter`: the model for this entry, made or replaced if the page changed. */
  enter(entry: number, page: MusicPage): PageModel {
    const m = this.models.get(entry);
    if (m !== undefined && m.page.equals(page)) {
      return m;
    }
    if (m !== undefined) {
      m.drop();
    }
    const made = this.make(entry, page);
    this.models.set(entry, made);
    return made;
  }

  /** `restore`: enter, then put back the saved pivot, anchor and state. */
  restore(entry: number, page: MusicPage, pivot: number, anchor: Anchor | null,
    state: Object[] | null = null): void {
    const have = this.models.get(entry);
    if (have !== undefined && have.page.equals(page)) {
      return;
    }
    const m = this.enter(entry, page);
    m.pivot = pivot;
    m.anchor = anchor;
    if (state !== null) {
      m.restoreState(state);
    }
  }

  /** `retain`: drop every model whose entry is not in `keep`. */
  retain(keep: Set<number>): void {
    const gone: number[] = [];
    this.models.forEach((_m: PageModel, e: number): void => {
      if (!keep.has(e)) {
        gone.push(e);
      }
    });
    for (let i = 0; i < gone.length; i++) {
      this.drop(gone[i]);
    }
  }

  /** `drop(entry)`. */
  drop(entry: number): void {
    const m = this.models.get(entry);
    if (m !== undefined) {
      this.models.delete(entry);
      m.drop();
    }
  }
}
