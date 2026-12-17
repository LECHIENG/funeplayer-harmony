// LocalLibrary: an in-process `Library` over the user's own audio files.
//
// The Android original reads a MediaStore-backed provider over a wire protocol
// (3,000 lines of `wire` + `client`, deliberately not migrated). HarmonyOS has
// no equivalent provider a third-party app may read, so this file replaces the
// whole chain with an in-memory index:
//
//   Picker.pickFiles  ->  URIs of the files the user picked
//   Meta.readTags     ->  tags per file
//   Store             ->  one JSON document in the sandbox
//   LocalLibrary      ->  `Library` + `LibraryView`
//
// Three things are deliberately different from Android, and all come from the
// platform rather than from a shortcut (see M2 / R10 in migration_status.yaml):
//   * a root is the folder a song's URI lives in, derived from the index, not a
//     granted SAF tree. A picked folder cannot be walked: the document picker
//     answers a `file://docs/...` URI and `fileIo.listFile` refuses it with
//     13900020, so import is a file selection (up to 500 at a time) and the
//     settings page lists the folders those files came from.
//   * there is no automatic scan of the device. The library holds what the user
//     added, so a first launch is legitimately empty and is greeted with an
//     invitation, not an empty list. `rescan` re-reads the tags of the files the
//     index already names and drops the ones that can no longer be opened.
//   * `removeRoot(folder)` drops every song imported from that folder and gives
//     their grants back.
//
// Listings that need data this index cannot supply (history and queue) return
// empty pages and are declared in `caps().unindexed`. Favorite ids, quickplay
// pins and user playlists ride in the index document, so those listings answer
// real rows and survive a process restart.
// Search is answered from the three row lists the index already holds
// (`searchRows`, Catalog.kt:211-227).

import { common } from '@kit.AbilityKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Tok } from '../../gen/Tok';
import {
  ArtRef, Card, Flow, Kind, Library, LibraryCaps, LibraryState, LibraryView, Listing, Page,
  Quickplay, Row, ScanProgress, StateCell, TrackIds, TrackInfo,
} from '../api/Library';
import { Root } from '../api/Engine';
import { Section } from '../Section';
import { AlbumRec, LibraryIndex, PinRec, PlaylistRec, SongRec, Store, idOf } from './Store';
import { TagInfo, readCover, readTags } from './Meta';
import { activateRead, dropRead, persistRead } from './Picker';
import { M3uEntry, normalizeFsPath, parseM3u, playlistBaseName } from './M3u';
import { Lru, squarePixelArt, pixelArtOf, ArtKey } from '../art/Art';
import type { ArtImage } from '../art/Art';
import { PixelArt } from '../art/Art';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneLibrary';

/**
 * The largest side a decoded cover is kept on disk for. The quickplay panel and
 * the list rows ask 395 px; now-playing asks more and keeps its own warm path,
 * so caching everything would only fill the cache directory with megabytes.
 */
const COVER_CACHE_SIDE: number = 640;

/** `artistId`: a stable id for a name, so artist rows survive a relaunch. */
function artistId(name: string): number {
  return idOf(`artist:${name}`);
}

/** `genreId`: the same trick for genres. */
function genreId(name: string): number {
  return idOf(`genre:${name}`);
}

/** `albumId`: keyed by name plus artist, so two "Greatest Hits" stay apart. */
function albumId(name: string, artist: string): number {
  return idOf(`album:${artist}:${name}`);
}

/**
 * `decode`: a URI path segment as text.
 *
 * A document URI from the picker percent-encodes everything outside unreserved
 * characters (`Wake%20me%20up.m4a`), so a name taken from the URI has to be
 * decoded before it is shown as a title. A malformed escape answers the input
 * unchanged rather than throwing into the import.
 */
function decode(segment: string): string {
  try {
    return decodeURIComponent(segment);
  } catch (e) {
    return segment;
  }
}

/** `baseName`: the file name without its directory, query or extension. */
function baseName(uri: string): string {
  const slash: number = uri.lastIndexOf('/');
  let name: string = slash >= 0 ? uri.substring(slash + 1) : uri;
  const query: number = name.lastIndexOf('?');
  if (query >= 0) {
    name = name.substring(0, query);
  }
  const dot: number = name.lastIndexOf('.');
  if (dot > 0) {
    name = name.substring(0, dot);
  }
  return decode(name.length === 0 ? uri : name);
}

/** `folderOf`: the directory part of the URI, for the folder listing. */
function folderOf(uri: string): string {
  const slash: number = uri.lastIndexOf('/');
  if (slash <= 0) {
    return '';
  }
  const head: string = uri.substring(0, slash);
  const prev: number = head.lastIndexOf('/');
  return decode(prev >= 0 ? head.substring(prev + 1) : head);
}

/** `parentOf`: the whole directory URI a file URI lives in, for a library root. */
function parentOf(uri: string): string {
  const slash: number = uri.lastIndexOf('/');
  return slash > 0 ? uri.substring(0, slash) : uri;
}

/**
 * `LocalQuickplay`: this build's `Quickplay` (kit/api/.../Quickplay.kt).
 *
 * The original keeps the pins in the provider's database. This build keeps them
 * in the index document `Store` owns: `pins` is the very array `LibraryIndex`
 * carries, so a pin / unpin mutates it in place and writes the document back —
 * a pin survives a relaunch exactly as a database row would.
 *
 * `revision` is a counter bumped on every change, which is what
 * `ApiQuickplay.changes` watches; `available` is always true here, because a pin
 * store always exists.
 */
export class LocalQuickplay implements Quickplay {
  /** The pins, in pin order — the index's own array, what `Listing.pins()` lists. */
  readonly pins: PinRec[];
  private readonly store: Store;
  private readonly rev: StateCell<number> = new StateCell<number>(0);
  private readonly avail: StateCell<boolean> = new StateCell<boolean>(true);

  constructor(store: Store, pins: PinRec[]) {
    this.store = store;
    this.pins = pins;
  }

  /** Current quickplay revision value (for view snapshot caching). */
  revValue(): number {
    return this.rev.get();
  }

  revision(): Flow<number> {
    return this.rev;
  }

  available(): Flow<boolean> {
    return this.avail;
  }

  /** `pin(kind, id)`: a pin that is already there changes nothing. */
  pin(kind: Kind, id: number): void {
    if (this.has(kind, id)) {
      return;
    }
    const p: PinRec = { kind: kind, id: id };
    this.pins.push(p);
    this.rev.set(this.rev.get() + 1);
    this.store.save();
  }

  /** 	ouch: bump the revision so quickplay readers refresh (history changed). */
  touch(): void {
    this.rev.set(this.rev.get() + 1);
  }

  /** `unpin(kind, id)`. */
  unpin(kind: Kind, id: number): void {
    for (let i = 0; i < this.pins.length; i++) {
      if (this.pins[i].kind === kind && this.pins[i].id === id) {
        this.pins.splice(i, 1);
        this.rev.set(this.rev.get() + 1);
        this.store.save();
        return;
      }
    }
  }

  /** `has(kind, id)`: the store's own answer for `LibraryView.pinned`. */
  has(kind: Kind, id: number): boolean {
    for (let i = 0; i < this.pins.length; i++) {
      if (this.pins[i].kind === kind && this.pins[i].id === id) {
        return true;
      }
    }
    return false;
  }
}

/** `viewOf`: a `LibraryView` frozen on one snapshot and one generation. */
class LocalView implements LibraryView {
  private readonly idx: LibraryIndex;
  private readonly gen: number;
  private readonly pins: PinRec[];
  private cache: Map<string, Row[]> = new Map<string, Row[]>();

  constructor(idx: LibraryIndex, gen: number, pins: PinRec[]) {
    this.idx = idx;
    this.gen = gen;
    this.pins = pins;
  }

  generation(): number {
    return this.gen;
  }

