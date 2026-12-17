// Store: the on-disk index of the audio the user imported by hand.
//
// HarmonyOS has no MediaStore equivalent for third-party apps (see
// migration_status.yaml M2 / R10), so the library is whatever the user picked
// with `picker.AudioViewPicker`. That picker hands back URIs and nothing else;
// every tag has to be read by the app and kept here, because re-reading 500
// files on every launch would cost seconds.
//
// The index is one JSON document in the sandbox. A write goes to a temporary
// sibling and is renamed over the original, so a crash mid-write can never
// leave a half-written index behind. `preferences` was rejected on purpose:
// its ValueType only accepts string / number / boolean / Array<T>, and the
// index is a nested record.
//
// Fidelity note: `id` is derived from the URI by FNV-1a. It has to be stable
// across launches, because favourites, queue entries and playlists all refer
// to songs by id; a re-hash on every launch would silently detach them.

import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Kind } from '../api/Library';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneStore';

/** One imported audio file. Mirrors the fields `AVMetadata` can supply. */
export interface SongRec {
  id: number;
  uri: string;
  title: string;
  artist: string;
  album: string;
  albumArtist: string;
  durationMs: number;
  genre: string;
  /** Import order, ms since epoch. The original sorts "added" by this. */
  addedMs: number;
  /** Display folder, taken from the URI's last path segment's parent. */
  folder: string;
}

/** One album, grouped from the songs that name it. */
export interface AlbumRec {
  id: number;
  name: string;
  artist: string;
  songIds: number[];
}

/** One user playlist, stored as stable track ids in order. */
export interface PlaylistRec {
  id: number;
  name: string;
  tracks: number[];
}

/**
 * `PinRec`: one quickplay pin — the item, by the kind and id its row carries.
 *
 * The original keeps pins in the provider's own table; here they ride in the
 * index document, so a pin survives a relaunch exactly as a database row would.
 */
export interface PinRec {
  kind: Kind;
  id: number;
}

/** The whole index, as it sits on disk. */
export interface LibraryIndex {
  version: number;
  songs: SongRec[];
  albums: AlbumRec[];
  /** Favorite track ids, in the order they were added. */
  favorites: number[];
  /** User playlists and their ordered track ids. */
  playlists: PlaylistRec[];
  /** The quickplay pins, in pin order. Absent in an index written before pins. */
  pins: PinRec[];
  /** Recently played track ids, newest first. Absent in older indexes. */
  history: number[];
}

/**
 * `idOf`: FNV-1a over the URI, folded to a positive Int32.
 *
 * Stable and cheap. Zero is reserved as "no id", so a hash of zero becomes one.
 */
export function idOf(uri: string): number {
  let h: number = 0x811C9DC5;
  for (let i = 0; i < uri.length; i++) {
    h = (h ^ uri.charCodeAt(i)) >>> 0;
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  const v: number = h & 0x7FFFFFFF;
  return v === 0 ? 1 : v;
}

/** An empty index. */
export function emptyIndex(): LibraryIndex {
  const idx: LibraryIndex = { version: 1, songs: [], albums: [], favorites: [], playlists: [], pins: [], history: [] };
  return idx;
}

/** `Store`: reads and writes the index in the app sandbox. */
export class Store {
  private readonly path: string;
  private readonly temp: string;
  private index: LibraryIndex = emptyIndex();

  constructor(ctx: common.Context) {
    this.path = `${ctx.filesDir}/library.json`;
    this.temp = `${ctx.filesDir}/library.json.tmp`;
  }

  /** The in-memory index. Mutate through `replace` / `save`, not directly. */
  get current(): LibraryIndex {
    return this.index;
  }

  /**
   * `load`: read the index from disk. A missing, empty or corrupt file yields
   * an empty index rather than an exception, so a fresh install behaves like an
   * empty library instead of a crash.
   */
  load(): LibraryIndex {
    try {
      if (!fileIo.accessSync(this.path)) {
        this.index = emptyIndex();
        return this.index;
      }
      const raw: string = fileIo.readTextSync(this.path);
      if (raw.length === 0) {
        this.index = emptyIndex();
        return this.index;
      }
      const parsed: LibraryIndex = JSON.parse(raw) as LibraryIndex;
      if (parsed === null || parsed.songs === undefined || parsed.albums === undefined) {
        hilog.warn(DOMAIN, TAG, 'index has an unexpected shape, starting empty');
        this.index = emptyIndex();
        return this.index;
      }
      // An index written before pins existed has no `pins` key. That is not a
      // corrupt document, it is a library with no pins.
      if (parsed.pins === undefined) {
        parsed.pins = [];
      }
      if (parsed.favorites === undefined) {
        parsed.favorites = [];
      }
      if (parsed.playlists === undefined) {
        parsed.playlists = [];
      }
      if (parsed.history === undefined) {
        parsed.history = [];
      }
      this.index = parsed;
      hilog.info(DOMAIN, TAG, 'index loaded: %{public}d songs, %{public}d albums, %{public}d pins',
        parsed.songs.length, parsed.albums.length, parsed.pins.length);
      return this.index;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'index read failed: %{public}s', JSON.stringify(e));
      this.index = emptyIndex();
      return this.index;
    }
  }

  /** `replace`: adopt a new index in memory. Callers `save` once, after a batch. */
  replace(next: LibraryIndex): void {
    this.index = next;
  }

  /**
   * `save`: write the current index atomically.
   *
   * The temporary file is written first, then renamed over the target. `rename`
   * is atomic on this filesystem, so the index on disk is always either the old
   * one or the new one.
   */
  save(): void {
    const text: string = JSON.stringify(this.index);
    try {
      const f: fileIo.File = fileIo.openSync(this.temp,
        fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, text);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(this.temp, this.path);
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'index write failed: %{public}s', JSON.stringify(e));
      // A failed write must not leave the temp file around to be mistaken for
      // the real one on the next launch.
      try {
        if (fileIo.accessSync(this.temp)) {
          fileIo.unlinkSync(this.temp);
        }
      } catch (ignored) {
        // Nothing to clean up.
      }
    }
  }
}
