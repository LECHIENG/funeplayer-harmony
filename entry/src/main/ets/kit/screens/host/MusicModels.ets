// Ported 1:1 from kit/screens/.../host/MusicModels.kt and MusicEntry.kt
// (GPL-3.0-or-later).
//
// The saved-state codec for the music page stack. Every value is a plain
// Object[] tree so the format is identical to the original's ArrayList<Any>
// tree: a saved stack can be written by either side and read by the other.
// The only platform seams in the original are `pageModels(make)` (which builds
// settings/eq/environment-specific page models) — that factory is passed in
// here as a callback rather than hardwired, so the codec stays pure.
//
// Fidelity notes.
//   * Kotlin's `Long` ids are JS numbers here, exact up to 2^53 (media library
//     ids are far smaller). `is Long` checks become Number.isInteger.
//   * Enum `name` round-trips through a name table; the enum's ordinal is
//     never serialized, so enum reordering on either side is harmless.
//   * `val (a, b, c) = v` destructuring becomes index reads; a missing slot is
//     undefined, which the `as?` checks turn into the same null the original
//     gets from getOrNull.

import { ArtRef, Kind, Listing, Row } from '../../api/Library';
import {
  Anchor, MusicPage, PageModel, PushFrom,
} from '../music/MusicPage';

const PUSH_ROW = 3;
const ANCHOR_INDEX = 3;
const MUSIC_STATE = 3;
const MUSIC_HEAD = 4;
const MUSIC = 'music';

/** `MusicEntry`: one saved stack frame. */
export class MusicEntry {
  readonly entry: number;
  readonly page: MusicPage;
  readonly from: PushFrom | null;
  readonly tile: boolean;
  readonly head: Row | null;

  constructor(entry: number, page: MusicPage, from: PushFrom | null = null,
    tile: boolean = false, head: Row | null = null) {
    this.entry = entry;
    this.page = page;
    this.from = from;
    this.tile = tile;
    this.head = head;
  }
}

/** `SavedMusic`: the decoded form of a saved stack. */
export class SavedMusic {
  readonly entry: MusicEntry;
  readonly pivot: number;
  readonly anchor: Anchor | null;
  readonly state: Object[] | null;

  constructor(entry: MusicEntry, pivot: number, anchor: Anchor | null, state: Object[] | null) {
    this.entry = entry;
    this.pivot = pivot;
    this.anchor = anchor;
    this.state = state;
  }
}

/** The kind name table, matching `Kind.entries` in the original. */
const KIND_NAMES: string[] = ['Artist', 'Album', 'Song', 'Genre', 'Folder', 'Playlist', 'Service'];

function kindName(k: Kind): string {
  return KIND_NAMES[k] ?? '';
}

function kindOf(name: Object | undefined): Kind | null {
  if (typeof name !== 'string') {
    return null;
  }
  const i = KIND_NAMES.indexOf(name as string);
  return i < 0 ? null : i as Kind;
}

function isInt(v: Object | undefined): boolean {
  return typeof v === 'number' && Number.isInteger(v as number);
}

function isBool(v: Object | undefined): boolean {
  return typeof v === 'boolean';
}

function isStr(v: Object | undefined): boolean {
  return typeof v === 'string';
}

function isList(v: Object | undefined): boolean {
  return Array.isArray(v);
}

function at(v: Object[], i: number): Object | undefined {
  return i < v.length ? v[i] : undefined;
}

// ------------------------------------------------------------- listing

function listingOf(l: Listing): Object[] {
  switch (l.kind) {
    case Listing.ARTISTS: return ['artists'];
    case Listing.ALBUMS: return ['albums'];
    case Listing.SONGS: return ['songs'];
    case Listing.GENRES: return ['genres'];
    case Listing.PLAYLISTS: return ['playlists'];
    case Listing.FAVORITES: return ['favorites'];
    case Listing.PINS: return ['pins'];
    case Listing.HISTORY: return ['history'];
    case Listing.NEW_ALBUMS: return ['new'];
    case Listing.QUEUE: return ['queue'];
    case Listing.ARTIST_ALBUMS: return ['artistalbums', l.id];
    case Listing.ARTIST_TRACKS: return ['artisttracks', l.id];
    case Listing.ALBUM_TRACKS: return ['albumtracks', l.id];
    case Listing.GENRE_ALBUMS: return ['genrealbums', l.id];
    case Listing.GENRE_TRACKS: return ['genretracks', l.id];
    case Listing.PLAYLIST_TRACKS: return ['playlisttracks', l.id];
    case Listing.FOLDER: return ['folder', l.folder];
    case Listing.FOLDER_TRACKS: return ['foldertracks', l.folder];
    case Listing.SEARCH: return ['search', l.query, l.of >= 0 ? kindName(l.of as Kind) : ''];
    default: return [];
  }
}