  /** `rowsOf`: the whole listing as rows. Cached per view, per listing. */
  private rowsOf(listing: Listing): Row[] {
    // The cache is keyed by the whole listing, not just its kind: `ArtistAlbums(1)`
    // and `ArtistAlbums(2)` share a kind, and a kind-only key answered the first
    // artist's albums for every other artist.
    const key: string = listing.key();
    const hit: Row[] | undefined = this.cache.get(key);
    if (hit !== undefined) {
      return hit;
    }
    const rows: Row[] = [];
    const kind: number = listing.kind;
    if (kind === Listing.SONGS || kind === Listing.FOLDER_TRACKS) {
      this.songRows(rows);
    } else if (kind === Listing.ALBUMS) {
      this.albumRows(rows);
    } else if (kind === Listing.ARTISTS) {
      this.artistRows(rows);
    } else if (kind === Listing.GENRES) {
      this.genreRows(rows);
    } else if (kind === Listing.FOLDER) {
      this.folderRows(rows);
    } else if (kind === Listing.ALBUM_TRACKS) {
      this.albumTrackRows(rows, listing.id);
    } else if (kind === Listing.ARTIST_TRACKS) {
      this.artistTrackRows(rows, listing.id);
    } else if (kind === Listing.GENRE_TRACKS) {
      this.genreTrackRows(rows, listing.id);
    } else if (kind === Listing.ARTIST_ALBUMS) {
      this.artistAlbumRows(rows, listing.id);
    } else if (kind === Listing.GENRE_ALBUMS) {
      this.genreAlbumRows(rows, listing.id);
    } else if (kind === Listing.SEARCH) {
      this.searchRows(rows, listing);
    } else if (kind === Listing.PINS) {
      this.pinRows(rows);
    } else if (kind === Listing.FAVORITES) {
      this.favoriteRows(rows);
    } else if (kind === Listing.PLAYLISTS) {
      this.playlistRows(rows);
    } else if (kind === Listing.PLAYLIST_TRACKS) {
      this.playlistTrackRows(rows, listing.id);
    } else if (kind === Listing.NEW_ALBUMS) {
      this.newAlbumRows(rows);
    } else if (kind === Listing.HISTORY) {
      this.historyRows(rows);
    }
    this.cache.set(key, rows);
    return rows;
  }

  /**
   * `pinRows`: the pinned items, in pin order — what `Listing.pins()` lists.
   *
   * A pin names a row of the listing its kind lives in; a pin whose row is gone
   * (the song was removed) drops out, exactly as a database join would drop it.
   */
  private pinRows(rows: Row[]): void {
    for (let i = 0; i < this.pins.length; i++) {
      const p: PinRec = this.pins[i];
      const listing: Listing | null = p.kind === Kind.Song ? Listing.songs()
        : (p.kind === Kind.Album ? Listing.albums()
          : (p.kind === Kind.Artist ? Listing.artists()
            : (p.kind === Kind.Genre ? Listing.genres() : null)));
      if (listing === null) {
        continue;
      }
      const all: Row[] = this.rowsOf(listing);
      for (let j = 0; j < all.length; j++) {
        if (all[j].id === p.id) {
          rows.push(all[j]);
          break;
        }
      }
    }
  }

  /** Favorite songs in the order they were added; removed files are skipped. */
  private favoriteRows(rows: Row[]): void {
    for (let i = 0; i < this.idx.favorites.length; i++) {
      const s: SongRec | null = this.findSong(this.idx.favorites[i]);
      if (s !== null) {
        rows.push(this.songRow(s));
      }
    }
  }

  private playlistRows(rows: Row[]): void {
    for (let i = 0; i < this.idx.playlists.length; i++) {
      const p = this.idx.playlists[i];
      rows.push(new Row(p.id, Kind.Playlist, p.name, '', null, null, null, null, null,
        p.tracks.length, null, true));
    }
  }

  private playlistTrackRows(rows: Row[], id: number): void {
    for (let i = 0; i < this.idx.playlists.length; i++) {
      const p = this.idx.playlists[i];
      if (p.id !== id) {
        continue;
      }
      for (let j = 0; j < p.tracks.length; j++) {
        const s: SongRec | null = this.findSong(p.tracks[j]);
        if (s !== null) {
          rows.push(this.songRow(s));
        }
      }
      return;
    }
  }

  /**
   * `Section.sorted` (Catalog.kt:276-282): by the section sort key, then by the
   * name — the order the hub's letter tiles need to group a listing.
   */
  private sectionSort(rows: Row[], the: boolean): void {
    const keys: string[] = [];
    for (let i = 0; i < rows.length; i++) {
      keys.push(Section.key(rows[i].title, the).sort);
    }
    const order: number[] = [];
    for (let i = 0; i < rows.length; i++) {
      order.push(i);
    }
    order.sort((a: number, b: number): number => {
      const c: number = Section.compare(keys[a], keys[b]);
      return c !== 0 ? c : Section.compare(rows[a].title, rows[b].title);
    });
    const sorted: Row[] = [];
    for (let i = 0; i < order.length; i++) {
      sorted.push(rows[order[i]]);
    }
    rows.length = 0;
    for (let i = 0; i < sorted.length; i++) {
      rows.push(sorted[i]);
    }
  }

  /** `songRows`: every song, title first. */
  private songRows(rows: Row[]): void {
    for (let i = 0; i < this.idx.songs.length; i++) {
      rows.push(this.songRow(this.idx.songs[i]));
    }
    this.sectionSort(rows, false);
  }

  /**
   * `songRow`: one song as a row.
   *
   * `sub` is the artist alone, exactly as the original's `fake/Catalog.kt`
   * builds it (`t.credit`); the album travels in the `album` field. Joining
   * them here looked reasonable but breaks now playing, which takes `sub` as
   * the artist line and prints "artist · album" over a separate album line.
   */
  private songRow(s: SongRec): Row {
    let sub: string = s.artist;
    if (sub.length === 0) {
      sub = s.albumArtist;
    }
    return new Row(s.id, Kind.Song, s.title, sub, ArtRef.ofTrack(s.id), null,
      s.durationMs, null, s.album.length > 0 ? s.album : null);
  }

  private albumRows(rows: Row[]): void {
    for (let i = 0; i < this.idx.albums.length; i++) {
      rows.push(this.albumRow(this.idx.albums[i]));
    }
    this.sectionSort(rows, false);
  }

  /** `albumRow`: one album as a row — the shape `albumRows` and `newAlbumRows` both list. */
  private albumRow(a: AlbumRec): Row {
    return new Row(a.id, Kind.Album, a.name, a.artist,
      ArtRef.ofTrack(a.songIds.length > 0 ? a.songIds[0] : a.id), null, null, null,
      null, a.songIds.length, null);
  }

