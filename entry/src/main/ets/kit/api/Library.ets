// Ported 1:1 from kit/api/.../Library.kt, Favorites.kt, Playlists.kt,
// Quickplay.kt, Lyrics.kt, Settings.kt, PlayModes.kt, Scrobbling.kt, Eq.kt and
// Player.kt (GPL-3.0-or-later).
//
// The whole API surface the screens talk to: the library's rows and listings,
// the player's commands, favourites, playlists, quickplay, lyrics, settings,
// play modes, scrobbling and the equaliser.
//
// Fidelity notes.
//   * Kotlin's sealed interfaces with `data object`/`data class` variants become
//     a class with a `kind` tag plus the payload fields, the same shape used
//     throughout this port (see `EngineEvent`, `NpFeed`). `equals`/`toString`
//     compare the tag and the fields the variant carries.
//   * `StateFlow<T>` becomes a `Flow<T>` interface here: `get()` reads the
//     current value and `watch()` registers a listener, which is all the
//     screens ever do with it (`collect`, `.value`, `first { }`).
//   * `suspend fun` becomes an ordinary call — the port has no coroutines, and
//     every implementation in the app is synchronous.
//   * Exceptions (`Expired`, `Stale`, `Busy`, `Refused`, `NoCard`, `NoSpace`,
//     `Disconnected`) become `Error` subclasses whose `name` is the Kotlin class
//     name, so a `catch` can discriminate on `e.name` exactly as the original
//     discriminates on the type.

import { Anchor, PlayerState, Repeat } from '../np/Track';
import { EngineEvent } from '../play/Engine';
import { EqAnswer, EqFilter, EqPart, EqView, Outputs, Root, Sound } from './Engine';

// ---------------------------------------------------------------- flows

/**
 * The slice of `StateFlow` the screens use. `get` is `.value`; `watch` is a
 * `collect` that only ever cares about the newest value, and returns an
 * unsubscribe thunk, as a `Job` would.
 */
export interface Flow<T> {
  get(): T;

  watch(fn: (v: T) => void): () => void;
}

/** A `Flow` that can also be written, as `MutableStateFlow` is. */
export interface MutableFlow<T> extends Flow<T> {
  set(v: T): void;
}

/** A plain `MutableStateFlow`: the value, plus the listeners. */
export class StateCell<T> implements MutableFlow<T> {
  private value: T;
  private readonly listeners: ((v: T) => void)[] = [];

  constructor(initial: T) {
    this.value = initial;
  }

  get(): T {
    return this.value;
  }

  set(v: T): void {
    this.value = v;
    const ls = this.listeners.slice();
    for (let i = 0; i < ls.length; i++) {
      ls[i](v);
    }
  }

  watch(fn: (v: T) => void): () => void {
    this.listeners.push(fn);
    return (): void => {
      const i = this.listeners.indexOf(fn);
      if (i >= 0) {
        this.listeners.splice(i, 1);
      }
    };
  }
}

/** A `Flow` that never changes, for the interface defaults. */
export class FixedFlow<T> implements Flow<T> {
  private readonly value: T;

  constructor(value: T) {
    this.value = value;
  }

  get(): T {
    return this.value;
  }

  watch(fn: (v: T) => void): () => void {
    fn(this.value);
    return (): void => {};
  }
}

// ---------------------------------------------------------------- errors

/** `Expired`: the generation a view was opened on is gone; reopen and retry. */
export class Expired extends Error {
  readonly generation: number;

  constructor(generation: number) {
    super(`generation ${generation} expired`);
    this.name = 'Expired';
    this.generation = generation;
  }
}

/** `Stale`: a write carried a revision that is no longer current. */
export class Stale extends Error {
  readonly revision: number;

  constructor(revision: number) {
    super(`revision ${revision} stale`);
    this.name = 'Stale';
    this.revision = revision;
  }
}

/** `Disconnected`: the player went away mid-command. */
export class Disconnected extends Error {
  constructor() {
    super('player disconnected');
    this.name = 'Disconnected';
  }
}