function listingFrom(v: Object[]): Listing | null {
  const tag = at(v, 0);
  const id = isInt(at(v, 1)) ? at(v, 1) as number : 0;
  if (typeof tag !== 'string') {
    return null;
  }
  switch (tag) {
    case 'artists': return Listing.artists();
    case 'albums': return Listing.albums();
    case 'songs': return Listing.songs();
    case 'genres': return Listing.genres();
    case 'playlists': return Listing.playlists();
    case 'favorites': return Listing.favorites();
    case 'pins': return Listing.pins();
    case 'history': return Listing.history();
    case 'new': return Listing.newAlbums();
    case 'queue': return Listing.queue();
    case 'artistalbums': return Listing.artistAlbums(id);
    case 'artisttracks': return Listing.artistTracks(id);
    case 'albumtracks': return Listing.albumTracks(id);
    case 'genrealbums': return Listing.genreAlbums(id);
    case 'genretracks': return Listing.genreTracks(id);
    case 'playlisttracks': return Listing.playlistTracks(id);
    case 'folder': return Listing.folder(id);
    case 'foldertracks': return Listing.folderTracks(id);
    case 'search': {
      const q = at(v, 1);
      const k = kindOf(at(v, 2));
      return isStr(q) ? Listing.search(q as string, k) : null;
    }
    default: return null;
  }
}

// ------------------------------------------------------------- page

function pageOf(p: MusicPage): Object[] {
  switch (p.kind) {
    case MusicPage.HUB: return ['hub'];
    case MusicPage.ALBUM: return ['album', p.id];
    case MusicPage.ALBUM_COL: return ['albumcol', p.id];
    case MusicPage.ARTIST: return ['artist', p.id];
    case MusicPage.QUEUE: return ['queue'];
    case MusicPage.PLAYLISTS: return ['playlists'];
    case MusicPage.LIST_VIEW: return ['list', listingOf(p.listing === null ? Listing.artists() : p.listing)];
    case MusicPage.HISTORY: return ['history'];
    case MusicPage.SEARCH: return ['search', p.query];
    case MusicPage.NOW_PLAYING: return ['nowplaying'];
    case MusicPage.PICTURES: return ['pictures'];
    default: return [];
  }
}

function pageFrom(v: Object[]): MusicPage | null {
  const tag = at(v, 0);
  const arg = at(v, 1);
  if (typeof tag !== 'string') {
    return null;
  }
  switch (tag) {
    case 'hub': return MusicPage.hub();
    case 'album': return isInt(arg) ? MusicPage.album(arg as number) : null;
    case 'albumcol': return isInt(arg) ? MusicPage.albumCol(arg as number) : null;
    case 'artist': return isInt(arg) ? MusicPage.artist(arg as number) : null;
    case 'queue': return MusicPage.queue();
    case 'playlists': return MusicPage.playlists();
    case 'list': {
      if (!isList(arg)) {
        return null;
      }
      const l = listingFrom(arg as Object[]);
      return l === null ? null : MusicPage.listView(l);
    }
    case 'history': return MusicPage.history();
    case 'search': return isStr(arg) ? MusicPage.search(arg as string) : null;
    case 'nowplaying': return MusicPage.nowPlaying();
    case 'pictures': return MusicPage.pictures();
    default: return null;
  }
}

// ------------------------------------------------------------- parts

function anchorOf(a: Anchor | null): Object[] {
  return a === null ? [] : [kindName(a.kind), a.id, a.off, a.index];
}

function anchorFrom(v: Object[]): Anchor | null {
  if (v.length === 0) {
    return null;
  }
  const kind = kindOf(at(v, 0));
  const id = at(v, 1);
  const off = at(v, 2);
  const index = isInt(at(v, ANCHOR_INDEX)) ? at(v, ANCHOR_INDEX) as number : -1;
  return kind !== null && isInt(id) && typeof off === 'number'
    ? new Anchor(kind, id as number, off as number, index)
    : null;
}

function fromOf(f: PushFrom | null): Object[] {
  return f === null ? [] : [f.entry, f.pivot, f.word, f.row];
}

function fromFrom(v: Object[]): PushFrom | null {
  if (v.length === 0) {
    return null;
  }
  const entry = at(v, 0);
  const pivot = at(v, 1);
  const word = at(v, 2);
  const row = isInt(at(v, PUSH_ROW)) ? at(v, PUSH_ROW) as number : -1;
  return isInt(entry) && isInt(pivot) && isStr(word)
    ? new PushFrom(entry as number, pivot as number, word as string, row)
    : null;
}