  /** `historyRows`: `Listing.HISTORY` — the played track ids, newest first. */
  private historyRows(rows: Row[]): void {
    const ids: number[] = this.idx.history === undefined ? [] : this.idx.history;
    const cap: number = Math.trunc(Tok.history_rows);
    let n: number = 0;
    for (let i = 0; i < ids.length && n < cap; i++) {
      const s: SongRec | null = this.findSong(ids[i]);
      if (s === null) {
        continue;
      }
      rows.push(this.songRow(s));
      n++;
    }
  }
  /**
   * `newAlbumRows`: `Listing.NEW_ALBUMS` — `newest_albums` (library.cpp:877-908).
   *
   * The original keeps a `newest_` vector of album indices next to the snapshot:
   * an album's key is the newest `mtime` among its tracks, the list is the
   * albums with a nonzero count, newest first, truncated to `kNewest`. Three
   * details are ported as they are:
   *   * only albums that hold a track are listed (`s.album(a).count`);
   *   * ties break by the higher album index (`x > y`), which is the order the
   *     snapshot stores albums in — here, the order `rebuildAlbums` appended
   *     them;
   *   * the cap is `tok::history_rows >> 16`. The Android token table carries
   *     `100 << 16`, so the cap is 100, and this port's `Tok.history_rows`
   *     already is the unshifted 100.
   * The original's `rec.mtime` is the file's mtime read from the paths table;
   * this index has no paths table, so `SongRec.addedMs` (import time) stands in.
   * Rows are the very rows `albumRows` builds.
   */
  private newAlbumRows(rows: Row[]): void {
    const added: Map<number, number> = new Map<number, number>();
    for (let i = 0; i < this.idx.songs.length; i++) {
      added.set(this.idx.songs[i].id, this.idx.songs[i].addedMs);
    }
    const newest: number[] = [];
    const order: number[] = [];
    for (let i = 0; i < this.idx.albums.length; i++) {
      const a: AlbumRec = this.idx.albums[i];
      let at: number = Number.MIN_SAFE_INTEGER;
      for (let j = 0; j < a.songIds.length; j++) {
        const ms: number | undefined = added.get(a.songIds[j]);
        if (ms !== undefined && ms > at) {
          at = ms;
        }
      }
      newest.push(at);
      if (a.songIds.length > 0) {
        order.push(i);
      }
    }
    order.sort((x: number, y: number): number => {
      if (newest[x] !== newest[y]) {
        return newest[x] > newest[y] ? -1 : 1;
      }
      return x > y ? -1 : (x < y ? 1 : 0);
    });
    const cap: number = Math.trunc(Tok.history_rows);
    const picked: string[] = [];
    for (let i = 0; i < order.length && i < cap; i++) {
      picked.push(`${this.idx.albums[order[i]].id}:${newest[order[i]]}@${order[i]}`);
      rows.push(this.albumRow(this.idx.albums[order[i]]));
    }
    // One line, so a cold start shows the whole order: `id:key@index` per album,
    // newest key first. The key is the album's newest `addedMs`.
    hilog.info(DOMAIN, TAG, 'new albums: %{public}s', picked.join(' '));
  }

  private artistRows(rows: Row[]): void {
    const names: string[] = [];
    const counts: number[] = [];
    for (let i = 0; i < this.idx.songs.length; i++) {
      const n: string = this.idx.songs[i].artist;
      if (n.length === 0) {
        continue;
      }
      const at: number = names.indexOf(n);
      if (at < 0) {
        names.push(n);
        counts.push(1);
      } else {
        counts[at] = counts[at] + 1;
      }
    }
    const order: number[] = [];
    for (let i = 0; i < names.length; i++) {
      order.push(i);
    }
    const keys: string[] = [];
    for (let i = 0; i < names.length; i++) {
      keys.push(Section.key(names[i], true).sort);
    }
    order.sort((a: number, b: number): number => {
      const c: number = Section.compare(keys[a], keys[b]);
      return c !== 0 ? c : Section.compare(names[a], names[b]);
    });
    for (let i = 0; i < order.length; i++) {
      const k: number = order[i];
      rows.push(new Row(artistId(names[k]), Kind.Artist, names[k], '', null, null, null,
        null, null, counts[k], null));
    }
  }

  /**
   * `search(query, kind)` (Catalog.kt:211-227): the artists, then the albums, then
   * the songs whose folded title contains the folded query, filtered by the
   * listing's kind. An empty query matches nothing. The original's `huge` branch
   * (a fake fixture of 100k rows) has no counterpart here.
   */
  private searchRows(rows: Row[], listing: Listing): void {
    const q: string = ArtKey.fold(listing.query);
    if (q.length === 0) {
      return;
    }
    const of: number = listing.of;
    const wants = (k: Kind): boolean => of < 0 || of === k;
    const head: Row[] = [];
    if (wants(Kind.Artist)) {
      const all: Row[] = [];
      this.artistRows(all);
      for (let i = 0; i < all.length; i++) {
        if (ArtKey.fold(all[i].title).indexOf(q) >= 0) {
          head.push(all[i]);
        }
      }
    }
    if (wants(Kind.Album)) {
      const all: Row[] = [];
      this.albumRows(all);
      for (let i = 0; i < all.length; i++) {
        if (ArtKey.fold(all[i].title).indexOf(q) >= 0) {
          head.push(all[i]);
        }
      }
    }
    if (wants(Kind.Song)) {
      const all: Row[] = [];
      this.songRows(all);
      for (let i = 0; i < all.length; i++) {
        if (ArtKey.fold(all[i].title).indexOf(q) >= 0) {
          head.push(all[i]);
        }
      }
    }
    for (let i = 0; i < head.length; i++) {
      rows.push(head[i]);
    }
  }

  /** `genreRows`: one row per genre name, with its song count. */
  private genreRows(rows: Row[]): void {
    const names: string[] = [];
    const counts: number[] = [];
    for (let i = 0; i < this.idx.songs.length; i++) {
      const n: string = this.idx.songs[i].genre;
      if (n.length === 0) {
        continue;
      }
      const at: number = names.indexOf(n);
      if (at < 0) {
        names.push(n);
        counts.push(1);
      } else {
        counts[at] = counts[at] + 1;
      }
    }
    for (let i = 0; i < names.length; i++) {
      rows.push(new Row(genreId(names[i]), Kind.Genre, names[i], '', null, null, null,
        null, null, counts[i], null));
    }
    this.sectionSort(rows, false);
  }

  /** `folderRows`: one synthetic root, since there are no granted trees. */
  private folderRows(rows: Row[]): void {
    rows.push(new Row(0, Kind.Folder, 'Imported', '', null, null, null, null, null,
      this.idx.songs.length, null));
  }

  private albumTrackRows(rows: Row[], album: number): void {
    for (let i = 0; i < this.idx.albums.length; i++) {
      const a: AlbumRec = this.idx.albums[i];
      if (a.id !== album) {
        continue;
      }
      for (let j = 0; j < a.songIds.length; j++) {
        const s: SongRec | null = this.findSong(a.songIds[j]);
        if (s !== null) {
          rows.push(this.songRow(s));
        }
      }
      return;
    }
  }

  private artistTrackRows(rows: Row[], artist: number): void {
    for (let i = 0; i < this.idx.songs.length; i++) {
      const s: SongRec = this.idx.songs[i];
      if (artistId(s.artist) === artist) {
        rows.push(this.songRow(s));
      }
    }
  }

  private genreTrackRows(rows: Row[], genre: number): void {
    for (let i = 0; i < this.idx.songs.length; i++) {
      const s: SongRec = this.idx.songs[i];
      if (genreId(s.genre) === genre) {
        rows.push(this.songRow(s));
      }
    }
  }

  private artistAlbumRows(rows: Row[], artist: number): void {
    for (let i = 0; i < this.idx.albums.length; i++) {
      const a: AlbumRec = this.idx.albums[i];
      if (artistId(a.artist) === artist) {
        rows.push(new Row(a.id, Kind.Album, a.name, a.artist,
          ArtRef.ofTrack(a.songIds.length > 0 ? a.songIds[0] : a.id), null, null, null,
          null, a.songIds.length, null));
      }
    }
  }

  /** `genreAlbumRows`: the albums that hold at least one song of this genre. */
  private genreAlbumRows(rows: Row[], genre: number): void {
    for (let i = 0; i < this.idx.albums.length; i++) {
      const a: AlbumRec = this.idx.albums[i];
      let hit: boolean = false;
      for (let j = 0; j < a.songIds.length; j++) {
        const s: SongRec | null = this.findSong(a.songIds[j]);
        if (s !== null && genreId(s.genre) === genre) {
          hit = true;
          break;
        }
      }
      if (hit) {
        rows.push(new Row(a.id, Kind.Album, a.name, a.artist,
          ArtRef.ofTrack(a.songIds.length > 0 ? a.songIds[0] : a.id), null, null, null,
          null, a.songIds.length, null));
      }
    }
  }

  /** `findSong`: by id, linear. Fine at 500 rows; M3 can add a map if needed. */
  private findSong(id: number): SongRec | null {
    for (let i = 0; i < this.idx.songs.length; i++) {
      if (this.idx.songs[i].id === id) {
        return this.idx.songs[i];
      }
    }
    return null;
  }