/** `Busy`. */
export class Busy extends Error {
  constructor(text: string = '') {
    super(text.length === 0 ? 'busy' : text);
    this.name = 'Busy';
  }
}

/** `Refused`. */
export class Refused extends Error {
  constructor(text: string = '') {
    super(text.length === 0 ? 'refused' : text);
    this.name = 'Refused';
  }
}

/** `NoCard`. */
export class NoCard extends Error {
  constructor() {
    super('card not available');
    this.name = 'NoCard';
  }
}

/** `NoSpace`. */
export class NoSpace extends Error {
  constructor() {
    super('no space');
    this.name = 'NoSpace';
  }
}

// ---------------------------------------------------------------- library rows

/** `Kind`: what a row points at. */
export enum Kind { Artist, Album, Song, Genre, Folder, Playlist, Service }

/** `Card`: the storage card's state. */
export enum Card { Present, Out, Error, Held }

/** `ArtRef`: how to find a row's cover. Tag plus the fields the variant holds. */
export class ArtRef {
  static readonly EMBEDDED: number = 0;
  static readonly COVER: number = 1;
  static readonly TRACK: number = 2;

  readonly kind: number;
  readonly track: number;
  /** Embedded: the byte offset. Cover: unused. Track: the stamp. */
  readonly a: number;
  /** Cover: the file name. */
  readonly b: string;
  /** Embedded: the byte length. */
  readonly len: number;

  constructor(kind: number, track: number, a: number = 0, b: string = '', len: number = 0) {
    this.kind = kind;
    this.track = track;
    this.a = a;
    this.b = b;
    this.len = len;
  }

  static embedded(track: number, offset: number, length: number): ArtRef {
    return new ArtRef(ArtRef.EMBEDDED, track, offset, '', length);
  }

  static cover(track: number, name: string): ArtRef {
    return new ArtRef(ArtRef.COVER, track, 0, name);
  }

  static ofTrack(track: number, stamp: number = 0): ArtRef {
    return new ArtRef(ArtRef.TRACK, track, stamp);
  }

  equals(o: ArtRef | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    return this.kind === o.kind && this.track === o.track && this.a === o.a
      && this.b === o.b && this.len === o.len;
  }

  toString(): string {
    if (this.kind === ArtRef.EMBEDDED) {
      return `Embedded(track=${this.track}, offset=${this.a}, length=${this.len})`;
    }
    if (this.kind === ArtRef.COVER) {
      return `Cover(track=${this.track}, name=${this.b})`;
    }
    return `Track(track=${this.track}, stamp=${this.a})`;
  }
}

/** `Row`: one line of a listing. */
export class Row {
  readonly id: number;
  readonly kind: Kind;
  readonly title: string;
  readonly sub: string;
  readonly art: ArtRef | null;
  readonly no: number | null;
  readonly durationMs: number | null;
  readonly year: number | null;
  readonly album: string | null;
  readonly count: number | null;
  readonly count2: number | null;
  readonly writable: boolean;

  constructor(id: number, kind: Kind, title: string, sub: string, art: ArtRef | null,
    no: number | null = null, durationMs: number | null = null, year: number | null = null,
    album: string | null = null, count: number | null = null, count2: number | null = null,
    writable: boolean = false) {
    this.id = id;
    this.kind = kind;
    this.title = title;
    this.sub = sub;
    this.art = art;
    this.no = no;
    this.durationMs = durationMs;
    this.year = year;
    this.album = album;
    this.count = count;
    this.count2 = count2;
    this.writable = writable;
  }

  equals(o: Row | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    return this.id === o.id && this.kind === o.kind && this.title === o.title
      && this.sub === o.sub && this.art === o.art && this.no === o.no
      && this.durationMs === o.durationMs && this.year === o.year
      && this.album === o.album && this.count === o.count && this.count2 === o.count2
      && this.writable === o.writable;
  }
}

/** `Page`: one window of a listing. */
export class Page {
  readonly generation: number;
  readonly offset: number;
  readonly total: number;
  readonly rows: Row[];
  readonly revision: number;

  constructor(generation: number, offset: number, total: number, rows: Row[],
    revision: number = 0) {
    this.generation = generation;
    this.offset = offset;
    this.total = total;
    this.rows = rows;
    this.revision = revision;
  }
}

