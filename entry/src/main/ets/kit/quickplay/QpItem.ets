// Ported 1:1 from kit/kit/.../kit/quickplay/QpItem.kt (GPL-3.0-or-later), plus
// `qpTiles` (Quickplay.kt:100-116) and `ApiKind.qp()` (QuickplaySource.kt:129-137).
//
// What is here: the quickplay panel's data — `QpKind`, `QpItem`, `QpData` (with
// `EMPTY`) — and the one function that turns it into this port's `QpTiles`.
//
// Where the original puts things, and why they are here instead:
//   * `qpTiles(d)` lives in Quickplay.kt, next to `QpTiles`. This port's
//     `Quickplay.ets` holds `QpTiles`, so the literal layout would put `qpTiles`
//     there too; it is here because a slice may touch only two code files and the
//     host wiring is the other one.
//   * `ApiKind.qp()` / `QpKind.api()` live in screens/host/QuickplaySource.kt.
//     Only `qp()` is ported: `api()` is read by `QpSource.play` / `request`, and
//     this port has no quickplay player yet.
//
// Fidelity notes.
//   * Kotlin `Long` is `number` here; ids and generations are far below 2^53.
//   * `art: Any?` is the port's `ArtRef | null`: `Row.art` already is an `ArtRef`,
//     and `ApiQuickplay.load` passes `v.artRef(track)` for the playing item.
//   * `Int.MAX_VALUE` is `2147483647`, the cap `qpTiles` gives the pins section.
//   * `Tok.quickplay_tiles.toInt()` is `Math.trunc(Tok.quickplay_tiles)`.
//   * `QpTile` lives in Quickplay.ets and carries primitives only (section /
//     kind / id / title), so this file can build it without Quickplay.ets
//     importing `QpItem` back. `total` is `out.size` and `hasPlaying` is
//     `tiles[0].section == QP_PLAYING`, which is exactly `d.playing != null` —
//     the playing tile is always the first one.

import { Tok } from '../../gen/Tok';
import { ArtRef, Kind } from '../api/Library';
import { QP_PINS, QP_PLAYING, QpTile, QpTiles } from './Quickplay';

/** `QpKind`. */
export enum QpKind { Artist, Album, Song, Genre, Folder, Playlist }

/** `QpItem`: one media item the panel can show. */
export class QpItem {
  readonly kind: QpKind;
  readonly id: number;
  readonly title: string;
  readonly art: ArtRef | null;

  constructor(kind: QpKind, id: number, title: string, art: ArtRef | null) {
    this.kind = kind;
    this.id = id;
    this.title = title;
    this.art = art;
  }
}

/** `QpData`: what one load of the panel found. */
export class QpData {
  readonly playing: QpItem | null;
  readonly pins: QpItem[];
  readonly history: QpItem[];
  readonly newest: QpItem[];
  readonly generation: number;
  readonly paused: boolean;

  constructor(playing: QpItem | null, pins: QpItem[], history: QpItem[], newest: QpItem[],
    generation: number = 0, paused: boolean = false) {
    this.playing = playing;
    this.pins = pins;
    this.history = history;
    this.newest = newest;
    this.generation = generation;
    this.paused = paused;
  }

  /** `QpData.EMPTY`: what `QuickplayState` starts with, and what an idle panel holds. */
  static readonly EMPTY: QpData = new QpData(null, [], [], []);
}

/** Quickplay.kt's section tags: history is `1`, `NEW` is `2` (`QP_PINS` is 0). */
const QP_HISTORY: number = 1;
const QP_NEW: number = 2;

/** `QpTile(section, item)`: the item flattened, so Quickplay.ets needs no import of this file. */
function tileOf(section: number, it: QpItem): QpTile {
  return new QpTile(section, it.kind, it.id, it.title);
}

/**
 * `qpTiles(d)`: the tiles, their per-section counts and the caption's paused flag.
 *
 * The playing item goes in first (section `QP_PLAYING`, which is not one of the
 * three counted sections); pins are uncapped, history and new stop at
 * `Tok.quickplay_tiles`.
 */
export function qpTiles(d: QpData): QpTiles {
  const max: number = Math.trunc(Tok.quickplay_tiles);
  const counts: number[] = [0, 0, 0];
  const out: QpTile[] = [];
  if (d.playing !== null) {
    out.push(tileOf(QP_PLAYING, d.playing));
  }
  const add = (items: QpItem[], section: number, cap: number): void => {
    for (let i = 0; i < items.length; i++) {
      if (counts[section] >= cap) {
        break;
      }
      out.push(tileOf(section, items[i]));
      counts[section]++;
    }
  };
  add(d.pins, QP_PINS, 2147483647);
  add(d.history, QP_HISTORY, max);
  add(d.newest, QP_NEW, max);
  return new QpTiles(out, counts, d.paused && d.playing !== null, out.length, d.playing !== null);
}

/**
 * `ApiKind.qp()`: the panel's kind for a library row's kind. A service row has
 * none, and the original throws; callers filter those rows out first
 * (`item(r)`, QuickplaySource.kt:74).
 */
export function qpKindOf(k: Kind): QpKind {
  switch (k) {
    case Kind.Artist:
      return QpKind.Artist;
    case Kind.Album:
      return QpKind.Album;
    case Kind.Song:
      return QpKind.Song;
    case Kind.Genre:
      return QpKind.Genre;
    case Kind.Folder:
      return QpKind.Folder;
    case Kind.Playlist:
      return QpKind.Playlist;
    default:
      throw new Error(`quickplay ${k}`);
  }
}

/**
 * `qpResumes(t, track, variant)` (HomeHost.kt:342-343): a tap on this tile opens
 * now playing and resumes, instead of replaying.
 *
 * The playing tile always resumes. A song tile resumes when it is the track the
 * player already has loaded — unless now playing is in its variant, where the
 * caller wants the replay. Everything else (an album, a playlist, a song that is
 * not the loaded one) plays.
 */
export function qpResumes(t: QpTile, track: number | null, variant: boolean): boolean {
  return t.section === QP_PLAYING
    || (!variant && track !== null && t.kind === QpKind.Song && t.id === track);
}
