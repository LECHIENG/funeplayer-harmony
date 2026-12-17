// Ported 1:1 from kit/screens/.../music/overlay/Sheets.kt lines 39-61
// (GPL-3.0-or-later).
//
// `SheetKind` names what a sheet is about, `SheetFrom` records which page opened
// it, and `SheetTarget` is the payload: the listing to act on plus the ids the
// sheet's verbs need. The word lists (`sheetWords` and friends) belong to the
// overlay's drawing half and are not here yet.

import { Kind, Listing } from '../../../api/Library';

/** `SheetKind`: what the sheet is about. */
export enum SheetKind {
  Song,
  Album,
  Artist,
  Genre,
  Folder,
  Playlist,
  Favorites,
  Tile,
  Queue,
  Entry,
}

/** `SheetFrom`: which page opened the sheet. */
export enum SheetFrom {
  Other,
  Hub,
  Playlists,
  View,
  History,
  Queue,
  Tile,
  NowPlaying,
  Album,
  Artist,
  AlbumCol,
  Search,
}

/**
 * `SheetTarget` (Sheets.kt:43): what a long press opens, and everything the sheet
 * needs to act without asking the page it came from.
 *
 * `start`/`track`/`pin`/`id` are the four ways a sheet names its subject: a row
 * offset, a track id, a pinned kind+id, or the collection id. `songs`/`writable`
 * are the playlist-specific counts the sheet prints. `library` says whether the
 * listing can be read from the library at all (a folder target can, a queue
 * target cannot), and `pinned`/`from` carry the two bits the word list reads.
 */
export class SheetTarget {
  readonly kind: SheetKind;
  readonly title: string;
  readonly listing: Listing | null;
  readonly generation: number;
  readonly start: number;
  readonly track: number | null;
  readonly pin: Kind | null;
  readonly id: number;
  readonly songs: number;
  readonly writable: boolean;
  readonly slot: number;
  readonly cur: number;
  readonly size: number;
  readonly revision: number;
  readonly library: boolean;
  readonly pinned: boolean | null;
  readonly from: SheetFrom;

  constructor(kind: SheetKind, title: string, listing: Listing | null = null,
    generation: number = 0, start: number = 0, track: number | null = null,
    pin: Kind | null = null, id: number = 0, songs: number = 0,
    writable: boolean = false, slot: number = -1, cur: number = -1, size: number = 0,
    revision: number = 0, library: boolean = true, pinned: boolean | null = null,
    from: SheetFrom = SheetFrom.Other) {
    this.kind = kind;
    this.title = title;
    this.listing = listing;
    this.generation = generation;
    this.start = start;
    this.track = track;
    this.pin = pin;
    this.id = id;
    this.songs = songs;
    this.writable = writable;
    this.slot = slot;
    this.cur = cur;
    this.size = size;
    this.revision = revision;
    this.library = library;
    this.pinned = pinned;
    this.from = from;
  }
}

// Sheets.kt:6-32 — the words a sheet shows. They are lower case here and the
// roles case them at draw time, exactly as the original does.
export const PLAY = 'play';
export const PLAY_NEXT = 'play next';
export const ADD = 'add to now playing';
export const SHUFFLE = 'shuffle';
export const PIN = 'pin to quickplay';
export const UNPIN_QP = 'unpin from quickplay';
export const UNPIN = 'unpin';
export const INFO = 'info';
export const DELETE_PLAYLIST = 'delete playlist';
export const KEEP_PLAYLIST = 'keep playlist';
export const DELETE_ASK = 'delete playlist?';
export const DELETE = 'delete';
export const DELETE_SONG = 'delete song';
export const KEEP_SONG = 'keep song';
export const DELETE_SONG_ASK = 'delete song?';
export const DELETE_ALBUM = 'delete album';
export const KEEP_ALBUM = 'keep album';
export const DELETE_ALBUM_ASK = 'delete album?';
export const REMOVE = 'remove';
export const MOVE_UP = 'move up';
export const MOVE_DOWN = 'move down';
export const ADD_TO_PLAYLIST = 'add to playlist';
export const OPEN_PLAYLIST = 'open playlist';
export const RENAME_PLAYLIST = 'rename playlist';
export const GO_TO_ALBUM = 'go to album';
export const GO_TO_ARTIST = 'go to artist';
export const OPEN_ALBUM = 'open album';

// SheetActs.kt:16-17 — the two lines a write to the queue ends with. They are
// typed toasts: one line, no title.
export const ADD_TOAST = 'Songs added to now playing.';
export const PLAY_NEXT_TOAST = 'Songs will play next.';

/** Sheets.kt:34-37: the words no extra may take, because a kit sheet shows them. */
const kitWords: Set<string> = new Set<string>([
  PLAY, PLAY_NEXT, ADD, SHUFFLE, PIN, UNPIN_QP, UNPIN, INFO, DELETE_PLAYLIST, REMOVE, MOVE_UP,
  MOVE_DOWN, ADD_TO_PLAYLIST, OPEN_PLAYLIST, GO_TO_ALBUM, GO_TO_ARTIST, DELETE, RENAME_PLAYLIST,
  OPEN_ALBUM,
]);

/** `ExtraSheet` (Sheets.kt:65): a second sheet an extra opens. */
export class ExtraSheet {
  readonly title: string;
  readonly items: string[];
  readonly pick: (i: number) => boolean;