/** `Listing`: what a page is a window onto. Tag plus the variant's fields. */
let _libraryView: LibraryView | null = null;

export function setLibraryView(v: LibraryView): void {
  _libraryView = v;
}

/** `libraryView()`: the installed read path, or null before one is set. */
export function libraryView(): LibraryView | null {
  return _libraryView;
}

export class Listing {
  static readonly ARTISTS: number = 0;
  static readonly ALBUMS: number = 1;
  static readonly SONGS: number = 2;
  static readonly GENRES: number = 3;
  static readonly PLAYLISTS: number = 4;
  static readonly ARTIST_ALBUMS: number = 5;
  static readonly ARTIST_TRACKS: number = 6;
  static readonly ALBUM_TRACKS: number = 7;
  static readonly GENRE_ALBUMS: number = 8;
  static readonly GENRE_TRACKS: number = 9;
  static readonly PLAYLIST_TRACKS: number = 10;
  static readonly FOLDER: number = 11;
  static readonly FOLDER_TRACKS: number = 12;
  static readonly SEARCH: number = 13;
  static readonly FAVORITES: number = 14;
  static readonly PINS: number = 15;
  static readonly HISTORY: number = 16;
  static readonly NEW_ALBUMS: number = 17;
  static readonly QUEUE: number = 18;

  readonly kind: number;
  /** ArtistAlbums/ArtistTracks: the artist; AlbumTracks: the album; … */
  readonly id: number;
  /** Folder: the folder id (0 is the root). */
  readonly folder: number;
  readonly query: string;
  /** Search: the kind filter, or -1 for all. */
  readonly of: number;

  constructor(kind: number, id: number = 0, folder: number = 0, query: string = '',
    of: number = -1) {
    this.kind = kind;
    this.id = id;
    this.folder = folder;
    this.query = query;
    this.of = of;
  }

  static artists(): Listing {
    return new Listing(Listing.ARTISTS);
  }

  static albums(): Listing {
    return new Listing(Listing.ALBUMS);
  }

  static songs(): Listing {
    return new Listing(Listing.SONGS);
  }

  static genres(): Listing {
    return new Listing(Listing.GENRES);
  }

  static playlists(): Listing {
    return new Listing(Listing.PLAYLISTS);
  }

  static artistAlbums(artist: number): Listing {
    return new Listing(Listing.ARTIST_ALBUMS, artist);
  }

  static artistTracks(artist: number): Listing {
    return new Listing(Listing.ARTIST_TRACKS, artist);
  }

  static albumTracks(album: number): Listing {
    return new Listing(Listing.ALBUM_TRACKS, album);
  }

  static genreAlbums(genre: number): Listing {
    return new Listing(Listing.GENRE_ALBUMS, genre);
  }

  static genreTracks(genre: number): Listing {
    return new Listing(Listing.GENRE_TRACKS, genre);
  }

  static playlistTracks(playlist: number): Listing {
    return new Listing(Listing.PLAYLIST_TRACKS, playlist);
  }

  static folder(folder: number = 0): Listing {
    return new Listing(Listing.FOLDER, 0, folder);
  }

  static folderTracks(folder: number): Listing {
    return new Listing(Listing.FOLDER_TRACKS, 0, folder);
  }

  static search(query: string, kind: Kind | null = null): Listing {
    return new Listing(Listing.SEARCH, 0, 0, query, kind === null ? -1 : kind);
  }

  static favorites(): Listing {
    return new Listing(Listing.FAVORITES);
  }

  static pins(): Listing {
    return new Listing(Listing.PINS);
  }

  static history(): Listing {
    return new Listing(Listing.HISTORY);
  }

  static newAlbums(): Listing {
    return new Listing(Listing.NEW_ALBUMS);
  }

  static queue(): Listing {
    return new Listing(Listing.QUEUE);
  }

  equals(o: Listing | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    return this.kind === o.kind && this.id === o.id && this.folder === o.folder
      && this.query === o.query && this.of === o.of;
  }