  page(listing: Listing, offset: number, count: number): Page {
    const all: Row[] = this.rowsOf(listing);
    const from: number = offset < 0 ? 0 : offset;
    const to: number = from + count > all.length ? all.length : from + count;
    const slice: Row[] = from >= all.length ? [] : all.slice(from, to);
    return new Page(this.gen, from, all.length, slice);
  }

  /**
   * `sections`: one section byte per row, the way `Catalog.sections` builds it
   * (kit/fake/.../Catalog.kt). Artists, albums and songs classify every row —
   * artists ignore a leading "the" (`Rows.of(artistRows, true)`); a search only
   * has a rail when it filters by kind; a folder listing classifies just its
   * leading folder rows; every other listing has no rail at all.
   */
  sections(listing: Listing): Uint8Array {
    const kind: number = listing.kind;
    if (kind === Listing.ARTISTS) {
      return this.lettersOf(this.rowsOf(listing), true);
    }
    if (kind === Listing.ALBUMS || kind === Listing.SONGS) {
      return this.lettersOf(this.rowsOf(listing), false);
    }
    if (kind === Listing.SEARCH) {
      // Catalog.kt:101 — `rows(listing).sections()`, which folds a leading "the"
      // only when the search asked for artists.
      return listing.of >= 0
        ? this.lettersOf(this.rowsOf(listing), listing.of === Kind.Artist)
        : new Uint8Array(0);
    }
    if (kind === Listing.FOLDER) {
      const rows: Row[] = this.rowsOf(listing);
      let folders: number = 0;
      while (folders < rows.length && rows[folders].kind === Kind.Folder) {
        folders++;
      }
      return this.lettersOf(rows, false).slice(0, folders);
    }
    return new Uint8Array(0);
  }

  /** `lettersOf`: `Rows.of(rows, the).sections()` — one byte per row. */
  private lettersOf(rows: Row[], the: boolean): Uint8Array {
    const out: Uint8Array = new Uint8Array(rows.length);
    for (let i = 0; i < rows.length; i++) {
      out[i] = Section.key(rows[i].title, the).letter;
    }
    return out;
  }

  /** `jump`: without a rail there is nothing to jump to. */
  jump(listing: Listing, letter: number, count: number): Page | null {
    return null;
  }

  indexOf(listing: Listing, kind: Kind, id: number): number | null {
    const all: Row[] = this.rowsOf(listing);
    for (let i = 0; i < all.length; i++) {
      if (all[i].id === id && all[i].kind === kind) {
        return i;
      }
    }
    return null;
  }

  trackInfo(track: number): TrackInfo | null {
    const s: SongRec | null = this.findSong(track);
    if (s === null) {
      return null;
    }
    const lines: string[] = [];
    if (s.album.length > 0) {
      lines.push(s.album);
    }
    if (s.artist.length > 0) {
      lines.push(s.artist);
    }
    if (s.genre.length > 0) {
      lines.push(s.genre);
    }
    return new TrackInfo(s.uri, lines);
  }

  trackIds(track: number): TrackIds | null {
    const s: SongRec | null = this.findSong(track);
    if (s === null) {
      return null;
    }
    const artists: number[] = s.artist.length > 0 ? [artistId(s.artist)] : [];
    const album: number | null = s.album.length > 0 ? albumId(s.album, s.albumArtist) : null;
    const genre: number | null = s.genre.length > 0 ? genreId(s.genre) : null;
    return new TrackIds(artists, album, genre, [0]);
  }

  pinned(kind: Kind, id: number): boolean {
    for (let i = 0; i < this.pins.length; i++) {
      if (this.pins[i].kind === kind && this.pins[i].id === id) {
        return true;
      }
    }
    return false;
  }

  /** `artRef`: point the cover loader at the song's own file (embedded art). */
  artRef(track: number): ArtRef | null {
    const s: SongRec | null = this.findSong(track);
    if (s === null) {
      return null;
    }
    return ArtRef.ofTrack(track);
  }

  /** `art`: this build hands PixelMaps to the page layer, not raw bytes. */
  art(ref: ArtRef, maxSide: number): Uint8Array | null {
    return null;
  }
}

export class PlaylistImportResult {
  path: string = '';
  name: string = '';
  total: number = 0;
  matched: number = 0;
  playlistId: number | null = null;
  error: string = '';
}

/**
 * `LocalLibrary`: owns the index, the generation counter and the import flow.
 *
 * The generation is bumped once per mutation, never per added file, so a batch
 * import invalidates every open view exactly once.
 */
export class LocalLibrary implements Library {
  private readonly store: Store;
  private idx: LibraryIndex;
  private readonly gen: StateCell<number> = new StateCell<number>(0);
  private readonly stateCell: StateCell<LibraryState> =
    new StateCell<LibraryState>(new LibraryState(Card.Present, true));
  private readonly scanCell: StateCell<ScanProgress> =
    new StateCell<ScanProgress>(new ScanProgress(false, 0, false));
  private readonly artCell: StateCell<number> = new StateCell<number>(0);
  private readonly rootsCell: StateCell<Root[]> = new StateCell<Root[]>([]);
  /** Decoded covers, keyed `track:side`. One file's art never changes. */
  private readonly covers: Lru<ArtImage> = new Lru<ArtImage>(96 * 1024 * 1024,
    (b: ArtImage): number => b.byteCount());
  /** 同一封面的并发请求合并成一次读盘/解码。 */
  private readonly coverJobs: Map<string, Promise<ArtImage | null>> =
    new Map<string, Promise<ArtImage | null>>();
  /** 已确认没有内嵌封面的曲目，避免滚动时反复打开音频文件提取又失败。 */
  private readonly noArt: Set<number> = new Set<number>();
  /** 每首曲目只提取一次原始封面（规范化为 <=1024 的中心正方形），
   *  不同页面要不同尺寸时直接从母图缩放，不再重新读音频标签。 */
  private readonly masters: Map<number, image.PixelMap> = new Map<number, image.PixelMap>();
  /** `cacheDir`: where decoded covers are kept between processes. */
  private readonly cacheDir: string;
  private ver: number = 0;
  private readonly capsValue: LibraryCaps;
  /** The quickplay pin store; its `pins` array is what every view reads. */
  private readonly qp: LocalQuickplay;

  constructor(ctx: common.Context) {
    this.store = new Store(ctx);
    this.cacheDir = ctx.cacheDir;
    this.idx = this.store.load();
    // The pin store writes through to the index document, so it can only be
    // built once the document is loaded.
    this.qp = new LocalQuickplay(this.store, this.idx.pins);
    this.stateCell.set(new LibraryState(Card.Present, this.idx.songs.length === 0));
    this.rootsCell.set(this.rootsOf());
    this.capsValue = new LibraryCaps(true, true, true,
      [Listing.PINS, Listing.HISTORY, Listing.QUEUE]);
    // The grants were persisted when the files were picked; a new process has
    // them stored but not active, so they are switched on before anything reads
    // a file.
    this.activateGrants();
    // 先异步预热最近用过的磁盘封面，首帧结束后进入页面可直接同步命中。
    this.warmRecentCovers(24).catch((e: Error) => {
      hilog.warn(DOMAIN, TAG, 'warm recent covers failed: %{public}s', e.message);
    });
  }

  /** `activateGrants`: turn this run's persisted read grants on (see `Picker`). */
  private activateGrants(): void {
    const uris: string[] = this.uris();
    if (uris.length === 0) {
      return;
    }
    activateRead(uris).then((): void => {
      hilog.info(DOMAIN, TAG, 'grants activated for %{public}d files', uris.length);
    }).catch((e: Error) => {
      hilog.warn(DOMAIN, TAG, 'grant activation failed: %{public}s', JSON.stringify(e));
    });
  }

