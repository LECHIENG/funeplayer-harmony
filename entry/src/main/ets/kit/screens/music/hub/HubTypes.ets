// Ported 1:1 from kit/screens/.../music/hub/Hub.kt lines 198-218, 224-226,
// 366-368 (GPL-3.0-or-later).
//
// The small value types the hub talks in: the folder stack's frame, the action a
// tap resolves to, the library's card state as the panes hold it, and the two
// scroll-follow records.
//
// Fidelity notes.
//   * Kotlin's `sealed interface HubAct` with nine `data class`/`data object`
//     members becomes one class with a `kind` tag plus the payload fields, the
//     shape used throughout this port. Every construction site is a static
//     factory, so a case can never be built with a payload it does not carry.
//   * `LibraryMark`'s secondary constructor (`state, scan`) is `fromScan`.

import { Kind, LibraryState, Listing, ScanProgress } from '../../../api/Library';
import type { SheetTarget } from '../overlay/Sheets';

/** `FolderLevel` (Hub.kt:198): one level of the folder stack. */
export class FolderLevel {
  /** `parent`: the folder one level up. */
  readonly parent: number;
  /** `offset`: where the folder list was scrolled to when this level was entered. */
  readonly offset: number;
  /** `key`: the id of the row that was tapped, so a return can find it again. */
  readonly key: number;
  /** `kind`: that row's kind. */
  readonly kind: Kind | null;
  /** `name`: the folder's title, for the breadcrumb. */
  readonly name: string;

  constructor(parent: number, offset: number, key: number, kind: Kind | null, name: string) {
    this.parent = parent;
    this.offset = offset;
    this.key = key;
    this.kind = kind;
    this.name = name;
  }
}

/** `HubAct`: the nine things a tap on a hub cell can mean. */
export enum HubActKind {
  None,
  Jump,
  Play,
  Enter,
  NowPlaying,
  Artist,
  Album,
  Query,
  OpenList,
}

/** `HubAct`: what a tap resolved to. */
export class HubAct {
  readonly kind: HubActKind;
  /** `Jump.letter`: the section to scroll to. */
  readonly letter: number;
  /** `Play.listing`: what to play. */
  readonly listing: Listing | null;
  /** `Play.index`: the row inside it, or -1 for "from the top". */
  readonly index: number;
  /** `Enter.folder`: the folder to descend into. */
  readonly folder: number;
  /** `Enter.name`: that folder's title. */
  readonly name: string;
  /** `Artist.id`/`Album.id`. */
  readonly id: number;
  /** `OpenList.target`: the sheet to open. */
  readonly target: SheetTarget | null;

  private constructor(kind: HubActKind, letter: number, listing: Listing | null, index: number,
    folder: number, name: string, id: number, target: SheetTarget | null) {
    this.kind = kind;
    this.letter = letter;
    this.listing = listing;
    this.index = index;
    this.folder = folder;
    this.name = name;
    this.id = id;
    this.target = target;
  }

  /** `HubAct.None`: the cell does nothing. */
  static none(): HubAct {
    return new HubAct(HubActKind.None, 0, null, 0, 0, '', 0, null);
  }

  /** `HubAct.Jump(letter)`: scroll to a section. */
  static jump(letter: number): HubAct {
    return new HubAct(HubActKind.Jump, letter, null, 0, 0, '', 0, null);
  }

  /** `HubAct.Play(listing, index)`. */
  static play(listing: Listing, index: number): HubAct {
    return new HubAct(HubActKind.Play, 0, listing, index, 0, '', 0, null);
  }

  /** `HubAct.Enter(folder, name)`: descend into a folder. */
  static enter(folder: number, name: string): HubAct {
    return new HubAct(HubActKind.Enter, 0, null, 0, folder, name, 0, null);
  }

  /** `HubAct.NowPlaying`. */
  static nowPlaying(): HubAct {
    return new HubAct(HubActKind.NowPlaying, 0, null, 0, 0, '', 0, null);
  }

  /** `HubAct.Artist(id)`. */
  static artist(id: number): HubAct {
    return new HubAct(HubActKind.Artist, 0, null, 0, 0, '', id, null);
  }

  /** `HubAct.Album(id)`. */
  static album(id: number): HubAct {
    return new HubAct(HubActKind.Album, 0, null, 0, 0, '', id, null);
  }

  /** `HubAct.Query`: the field in the search pivot. */
  static query(): HubAct {
    return new HubAct(HubActKind.Query, 0, null, 0, 0, '', 0, null);
  }

  /** `HubAct.OpenList(target)`. */
  static openList(target: SheetTarget): HubAct {
    return new HubAct(HubActKind.OpenList, 0, null, 0, 0, '', 0, target);
  }
}

/** `LibraryMark` (Hub.kt:224): the card state plus a scan's two flags. */
export class LibraryMark {
  readonly state: LibraryState;
  readonly running: boolean;
  readonly failed: boolean;

  constructor(state: LibraryState, running: boolean, failed: boolean) {
    this.state = state;
    this.running = running;
    this.failed = failed;
  }

  /** The original's secondary constructor `(state, scan)`. */
  static fromScan(state: LibraryState, scan: ScanProgress): LibraryMark {
    return new LibraryMark(state, scan.running, scan.failed);
  }
}

/** `HubFollow` (Hub.kt:366): a playlist to keep in view after the library moves. */
export class HubFollow {
  readonly id: number;
  readonly index: number;
  readonly off: number;
  readonly pivots: number;

  constructor(id: number, index: number, off: number, pivots: number) {
    this.id = id;
    this.index = index;
    this.off = off;
    this.pivots = pivots;
  }
}

/** `HubPlace` (Hub.kt:368): where a migration left the list. */
export class HubPlace {
  readonly row: number;
  readonly q: number;

  constructor(row: number, q: number) {
    this.row = row;
    this.q = q;
  }
}