  constructor(title: string, items: string[], pick: (i: number) => boolean) {
    this.title = title;
    this.items = items;
    this.pick = pick;
  }
}

/** `SheetExtra` (Sheets.kt:63): one word the app adds to a sheet, and what it opens. */
export class SheetExtra {
  readonly word: string;
  readonly act: (now: number) => ExtraSheet | null;

  constructor(word: string, act: (now: number) => ExtraSheet | null) {
    this.word = word;
    this.act = act;
  }
}

/**
 * `sheetWords` (Sheets.kt:67-80): the whole word list, `sheetItems` plus the
 * delete verb a song or album target offers plus the app's extras.
 */
export function sheetWords(t: SheetTarget, pinned: boolean, del: boolean, extras: SheetExtra[],
  pins: boolean = true, renames: boolean = false, goArtist: boolean = false,
  goAlbum: boolean = true): string[] {
  for (let i = 0; i < extras.length; i++) {
    const w = extras[i].word;
    if (kitWords.has(w)) {
      throw new Error('an extra takes a word no kit sheet shows: ' + w);
    }
  }
  const deletable = del && (t.kind === SheetKind.Song || t.kind === SheetKind.Album);
  const out = sheetItems(t, pinned, pins, renames, goArtist, goAlbum);
  if (deletable) {
    out.push(DELETE);
  }
  for (let i = 0; i < extras.length; i++) {
    out.push(extras[i].word);
  }
  return out;
}

/**
 * `sheetItems` (Sheets.kt:82-129): the kit's own words for one target.
 *
 * `pin` is the one word that depends on `pins` / `pinned`: a target that cannot
 * be pinned shows no pin word at all, a pinned one offers the unpin word.
 */
export function sheetItems(t: SheetTarget, pinned: boolean, pins: boolean = true,
  renames: boolean = false, goArtist: boolean = false, goAlbum: boolean = true): string[] {
  const pin: string | null = !pins ? null : (pinned ? UNPIN_QP : PIN);
  switch (t.kind) {
    case SheetKind.Song: {
      const out: string[] = [];
      const all: (string | null)[] = [PLAY, PLAY_NEXT, ADD, ADD_TO_PLAYLIST, pin, INFO];
      for (let i = 0; i < all.length; i++) {
        const w = all[i];
        if (w !== null) {
          out.push(w);
        }
      }
      if (t.from !== SheetFrom.Album) {
        out.push(GO_TO_ALBUM);
      }
      if (goArtist) {
        out.push(GO_TO_ARTIST);
      }
      return out;
    }
    case SheetKind.Album:
    case SheetKind.Artist: {
      const out: string[] = [];
      const open: string | null =
        (t.kind === SheetKind.Album && t.from === SheetFrom.History) ? OPEN_ALBUM : null;
      const all: (string | null)[] = [PLAY, PLAY_NEXT, ADD, SHUFFLE, open, ADD_TO_PLAYLIST, pin];
      for (let i = 0; i < all.length; i++) {
        const w = all[i];
        if (w !== null) {
          out.push(w);
        }
      }
      return out;
    }
    case SheetKind.Genre:
    case SheetKind.Folder:
      return [PLAY, PLAY_NEXT, ADD, SHUFFLE, ADD_TO_PLAYLIST];
    case SheetKind.Playlist:
    case SheetKind.Favorites: {
      const out: string[] = [];
      if (t.songs > 0) {
        out.push(PLAY, PLAY_NEXT, ADD, ADD_TO_PLAYLIST, SHUFFLE);
      }
      out.push(OPEN_PLAYLIST);
      if (t.kind === SheetKind.Playlist && t.writable && renames) {
        out.push(RENAME_PLAYLIST);
      }
      if (t.kind === SheetKind.Playlist && t.writable) {
        out.push(DELETE_PLAYLIST);
      }
      return out;
    }
    case SheetKind.Tile: {
      const out: string[] = [];
      const w: string | null = !pins ? null : (pinned ? UNPIN : PIN);
      if (w !== null) {
        out.push(w);
      }
      out.push(PLAY_NEXT, ADD);
      return out;
    }
    case SheetKind.Queue: {
      const out: string[] = [REMOVE];
      if (t.slot !== t.cur && t.slot !== t.cur + 1) {
        out.push(PLAY_NEXT);
      }
      if (t.slot > 0) {
        out.push(MOVE_UP);
      }
      if (t.slot < t.size - 1) {
        out.push(MOVE_DOWN);
      }
      if (t.library) {
        out.push(INFO);
      }
      return out;
    }
    case SheetKind.Entry: {
      const out: string[] = [];
      const all: (string | null)[] = [PLAY, PLAY_NEXT, ADD, ADD_TO_PLAYLIST, pin];
      for (let i = 0; i < all.length; i++) {
        const w = all[i];
        if (w !== null) {
          out.push(w);
        }
      }
      if (t.writable) {
        out.push(REMOVE);
        if (t.slot > 0) {
          out.push(MOVE_UP);
        }
        if (t.slot < t.size - 1) {
          out.push(MOVE_DOWN);
        }
      }
      out.push(INFO);
      if (goAlbum) {
        out.push(GO_TO_ALBUM);
      }
      out.push(GO_TO_ARTIST);
      return out;
    }
    default:
      return [];
  }
}