  /**
   * `recordPlay(id)`: the built-in shelf's `played(track)` — called when a
   * track actually starts playing. Dedupes to the front, caps the table and
   * persists so history survives a relaunch.
   */
  recordPlay(id: number): void {
    let found: boolean = false;
    for (let i = 0; i < this.idx.songs.length; i++) {
      if (this.idx.songs[i].id === id) {
        found = true;
        break;
      }
    }
    if (!found) {
      return;
    }
    if (this.idx.history === undefined) {
      this.idx.history = [];
    }
    const h: number[] = this.idx.history;
    const at: number = h.indexOf(id);
    if (at === 0) {
      return;
    }
    if (at > 0) {
      h.splice(at, 1);
    }
    h.unshift(id);
    const cap: number = Math.trunc(Tok.history_tableCap);
    if (h.length > cap) {
      h.length = cap;
    }
    this.store.save();
    this.gen.set(this.gen.get() + 1);
    this.qp.touch();
    hilog.info(DOMAIN, TAG, 'history play: id=%{public}d count=%{public}d', id, h.length);
  }
  generation(): Flow<number> {
    return this.gen;
  }

  /**
   * `rootsOf`: the folders the imported songs live in, in import order.
   *
   * A root is derived, not stored: the index names every file, and a file's
   * directory is the folder the settings page lists. `available` is always true
   * because the folder is only listed while it still holds an imported song; a
   * folder whose files are all gone drops out of the list with them.
   */
  private rootsOf(): Root[] {
    const out: Root[] = [];
    for (let i = 0; i < this.idx.songs.length; i++) {
      const uri: string = parentOf(this.idx.songs[i].uri);
      let seen: boolean = false;
      for (let j = 0; j < out.length; j++) {
        if (out[j].uri === uri) {
          seen = true;
          break;
        }
      }
      if (!seen) {
        out.push(new Root(idOf(uri), uri, true));
      }
    }
    return out;
  }

  /**
   * `roots`: the folders the library's files live in.
   *
   * On Android a root is a granted SAF tree that a scanner walks. Here import is
   * a file selection (a picked folder cannot be walked — see the header), so the
   * roots are read back out of the index.
   */
  roots(): Flow<Root[]> {
    return this.rootsCell;
  }

  /** `scan`: the progress of the last import or rescan, idle when none has run. */
  scan(): Flow<ScanProgress> {
    return this.scanCell;
  }

  /** `state`: present card, first only while nothing has been imported. */
  state(): Flow<LibraryState> {
    return this.stateCell;
  }

  /** `artRevision`: bumped alongside the index; covers live with the index. */
  artRevision(): Flow<number> {
    return this.artCell;
  }

  private viewCacheKey: string = '';
  private viewCache: LocalView | null = null;

  view(): LibraryView {
    // One snapshot per library / history / pin revision: pages ask for a view
    // many times a frame, and building a fresh LocalView threw away its row
    // cache every time.
    const key: string = this.ver + ':' + this.gen.get() + ':' + this.qp.revValue();
    if (this.viewCache !== null && this.viewCacheKey === key) {
      return this.viewCache;
    }
    this.viewCache = new LocalView(this.idx, this.ver, this.qp.pins);
    this.viewCacheKey = key;
    return this.viewCache;
  }

  viewAt(generation: number): LibraryView {
    // Only one snapshot is ever live, so an older generation gets the current
    // one instead of throwing; the page layer re-reads on invalidate anyway.
    return this.view();
  }

  /**
   * `quickplay`: this build's pin store. The original's `Library` carries it as
   * `src.quickplay`; the port's `Library` interface has no such member, so the
   * concrete class answers it.
   */
  quickplay(): Quickplay {
    return this.qp;
  }

  /** Whether a known track is currently in favorites. */
  hasFavorite(track: number): boolean {
    return this.idx.favorites.indexOf(track) >= 0;
  }

  /** Toggle one known track and persist the index atomically. Returns its new state. */
  toggleFavorite(track: number): boolean {
    if (this.find(track) === null) {
      return false;
    }
    const at = this.idx.favorites.indexOf(track);
    if (at >= 0) {
      this.idx.favorites.splice(at, 1);
      this.bump();
      this.store.save();
      return false;
    }
    this.idx.favorites.push(track);
    this.bump();
    this.store.save();
    return true;
  }

  removeFavorite(track: number): boolean {
    const at = this.idx.favorites.indexOf(track);
    if (at < 0) {
      return false;
    }
    this.idx.favorites.splice(at, 1);
    this.bump();
    this.store.save();
    return true;
  }

  moveFavorite(from: number, to: number): boolean {
    if (from < 0 || from >= this.idx.favorites.length || to < 0 || to >= this.idx.favorites.length) {
      return false;
    }
    const moved = this.idx.favorites.splice(from, 1)[0];
    this.idx.favorites.splice(to, 0, moved);
    this.bump();
    this.store.save();
    return true;
  }

  playlists(): PlaylistRec[] {
    return this.idx.playlists.map((p: PlaylistRec): PlaylistRec => ({
      id: p.id, name: p.name, tracks: p.tracks.slice(),
    }));
  }

  createPlaylist(name: string, tracks: number[]): number | null {
    const clean = name.trim();
    if (clean.length === 0 || this.playlistNameTaken(clean)) {
      return null;
    }
    const ids = this.uniqueLiveTracks(tracks);
    let id = idOf(`playlist:${clean.normalize('NFKC').toLocaleLowerCase()}`);
    while (this.idx.playlists.some((p: PlaylistRec): boolean => p.id === id)) {
      id = id >= 0x7FFFFFFE ? 1 : id + 1;
    }
    this.idx.playlists.push({ id, name: clean, tracks: ids });
    this.bump();
    this.store.save();
    return id;
  }

  addToPlaylist(id: number, tracks: number[]): number {
    for (let i = 0; i < this.idx.playlists.length; i++) {
      const p = this.idx.playlists[i];
      if (p.id !== id) {
        continue;
      }
      const before = p.tracks.length;
      const ids = this.uniqueLiveTracks(tracks);
      for (let j = 0; j < ids.length; j++) {
        if (p.tracks.indexOf(ids[j]) < 0) {
          p.tracks.push(ids[j]);
        }
      }
      const added = p.tracks.length - before;
      if (added > 0) {
        this.bump();
        this.store.save();
      }
      return added;
    }
    return 0;
  }

  removeFromPlaylist(id: number, track: number): boolean {
    for (let i = 0; i < this.idx.playlists.length; i++) {
      const p = this.idx.playlists[i];
      if (p.id === id) {
        const at = p.tracks.indexOf(track);
        if (at < 0) {
          return false;
        }
        p.tracks.splice(at, 1);
        this.bump();
        this.store.save();
        return true;
      }
    }
    return false;
  }

  movePlaylistTrack(id: number, from: number, to: number): boolean {
    for (let i = 0; i < this.idx.playlists.length; i++) {
      const p = this.idx.playlists[i];
      if (p.id === id) {
        if (from < 0 || from >= p.tracks.length || to < 0 || to >= p.tracks.length) {
          return false;
        }
        const moved = p.tracks.splice(from, 1)[0];
        p.tracks.splice(to, 0, moved);
        this.bump();
        this.store.save();
        return true;
      }
    }
    return false;
  }

  renamePlaylist(id: number, name: string): boolean {
    const clean = name.trim();
    if (clean.length === 0) {
      return false;
    }
    for (let i = 0; i < this.idx.playlists.length; i++) {
      const p = this.idx.playlists[i];
      if (p.id === id) {
        if (p.name === clean) {
          return true;
        }
        if (this.playlistNameTaken(clean)) {
          return false;
        }
        p.name = clean;
        this.bump();
        this.store.save();
        return true;
      }
    }
    return false;
  }

  deletePlaylist(id: number): boolean {
    for (let i = 0; i < this.idx.playlists.length; i++) {
      if (this.idx.playlists[i].id === id) {
        this.idx.playlists.splice(i, 1);
        this.bump();
        this.store.save();
        return true;
      }
    }
    return false;
  }

  private playlistNameTaken(name: string): boolean {
    const folded = name.normalize('NFKC').trim().toLocaleLowerCase();
    return this.idx.playlists.some((p: PlaylistRec): boolean =>
      p.name.normalize('NFKC').trim().toLocaleLowerCase() === folded);
  }