  /** Stable key, so a model can be keyed by listing the way Kotlin keys a map. */
  key(): string {
    return `${this.kind}:${this.id}:${this.folder}:${this.of}:${this.query}`;
  }
}

/** `TrackSet`: the tracks a command acts on, named or read from a listing. */
export class TrackSet {
  static readonly IDS: number = 0;
  static readonly LISTED: number = 1;

  readonly kind: number;
  readonly ids: number[];
  readonly listing: Listing | null;
  readonly generation: number;

  constructor(kind: number, ids: number[] = [], listing: Listing | null = null,
    generation: number = 0) {
    this.kind = kind;
    this.ids = ids;
    this.listing = listing;
    this.generation = generation;
  }

  static ofIds(ids: number[]): TrackSet {
    return new TrackSet(TrackSet.IDS, ids);
  }

  static listed(listing: Listing, generation: number): TrackSet {
    return new TrackSet(TrackSet.LISTED, [], listing, generation);
  }
}

/** `TrackInfo`: the file's path and its tag lines. */
export class TrackInfo {
  readonly path: string;
  readonly lines: string[];

  constructor(path: string, lines: string[]) {
    this.path = path;
    this.lines = lines;
  }
}

/** `TrackIds`: the artist/album/genre/folder ids a track belongs to. */
export class TrackIds {
  readonly artists: number[];
  readonly album: number | null;
  readonly genre: number | null;
  readonly folders: number[];

  constructor(artists: number[], album: number | null, genre: number | null,
    folders: number[]) {
    this.artists = artists;
    this.album = album;
    this.genre = genre;
    this.folders = folders;
  }
}

/** `ScanProgress`. */
export class ScanProgress {
  readonly running: boolean;
  readonly found: number;
  readonly failed: boolean;
  readonly notRead: number;
  readonly asked: number;
  readonly done: number;
  readonly good: boolean;
  readonly fails: number;

  constructor(running: boolean, found: number, failed: boolean, notRead: number = 0,
    asked: number = 0, done: number = 0, good: boolean = true, fails: number = 0) {
    this.running = running;
    this.found = found;
    this.failed = failed;
    this.notRead = notRead;
    this.asked = asked;
    this.done = done;
    this.good = good;
    this.fails = fails;
  }
}

/** `LibraryState`. */
export class LibraryState {
  readonly card: Card;
  readonly first: boolean;

  constructor(card: Card = Card.Present, first: boolean = false) {
    this.card = card;
    this.first = first;
  }

  equals(o: LibraryState | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    return this.card === o.card && this.first === o.first;
  }
}

/** `LibraryCaps`: which listings this library can answer. */
export class LibraryCaps {
  readonly genreAlbums: boolean;
  readonly folderTracks: boolean;
  readonly trackSetIds: boolean;
  /** The listing tags that are not indexed, so `indexOf` must not be asked. */
  readonly unindexed: number[];

  constructor(genreAlbums: boolean = true, folderTracks: boolean = true,
    trackSetIds: boolean = true, unindexed: number[] = []) {
    this.genreAlbums = genreAlbums;
    this.folderTracks = folderTracks;
    this.trackSetIds = trackSetIds;
    this.unindexed = unindexed;
  }

  /** `indexOf(listing)`: is this listing indexed? */
  indexOf(listing: Listing): boolean {
    return this.unindexed.indexOf(listing.kind) < 0;
  }
}

/** `LibraryView`: a read pinned to one generation. */
export interface LibraryView {
  generation(): number;

  page(listing: Listing, offset: number, count: number): Page;

  sections(listing: Listing): Uint8Array;

  jump(listing: Listing, letter: number, count: number): Page | null;

  indexOf(listing: Listing, kind: Kind, id: number): number | null;

  trackInfo(track: number): TrackInfo | null;

  trackIds(track: number): TrackIds | null;

  pinned(kind: Kind, id: number): boolean;

  artRef(track: number): ArtRef | null;

  art(ref: ArtRef, maxSide: number): Uint8Array | null;
}

/** `Library`. */
export interface Library {
  generation(): Flow<number>;

  roots(): Flow<Root[]>;