function artOf(a: ArtRef | null): Object[] {
  if (a === null) {
    return ['n'];
  }
  if (a.kind === ArtRef.EMBEDDED) {
    return ['e', a.track, a.a, a.len];
  }
  if (a.kind === ArtRef.COVER) {
    return ['c', a.track, a.b];
  }
  return ['t', a.track, a.a];
}

function artFrom(v: Object[]): ArtRef | null {
  const tag = at(v, 0);
  if (tag === 'e') {
    const track = at(v, 1);
    const offset = at(v, 2);
    const length = at(v, 3);
    return isInt(track) && isInt(offset) && isInt(length)
      ? ArtRef.embedded(track as number, offset as number, length as number) : null;
  }
  if (tag === 'c') {
    const track = at(v, 1);
    const name = at(v, 2);
    return isInt(track) && isStr(name) ? ArtRef.cover(track as number, name as string) : null;
  }
  if (tag === 't') {
    const track = at(v, 1);
    const stamp = at(v, 2);
    return isInt(track) && isInt(stamp) ? ArtRef.ofTrack(track as number, stamp as number) : null;
  }
  return null;
}

function rowOf(r: Row | null): Object[] {
  if (r === null) {
    return [];
  }
  const album: Object[] = r.album === null ? [] : [r.album];
  return [r.id, kindName(r.kind), r.title, r.sub, artOf(r.art),
    r.no === null ? -1 : r.no, r.durationMs === null ? -1 : r.durationMs,
    r.year === null ? -1 : r.year, album,
    r.count === null ? -1 : r.count, r.count2 === null ? -1 : r.count2, r.writable];
}

function rowFrom(v: Object[]): Row | null {
  if (v.length === 0) {
    return null;
  }
  const id = at(v, 0);
  const kind = kindOf(at(v, 1));
  const title = at(v, 2);
  const sub = at(v, 3);
  if (!isInt(id) || kind === null || !isStr(title) || !isStr(sub) || !isList(at(v, 8))) {
    return null;
  }
  const artList = at(v, 4);
  const art = isList(artList) ? artFrom(artList as Object[]) : null;
  const noRaw = at(v, 5);
  const durRaw = at(v, 6);
  const yearRaw = at(v, 7);
  const countRaw = at(v, 9);
  const count2Raw = at(v, 10);
  const writable = at(v, 11);
  if (!isBool(writable)) {
    return null;
  }
  const nonneg = (x: Object | undefined): number | null =>
    (typeof x === 'number' && (x as number) >= 0) ? x as number : null;
  const albumList = at(v, 8) as Object[];
  const album = albumList.length > 0 && isStr(albumList[0]) ? albumList[0] as string : null;
  return new Row(id as number, kind, title as string, sub as string, art,
    nonneg(noRaw), nonneg(durRaw), nonneg(yearRaw), album,
    nonneg(countRaw), nonneg(count2Raw), writable as boolean);
}

// ------------------------------------------------------------- codec

/** `savedMusic(e, pivot, anchor, state)`. */
export function savedMusic(e: MusicEntry, pivot: number, anchor: Anchor | null,
  state: Object[] | null): Object[] {
  return [MUSIC,
    [e.entry, pageOf(e.page), fromOf(e.from), e.tile, rowOf(e.head)],
    [pivot, anchorOf(anchor)],
    state === null ? [] : state.slice()];
}

/** `musicSaved(v)`. */
export function musicSaved(v: Object[]): SavedMusic | null {
  if (at(v, 0) !== MUSIC) {
    return null;
  }
  const e = at(v, 1);
  const m = at(v, 2);
  const st = at(v, MUSIC_STATE);
  const state = isList(st) ? (st as Object[]).filter((x) => x !== null && x !== undefined) : [];
  if (!isList(e) || !isList(m)) {
    return null;
  }
  const es = e as Object[];
  const ms = m as Object[];
  const entry = at(es, 0);
  const page = at(es, 1);
  const from = at(es, 2);
  const tile = at(es, 3);
  const head = at(es, MUSIC_HEAD);
  const pivot = at(ms, 0);
  const anchor = at(ms, 1);
  if (!isInt(entry) || !isList(page) || !isList(from) || !isBool(tile) || !isInt(pivot)) {
    return null;
  }
  const p = pageFrom(page as Object[]);
  if (p === null) {
    return null;
  }
  const headList = isList(head) ? rowFrom(head as Object[]) : null;
  const anchorList = isList(anchor) ? anchorFrom(anchor as Object[]) : null;
  return new SavedMusic(
    new MusicEntry(entry as number, p, fromFrom(from as Object[]), tile as boolean, headList),
    pivot as number, anchorList, state.length > 0 ? state : null);
}