  private uniqueLiveTracks(tracks: number[]): number[] {
    const out: number[] = [];
    for (let i = 0; i < tracks.length; i++) {
      if (this.find(tracks[i]) !== null && out.indexOf(tracks[i]) < 0) {
        out.push(tracks[i]);
      }
    }
    return out;
  }

  caps(): LibraryCaps {
    return this.capsValue;
  }

  /** `songCount`: how many files are in the library right now. */
  get songCount(): number {
    return this.idx.songs.length;
  }

  /** `isEmpty`: a first launch, where an invitation belongs instead of a list. */
  isEmpty(): boolean {
    return this.idx.songs.length === 0;
  }

  /** `uris`: every imported URI, in import order. */
  uris(): string[] {
    const out: string[] = [];
    for (let i = 0; i < this.idx.songs.length; i++) {
      out.push(this.idx.songs[i].uri);
    }
    return out;
  }

  /** `has`: whether this URI is already indexed, by its stable id. */
  has(uri: string): boolean {
    return this.find(idOf(uri)) !== null;
  }

  /**
   * `cover`: the track's embedded album art, decoded to exactly `side` px.
   *
   * The original reads cover bytes from the media store and decodes them off
   * the main thread. Here the only source is `fetchAlbumCover`, which hands
   * back a PixelMap, so the image takes the same centre-square crop and scale
   * to `side` that `Art.squareArt` applies. Exactness matters: the now-playing
   * painter only draws a cover whose width equals the art slot's side, and
   * falls back to the tile placeholder otherwise.
   *
   * Results are cached per track and side. A mutation clears the cache,
   * because a re-read tag can change the art.
   */
  async cover(track: number, side: number): Promise<ArtImage | null> {
    if (side <= 0) {
      return null;
    }
    const key: string = `${track}:${side}`;
    const hit: ArtImage | undefined = this.covers.get(key);
    if (hit !== undefined) {
      return hit;
    }
    if (this.noArt.has(track)) {
      return null;
    }
    const running: Promise<ArtImage | null> | undefined = this.coverJobs.get(key);
    if (running !== undefined) {
      return await running;
    }
    const job: Promise<ArtImage | null> = this.loadCover(track, side, key);
    this.coverJobs.set(key, job);
    try {
      return await job;
    } finally {
      this.coverJobs.delete(key);
    }
  }

  /** 同步读内存缓存：页面重进/滚动回看时直接拿到精确尺寸封面，不再等 Promise。 */
  peekCover(track: number, side: number): ArtImage | null {
    if (side <= 0) {
      return null;
    }
    const hit: ArtImage | undefined = this.covers.get(`${track}:${side}`);
    return hit === undefined ? null : hit;
  }