  scan(): Flow<ScanProgress>;

  caps(): LibraryCaps;

  state(): Flow<LibraryState>;

  artRevision(): Flow<number>;

  view(): LibraryView;

  viewAt(generation: number): LibraryView;

  addRoot(treeUri: string): void;

  removeRoot(treeUri: string): void;

  rescan(): void;
}

// ---------------------------------------------------------------- player

/** `PlayerCaps`. */
export class PlayerCaps {
  readonly sleep: boolean;
  readonly endArm: boolean;
  readonly speeds: number[];

  constructor(sleep: boolean = false, endArm: boolean = false, speeds: number[] = []) {
    this.sleep = sleep;
    this.endArm = endArm;
    this.speeds = speeds;
  }
}

/** `PlayRequest`: the id a deferred play was given, and the track it will play. */
export class PlayRequest {
  readonly id: number;
  readonly track: number;

  constructor(id: number, track: number) {
    this.id = id;
    this.track = track;
  }
}

/**
 * `Player`.
 *
 * The optional commands have the same defaults as the interface's own: they
 * throw `Refused` where Kotlin throws `UnsupportedOperationException`, and
 * `request`/`commit`/`veto` answer as the defaults do. An implementation that
 * supports them overrides them.
 */
export interface Player {
  state(): Flow<PlayerState>;

  events(): Flow<EngineEvent>;

  caps(): PlayerCaps;

  play(ids: number[], index: number, posMs: number): void;

  playListing(listing: Listing, generation: number, index: number, posMs: number,
    shuffle: boolean): void;

  toggle(): void;

  pause(): void;

  resume(): void;

  next(): void;

  prev(): void;

  seek(ms: number): void;

  stop(): void;

  enqueue(ids: number[]): number;

  enqueueListing(listing: Listing, generation: number): number;

  playNext(ids: number[]): number;

  playNextListing(listing: Listing, generation: number): number;

  move(from: number, to: number, revision: number): void;

  remove(index: number, revision: number): void;

  playAt(index: number, revision: number): void;

  playNextAt(slot: number, revision: number): void;

  clear(): void;

  shuffle(on: boolean): void;

  repeat(mode: Repeat): void;

  skip(ms: number): void;

  speed(pct: number): void;

  sleep(minutes: number): void;

  endOfTrack(): void;

  playService(id: number): void;

  request(tracks: TrackSet, index: number, shuffle: boolean): PlayRequest | null;

  commit(request: number): boolean;

  veto(request: number): void;
}

// ---------------------------------------------------------------- favourites

/** `Favorites`. */
export interface Favorites {
  revision(): Flow<number>;

  has(track: number): boolean;

  toggle(track: number): boolean;

  add(tracks: TrackSet): number;

  remove(index: number, revision: number): void;

  move(from: number, to: number, revision: number): void;
}

// ---------------------------------------------------------------- playlists

/** `Renamed`: why a rename did or did not happen. */
export enum Renamed { Done, NameTaken, NameNotAllowed, Gone }

/** `Playlists`. */
export interface Playlists {
  revision(): Flow<number>;

  renames(): boolean;

  create(tracks: TrackSet): number | null;

  add(id: number, tracks: TrackSet): void;

  remove(id: number, index: number, revision: number): void;

  move(id: number, from: number, to: number, revision: number): void;

  delete(id: number): void;

  rename(id: number, name: string): Renamed;
}

// ---------------------------------------------------------------- quickplay

/** `Quickplay`: the pins and the recently played. */
export interface Quickplay {
  revision(): Flow<number>;

  available(): Flow<boolean>;

  pin(kind: Kind, id: number): void;

  unpin(kind: Kind, id: number): void;
}

// ---------------------------------------------------------------- lyrics

/** `LyricCopy`: a lyric text plus the offset it was copied at. */
export class LyricCopy {
  readonly text: string;
  readonly carriedMs: number | null;

  constructor(text: string, carriedMs: number | null) {
    this.text = text;
    this.carriedMs = carriedMs;
  }
}

/** `Lyrics`. */
export interface Lyrics {
  fetch(): Flow<boolean>;