  private async loadCover(track: number, side: number, key: string): Promise<ArtImage | null> {
    const cached: ArtImage | null = await this.readCoverCache(key, side);
    if (cached !== null) {
      this.covers.put(key, cached);
      return cached;
    }
    const s: SongRec | null = this.find(track);
    if (s === null) {
      return null;
    }
    return await this.coverSlot(async (): Promise<ArtImage | null> => {
      const again: ArtImage | undefined = this.covers.get(key);
      if (again !== undefined) {
        return again;
      }
      let master: image.PixelMap | undefined = this.masters.get(track);
      if (master === undefined) {
        let map: image.PixelMap | null = null;
        try {
          map = await readCover(s.uri);
        } catch (e) {
          // 打不开文件/权限尚未就绪属于暂时失败，不写入 noArt，下次请求还能恢复。
          hilog.warn(DOMAIN, TAG, 'cover read failed: %{public}s', JSON.stringify(e));
          return null;
        }
        if (map === null) {
          this.noArt.add(track);
          return null;
        }
        try {
          master = await this.makeMaster(map);
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'cover master failed: %{public}s', JSON.stringify(e));
          master = map;
        }
        if (master === undefined || master === null) {
          return null;
        }
        this.masters.set(track, master);
        if (this.masters.size > 24) {
          const oldest = this.masters.keys().next();
          if (oldest.done !== true && typeof oldest.value === 'number') {
            this.masters.delete(oldest.value);
          }
        }
      }
      try {
        const art: ArtImage | null = await this.artFromMaster(master, side);
        if (art !== null) {
          this.covers.put(key, art);
          this.writeCoverCache(key, art);
        }
        return art;
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'cover decode failed: %{public}s', JSON.stringify(e));
        return null;
      }
    });
  }

  /** 规范化母图：中心正方形，边长不超过 1024，之后按需 clone+缩放到各页尺寸。 */
  private async makeMaster(map: image.PixelMap): Promise<image.PixelMap> {
    const info = map.getImageInfoSync();
    const w: number = info.size.width;
    const h: number = info.size.height;
    const c: number = Math.min(w, h);
    if (c <= 0) {
      return map;
    }
    if (w !== c || h !== c) {
      const region: image.Region = {
        x: Math.trunc((w - c) / 2), y: Math.trunc((h - c) / 2),
        size: { width: c, height: c },
      };
      await map.crop(region);
    }
    const target: number = Math.min(c, 1024);
    if (c !== target) {
      const zoom: number = target / c;
      await map.scale(zoom, zoom);
    }
    return map;
  }

  private async artFromMaster(master: image.PixelMap, side: number): Promise<ArtImage | null> {
    const copy: image.PixelMap = await master.clone();
    const info = copy.getImageInfoSync();
    const cw: number = info.size.width;
    if (cw <= 0) {
      return null;
    }
    if (cw !== side) {
      const zoom: number = side / cw;
      await copy.scale(zoom, zoom);
    }
    const art = pixelArtOf(copy);
    if (art.width === side && art.height === side) {
      return art;
    }
    return squarePixelArt(copy, side);
  }

  
  private coverRunning: number = 0;
  private coverWait: (() => void)[] = [];

  private async coverSlot(job: () => Promise<ArtImage | null>): Promise<ArtImage | null> {
    if (this.coverRunning >= 3) {
      await new Promise<void>((r: () => void): void => {
        this.coverWait.push(r);
      });
    }
    this.coverRunning++;
    try {
      return await job();
    } finally {
      this.coverRunning--;
      const next = this.coverWait.shift();
      if (next !== undefined) {
        next();
      }
    }
  }

  /** Native centre-crop + scale to `side`, then read only `side²` pixels. */
  private async squareNative(map: image.PixelMap, side: number): Promise<ArtImage | null> {
    const info = map.getImageInfoSync();
    const w: number = info.size.width;
    const h: number = info.size.height;
    const c: number = Math.min(w, h);
    if (c <= 0) {
      return null;
    }
    try {
      if (w !== c || h !== c) {
        const region: image.Region = {
          x: Math.trunc((w - c) / 2), y: Math.trunc((h - c) / 2),
          size: { width: c, height: c },
        };
        await map.crop(region);
      }
      if (c !== side) {
        const zoom = side / c;
        await map.scale(zoom, zoom);
      }
      const art = pixelArtOf(map);
      if (art.width === side && art.height === side) {
        return art;
      }
      return squarePixelArt(map, side);
    } catch (e) {
      return squarePixelArt(map, side);
    }
  }

  /** `coverDir`: the disk cache folder, made on first use; '' when unwritable. */
  private coverDir(): string {
    if (this.cacheDir === '' || this.cacheDir === undefined) {
      return '';
    }
    const dir: string = `${this.cacheDir}/covers`;
    try {
      if (!fileIo.accessSync(dir)) {
        fileIo.mkdirSync(dir);
      }
      return dir;
    } catch (e) {
      return '';
    }
  }

  /** `coverFile`: one cover's file, keyed by track and side. */
  private coverFile(key: string): string {
    // `.rgba`：直接存 PixelMap 的 RGBA 字节，读盘时无需在主线程做
    // ARGB→RGBA 逐像素转换（旧 `.pa` 文件自动忽略并重建）。
    return `${this.coverDir()}/${key.replace(':', '_')}.rgba`;
  }

  /**
   * `readCoverCache`: a decoded cover from disk, or null.
   *
   * The read is async on purpose: `cover` is called from the frame's paint (the
   * quickplay panel asks for what it is about to draw), and a 624 KB sync read
   * plus the ARGB→RGBA pass inside `paintFrame` was a 90 ms frame on the
   * emulator. Awaiting puts that work between frames instead.
   */
  private async readCoverCache(key: string, side: number): Promise<ArtImage | null> {
    if (this.cacheDir === '' || side > COVER_CACHE_SIDE) {
      return null;
    }
    const path: string = this.coverFile(key);
    if (path === '/') {
      return null;
    }
    try {
      if (!fileIo.accessSync(path)) {
        return null;
      }
      const f = await fileIo.open(path, fileIo.OpenMode.READ_ONLY);
      try {
        const headBuf = new ArrayBuffer(8);
        if (await fileIo.read(f.fd, headBuf) < 8) {
          return null;
        }
        const head = new Int32Array(headBuf);
        const w: number = head[0];
        const h: number = head[1];
        if (w !== side || h !== side) {
          return null;
        }
        const body = new ArrayBuffer(w * h * 4);
        await fileIo.read(f.fd, body, { offset: 8 });
        const opts: image.InitializationOptions = {
          size: { width: w, height: h },
          srcPixelFormat: image.PixelMapFormat.RGBA_8888,
          pixelFormat: image.PixelMapFormat.RGBA_8888,
          editable: true,
        };
        const map = image.createPixelMapSync(body, opts);
        // ARGB 字数组延迟到真正需要指纹/写盘时再生成，读盘路径零逐像素循环。
        return new PixelArt(map, null);
      } finally {
        fileIo.closeSync(f);
      }
    } catch (e) {
      return null;
    }
  }

  /** 启动时把最近用过的磁盘封面预载进内存，首次进入列表就能同步命中。 */
  async warmRecentCovers(maxFiles: number): Promise<void> {
    const dir: string = this.coverDir();
    if (dir === '' || maxFiles <= 0) {
      return;
    }
    let names: string[] = [];
    try {
      names = fileIo.listFileSync(dir);
    } catch (e) {
      return;
    }
    const files: string[] = [];
    for (let i = 0; i < names.length; i++) {
      if (names[i].endsWith('.rgba')) {
        files.push(names[i]);
      }
    }
    files.sort((a: string, b: string): number => {
      let ma: number = 0;
      let mb: number = 0;
      try {
        ma = fileIo.statSync(`${dir}/${a}`).mtime;
      } catch (e) {
        ma = 0;
      }
      try {
        mb = fileIo.statSync(`${dir}/${b}`).mtime;
      } catch (e) {
        mb = 0;
      }
      return mb - ma;
    });
    const n: number = Math.min(files.length, maxFiles);
    let loaded: number = 0;
    for (let i = 0; i < n; i++) {
      const name: string = files[i];
      const base: string = name.substring(0, name.length - 5);
      const sep: number = base.indexOf('_');
      if (sep <= 0) {
        continue;
      }
      const track: number = Number(base.substring(0, sep));
      const side: number = Number(base.substring(sep + 1));
      if (!(track >= 0) || !(side > 0)) {
        continue;
      }
      const key: string = `${track}:${side}`;
      if (this.covers.get(key) !== undefined) {
        continue;
      }
      const art: ArtImage | null = await this.readCoverCache(key, side);
      if (art !== null) {
        this.covers.put(key, art);
        loaded++;
      }
    }
    hilog.info(DOMAIN, TAG, 'warm recent covers: loaded=%{public}d scanned=%{public}d', loaded, n);
  }

  /** `dropCoverCache`: forget every cached cover, on disk and in memory. */
  private dropCoverCache(): void {
    const dir: string = this.coverDir();
    if (dir === '') {
      return;
    }
    try {
      const names: string[] = fileIo.listFileSync(dir);
      for (let i = 0; i < names.length; i++) {
        fileIo.unlinkSync(`${dir}/${names[i]}`);
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'cover cache drop failed: %{public}s', JSON.stringify(e));
    }
  }

  /** `writeCoverCache`: keep a decoded cover for the next process. */  private writeCoverCache(key: string, art: ArtImage): void {
    if (this.cacheDir === '' || art.width > COVER_CACHE_SIDE) {
      return;
    }
    const path: string = this.coverFile(key);
    if (path === '/') {
      return;
    }
    const w: number = art.width;
    const h: number = art.height;
    const buf = new ArrayBuffer(8 + w * h * 4);
    new Int32Array(buf, 0, 2).set([w, h]);
    if (art instanceof PixelArt) {
      // 原生读回 RGBA，直接落盘，不做 JS 像素转换。
      new Uint8Array(buf, 8).set(new Uint8Array(art.rgbaBytes()));
    } else {
      const argb = art.pixels();
      const rgba = new Uint8Array(buf, 8);
      for (let i = 0; i < w * h; i++) {
        const v = argb[i];
        rgba[i * 4] = (v >>> 16) & 0xFF;
        rgba[i * 4 + 1] = (v >>> 8) & 0xFF;
        rgba[i * 4 + 2] = v & 0xFF;
        rgba[i * 4 + 3] = (v >>> 24) & 0xFF;
      }
    }
    fileIo.open(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC)
      .then((f: fileIo.File) => {
        fileIo.write(f.fd, buf).then(() => {
          fileIo.closeSync(f);
        }).catch(() => {
          fileIo.closeSync(f);
        });
      })
      .catch(() => {});
  }

  private find(id: number): SongRec | null {
    for (let i = 0; i < this.idx.songs.length; i++) {
      if (this.idx.songs[i].id === id) {
        return this.idx.songs[i];
      }
    }
    return null;
  }

  /**
   * `song`: one imported record by id.
   *
   * The transport needs the URI and the duration of the track it is asked to
   * play, and neither is reachable through `LibraryView` — `trackInfo` answers
   * the URI but not the duration, and `artRef` answers neither.
   */
  song(id: number): SongRec | null {
    return this.find(id);
  }

  /**
   * `importUris`: the whole import, in one call.
   *
   * Persists read access first, then reads each tag, then writes the index once.
   * Files already indexed are skipped, so importing the same folder twice does
   * not duplicate rows.
   */
  async importUris(uris: string[]): Promise<number> {
    const fresh: string[] = [];
    for (let i = 0; i < uris.length; i++) {
      if (!this.has(uris[i])) {
        fresh.push(uris[i]);
      }
    }
    if (fresh.length === 0) {
      return 0;
    }
    await persistRead(fresh);
    let added: number = 0;
    for (let i = 0; i < fresh.length; i++) {
      const tag: TagInfo | null = await readTags(fresh[i]);
      this.addSong(fresh[i], tag);
      added++;
    }
    this.rebuildAlbums();
    this.bump();
    this.store.save();
    hilog.info(DOMAIN, TAG, 'imported %{public}d, library now %{public}d',
      added, this.idx.songs.length);
    return added;
  }

  /**
   * `importPlaylist` (M21-2): read a .m3u/.m3u8, import any referenced audio
   * that is not in the library yet (when the file is reachable), match entries
   * to song ids in playlist order, and create a user playlist.
   */
  async importPlaylist(path: string): Promise<PlaylistImportResult> {
    const out = new PlaylistImportResult();
    out.path = path;
    try {
      const text = fileIo.readTextSync(path);
      const list = parseM3u(text, path);
      out.name = list.name;
      out.total = list.entries.length;
      // Import referenced files that are reachable but not indexed yet.
      const missing: string[] = [];
      for (let i = 0; i < list.entries.length; i++) {
        const p = list.entries[i].path;
        if (this.findSongByPath(p) !== null) {
          continue;
        }
        try {
          if (fileIo.accessSync(p)) {
            missing.push(p);
          }
        } catch (e) {
          // not reachable: skip
        }
      }
      if (missing.length > 0) {
        await this.importUris(missing);
      }
      const ids: number[] = [];
      for (let i = 0; i < list.entries.length; i++) {
        const s = this.findSongByPath(list.entries[i].path);
        if (s !== null && ids.indexOf(s.id) < 0) {
          ids.push(s.id);
        }
      }
      out.matched = ids.length;
      if (ids.length === 0) {
        return out;
      }
      let name = list.name.length > 0 ? list.name : playlistBaseName(path);
      let n = 2;
      while (this.playlistNameTaken(name)) {
        name = `${list.name.length > 0 ? list.name : playlistBaseName(path)} (${n})`;
        n++;
      }
      const id = this.createPlaylist(name, ids);
      if (id !== null) {
        out.playlistId = id;
        out.name = name;
      }
      hilog.info(DOMAIN, TAG, 'playlist imported: %{public}s total=%{public}d matched=%{public}d',
        out.name, out.total, out.matched);
    } catch (e) {
      out.error = JSON.stringify(e);
      hilog.warn(DOMAIN, TAG, 'playlist import failed: %{public}s', out.error);
    }
    return out;
  }

  private findSongByPath(path: string): SongRec | null {
    const want = normalizeFsPath(path);
    for (let i = 0; i < this.idx.songs.length; i++) {
      if (normalizeFsPath(this.idx.songs[i].uri) === want) {
        return this.idx.songs[i];
      }
    }
    const base = want.substring(want.lastIndexOf('/') + 1).toLowerCase();
    if (base.length > 0) {
      for (let i = 0; i < this.idx.songs.length; i++) {
        const u = normalizeFsPath(this.idx.songs[i].uri);
        const b = u.substring(u.lastIndexOf('/') + 1).toLowerCase();
        if (b === base) {
          return this.idx.songs[i];
        }
      }
    }
    return null;
  }

  /**
   * `rebuild`: throw the index away and build it again from the files it named.
   *
   * The Android original clears its provider's tables and scans the granted
   * trees. A picked folder cannot be walked here (see the header), but the files
   * the index named still hold their persisted grants, so they are re-imported —
   * which re-reads every tag and drops the ones that are gone. Pins ride in the
   * same document and are kept: a pin names a row by an id derived from the URI,
   * so a re-imported file keeps its pins.
   */
  async rebuild(): Promise<number> {
    const uris: string[] = this.uris();
    this.idx.songs = [];
    this.idx.albums = [];
    this.bump();
    this.scanCell.set(new ScanProgress(true, 0, false));
    const added: number = uris.length === 0 ? 0 : await this.importUris(uris);
    this.scanCell.set(new ScanProgress(false, added, false));
    this.bump();
    this.store.save();
    hilog.info(DOMAIN, TAG, 'rebuild: %{public}d songs from %{public}d files',
      added, uris.length);
    return added;
  }

  /** `addSong`: append one record. Tags may be null (unreadable file). */
  private addSong(uri: string, tag: TagInfo | null): void {
    const id: number = idOf(uri);
    let title: string = baseName(uri);
    let artist: string = '';
    let album: string = '';
    let albumArtist: string = '';
    let durationMs: number = 0;
    let genre: string = '';
    if (tag !== null) {
      if (tag.title.length > 0) {
        title = tag.title;
      }
      artist = tag.artist;
      album = tag.album;
      albumArtist = tag.albumArtist.length > 0 ? tag.albumArtist : tag.artist;
      durationMs = tag.durationMs;
      genre = tag.genre;
    }
    const rec: SongRec = {
      id, uri, title, artist, album, albumArtist, durationMs, genre,
      addedMs: Date.now(),
      folder: folderOf(uri),
    };
    this.idx.songs.push(rec);
  }

  /** `rebuildAlbums`: regroup every song by album name plus album artist. */
  private rebuildAlbums(): void {
    const liveIds: number[] = this.idx.songs.map((s: SongRec): number => s.id);
    this.idx.favorites = this.idx.favorites.filter((id: number): boolean => liveIds.indexOf(id) >= 0);
    for (let i = 0; i < this.idx.playlists.length; i++) {
      this.idx.playlists[i].tracks = this.idx.playlists[i].tracks
        .filter((id: number): boolean => liveIds.indexOf(id) >= 0);
    }
    const albums: AlbumRec[] = [];
    for (let i = 0; i < this.idx.songs.length; i++) {
      const s: SongRec = this.idx.songs[i];
      if (s.album.length === 0) {
        continue;
      }
      const key: number = albumId(s.album, s.albumArtist);
      let at: number = -1;
      for (let j = 0; j < albums.length; j++) {
        if (albums[j].id === key) {
          at = j;
          break;
        }
      }
      if (at < 0) {
        const rec: AlbumRec = {
          id: key, name: s.album,
          artist: s.albumArtist.length > 0 ? s.albumArtist : s.artist,
          songIds: [s.id],
        };
        albums.push(rec);
      } else {
        albums[at].songIds.push(s.id);
      }
    }
    this.idx.albums = albums;
  }

  private bump(): void {
    this.ver = this.ver + 1;
    this.covers.clear();
    this.noArt.clear();
    this.masters.clear();
    // The disk cache goes with the memory one: a re-read tag can change the
    // art behind a track id, and a stale cover would outlive the process.
    this.dropCoverCache();
    this.gen.set(this.ver);
    this.artCell.set(this.ver);
    this.rootsCell.set(this.rootsOf());
    this.stateCell.set(new LibraryState(Card.Present, this.idx.songs.length === 0));
  }

  /** `addRoot`: kept for interface fidelity; now means "add one audio URI". */
  addRoot(treeUri: string): void {
    if (this.has(treeUri)) {
      return;
    }
    this.addSong(treeUri, null);
    this.rebuildAlbums();
    this.bump();
    this.store.save();
  }

  /**
   * `removeRoot`: drop a folder, every song imported from it, and their grants.
   *
   * A song belongs to the folder when the folder URI is the directory part of
   * the song URI, which is exactly how `rootsOf` builds the folder list.
   */
  removeRoot(treeUri: string): void {
    const kept: SongRec[] = [];
    const grants: string[] = [];
    for (let i = 0; i < this.idx.songs.length; i++) {
      const s: SongRec = this.idx.songs[i];
      if (parentOf(s.uri) === treeUri) {
        grants.push(s.uri);
      } else {
        kept.push(s);
      }
    }
    this.idx.songs = kept;
    this.rebuildAlbums();
    this.bump();
    this.store.save();
    dropRead(grants);
    hilog.info(DOMAIN, TAG, 'folder removed: %{public}s (%{public}d files), library now %{public}d',
      treeUri, grants.length, this.idx.songs.length);
  }

  /** `rescan`: the interface's fire-and-forget form of `rescanAll`. */
  rescan(): void {
    this.rescanAll();
  }

  /**
   * `rescanAll`: re-read every file's tags, and drop the files that are gone.
   *
   * This is the settings page's `rescan library`. A file whose grant expired or
   * that the user deleted no longer opens, so it leaves the index instead of
   * staying as a row that cannot play.
   */
  async rescanAll(): Promise<number> {
    this.scanCell.set(new ScanProgress(true, this.idx.songs.length, false));
    const kept: SongRec[] = [];
    let notRead: number = 0;
    for (let i = 0; i < this.idx.songs.length; i++) {
      const s: SongRec = this.idx.songs[i];
      const tag: TagInfo | null = await readTags(s.uri);
      if (tag === null) {
        notRead++;
        continue;
      }
      if (tag.title.length > 0) {
        s.title = tag.title;
      }
      s.artist = tag.artist;
      s.album = tag.album;
      s.albumArtist = tag.albumArtist.length > 0 ? tag.albumArtist : tag.artist;
      s.durationMs = tag.durationMs;
      s.genre = tag.genre;
      kept.push(s);
    }
    this.idx.songs = kept;
    this.scanCell.set(new ScanProgress(false, kept.length, false, notRead));
    this.rebuildAlbums();
    this.bump();
    this.store.save();
    hilog.info(DOMAIN, TAG, 'rescan: %{public}d readable, %{public}d dropped',
      kept.length, notRead);
    return kept.length;
  }
}