  revision(): Flow<number>;

  lyrics(track: number): string | null;

  copy(track: number): LyricCopy | null;

  offsetMs(track: number): number;

  setOffset(track: number, ms: number): void;

  setFetch(on: boolean): void;
}

// ---------------------------------------------------------------- settings

/** `Settings`. */
export interface Settings {
  sound(): Flow<Sound>;

  outputs(): Flow<Outputs>;

  update(sound: Sound): void;

  setVolume(volume: number): void;

  setVolumePercent(pct: number): void;

  stepVolume(detents: number): void;

  setDop(on: boolean): void;
}


// ---------------------------------------------------------------- play modes

/** `PlayThrough`: how far playback walks when a track ends. */
export enum PlayThrough { Off, Folders, Albums, Playlist, Library }

/** `ResumeMode`. */
export enum ResumeMode { Off, Track, Position }

/** `PlayPrefs`. */
export class PlayPrefs {
  readonly through: PlayThrough;
  readonly list: Listing | null;
  readonly resume: ResumeMode;

  constructor(through: PlayThrough = PlayThrough.Off, list: Listing | null = null,
    resume: ResumeMode = ResumeMode.Position) {
    this.through = through;
    this.list = list;
    this.resume = resume;
  }
}

/** `PlayModes`. */
export interface PlayModes {
  prefs(): Flow<PlayPrefs>;

  set(prefs: PlayPrefs): void;
}

// ---------------------------------------------------------------- scrobbling

/** `ScrobbleService`. */
export enum ScrobbleService { LastFm, ListenBrainz }

/** `ScrobbleView`. */
export class ScrobbleView {
  readonly lastFm: boolean;
  readonly lastFmUser: string;
  readonly listenBrainz: boolean;
  readonly listenBrainzUser: string;
  readonly queued: number;
  readonly lastFmNote: string;
  readonly listenBrainzNote: string;
  readonly signingIn: boolean;
  readonly appKey: boolean;

  constructor(lastFm: boolean = false, lastFmUser: string = '', listenBrainz: boolean = false,
    listenBrainzUser: string = '', queued: number = 0, lastFmNote: string = '',
    listenBrainzNote: string = '', signingIn: boolean = false, appKey: boolean = false) {
    this.lastFm = lastFm;
    this.lastFmUser = lastFmUser;
    this.listenBrainz = listenBrainz;
    this.listenBrainzUser = listenBrainzUser;
    this.queued = queued;
    this.lastFmNote = lastFmNote;
    this.listenBrainzNote = listenBrainzNote;
    this.signingIn = signingIn;
    this.appKey = appKey;
  }
}

/** `Scrobbling`. */
export interface Scrobbling {
  view(): Flow<ScrobbleView>;

  enable(service: ScrobbleService, on: boolean): void;

  lastFmStart(): string | null;

  lastFmFinish(): void;

  listenBrainzToken(token: string): boolean;

  signOut(service: ScrobbleService): void;
}

// ---------------------------------------------------------------- equaliser


/** `EqResult`: what an EQ command answered, plus the text a screen may show. */
export class EqResult {
  readonly answer: EqAnswer;
  readonly name: string | null;
  readonly log: string[];
  readonly text: string | null;

  constructor(answer: EqAnswer, name: string | null = null, log: string[] = [],
    text: string | null = null) {
    this.answer = answer;
    this.name = name;
    this.log = log;
    this.text = text;
  }
}

/** `Eq`. */
export interface Eq {
  view(): Flow<EqView>;

  on(on: boolean): EqResult;

  pick(key: string): EqResult;

  preamp(preamp10: number): EqResult;

  filter(index: number, part: EqPart, value: number): EqResult;

  add(filter: EqFilter): EqResult;

  remove(): EqResult;

  save(): EqResult;

  resetCustom(): EqResult;

  delete(key: string): EqResult;

  importPreset(name: string, text: string): EqResult;

  update(name: string): EqResult;

  exportPreset(key: string): EqResult;

  rename(key: string, name: string): EqResult;

  snapshot(): number;

  restore(snapshot: number): EqResult;
}
