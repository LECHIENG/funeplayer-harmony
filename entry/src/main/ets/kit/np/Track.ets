// Ported 1:1 from kit/screens/.../nowplaying/Track.kt, PhoneTrack.kt and
// Variant.kt (GPL-3.0-or-later).
//
// Fidelity notes. NpShown.of(PhoneTrack) hashes the three text fields with FNV-1a
// over UTF-8 bytes and masks to 31 bits; Kotlin's `Long` is 64-bit and the mask
// keeps the value positive, so the intermediate product is taken modulo 2^32
// here with Math.imul and then masked. `position()` multiplies a Long by a Float
// rate, which Kotlin does in Double and truncates toward zero.

import { NpLayout } from './NpLayout';

export const NP_HOUR_MS = 3600000;

const SECOND = 1000;
const MINUTE = 60;
const PAD = 10;
const LATER_FROM = 2;
const FNV_BASIS = 2166136261;
const FNV_PRIME = 16777619;
const FNV_MASK = 0xFFFFFFFF;
const ID_MASK = 0x7FFFFFFF;
const BYTE = 0xFF;

/** `Repeat` from kit/api. */
export enum Repeat { Off, All, One }

/** `PhoneRepeat` from PhoneTrack.kt. */
export enum PhoneRepeat { Off, All, One }

/** `ArtRef` from kit/api; only the shape the text engine needs to key on. */
export class ArtRef {
  readonly kind: number;
  readonly track: number;
  readonly a: number;
  readonly b: string;

  constructor(kind: number, track: number, a: number, b: string) {
    this.kind = kind;
    this.track = track;
    this.a = a;
    this.b = b;
  }

  toString(): string {
    if (this.kind === 0) {
      return `Embedded(track=${this.track}, offset=${this.a}, length=${this.b.length})`;
    }
    if (this.kind === 1) {
      return `Cover(track=${this.track}, name=${this.b})`;
    }
    return `Track(track=${this.track}, stamp=${this.a})`;
  }

  /** Sealed-class `data class` equality: the variant tag plus its fields. */
  equals(o: ArtRef | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    return this.kind === o.kind && this.track === o.track && this.a === o.a && this.b === o.b;
  }
}

export function artEmbedded(track: number, offset: number, length: number): ArtRef {
  return new ArtRef(0, track, offset, String(length));
}

export function artCover(track: number, name: string): ArtRef {
  return new ArtRef(1, track, 0, name);
}

export function artTrack(track: number, stamp: number = 0): ArtRef {
  return new ArtRef(2, track, stamp, '');
}

/** `Row` from kit/api, narrowed to the fields `NpShown.of` reads. */
export class Row {
  readonly id: number;
  readonly title: string;
  readonly sub: string;
  readonly art: ArtRef | null;
  readonly durationMs: number | null;
  readonly album: string | null;

  constructor(id: number, title: string, sub: string, art: ArtRef | null,
    durationMs: number | null = null, album: string | null = null) {
    this.id = id;
    this.title = title;
    this.sub = sub;
    this.art = art;
    this.durationMs = durationMs;
    this.album = album;
  }
}

/** `Anchor` from kit/api/PlayerState.kt. */
export class Anchor {
  readonly frame: number;
  readonly rate: number;
  readonly elapsedNanos: number;
  readonly running: boolean;
  readonly durationMs: number;
  readonly speedPct: number;

  constructor(frame: number, rate: number, elapsedNanos: number, running: boolean,
    durationMs: number, speedPct: number = 100) {
    this.frame = frame;
    this.rate = rate;
    this.elapsedNanos = elapsedNanos;
    this.running = running;
    this.durationMs = durationMs;
    this.speedPct = speedPct;
  }

  static readonly NONE: Anchor = new Anchor(0, 0, 0, false, 0);

  ms(nowElapsedNanos: number): number {
    const NANOS = 1000000000;
    const MILLI = 1000000;
    const PERCENT = 100;
    if (this.rate <= 0) {
      return 0;
    }
    const base = Math.trunc(this.frame / this.rate) * NANOS
      + Math.trunc((this.frame % this.rate) * NANOS / this.rate);
    const wall = this.running ? Math.max(nowElapsedNanos - this.elapsedNanos, 0) : 0;
    const run = Math.trunc(wall / PERCENT) * this.speedPct
      + Math.trunc((wall % PERCENT) * this.speedPct / PERCENT);
    const ms = Math.max(Math.trunc((base + run) / MILLI), 0);
    return this.durationMs > 0 ? Math.min(ms, this.durationMs) : ms;
  }

  equals(o: Anchor | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    return this.frame === o.frame && this.rate === o.rate
      && this.elapsedNanos === o.elapsedNanos && this.running === o.running
      && this.durationMs === o.durationMs && this.speedPct === o.speedPct;
  }
}

/** `PlayerState` from kit/api, narrowed to the fields the Now Playing reads. */
export class PlayerState {
  readonly queueSize: number;
  readonly queueRevision: number;
  readonly index: number;
  readonly track: number | null;
  readonly playing: boolean;
  readonly anchor: Anchor;
  readonly shuffle: boolean;
  readonly repeat: Repeat;
  readonly service: number | null;
  readonly noOutput: boolean;

  constructor(queueSize: number = 0, queueRevision: number = 0, index: number = -1,
    track: number | null = null, playing: boolean = false, anchor: Anchor = Anchor.NONE,
    shuffle: boolean = false, repeat: Repeat = Repeat.Off, service: number | null = null,
    noOutput: boolean = false) {
    this.queueSize = queueSize;
    this.queueRevision = queueRevision;
    this.index = index;
    this.track = track;
    this.playing = playing;
    this.anchor = anchor;
    this.shuffle = shuffle;
    this.repeat = repeat;
    this.service = service;
    this.noOutput = noOutput;
  }

  get durationMs(): number {
    return this.anchor.durationMs;
  }

  static readonly NONE: PlayerState = new PlayerState();

  /**
   * Kotlin `data class` equality over the fields this port carries. The
   * original also compares `origin`, `route`, `input`, `output`, `fails`,
   * `book` and the sleep fields, which are not part of the port; `feed` only
   * needs "did anything observable change", and the reference never varies
   * those fields.
   */
  equals(o: PlayerState | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    return this.queueSize === o.queueSize && this.queueRevision === o.queueRevision
      && this.index === o.index && this.track === o.track && this.playing === o.playing
      && this.anchor.equals(o.anchor) && this.shuffle === o.shuffle
      && this.repeat === o.repeat && this.service === o.service
      && this.noOutput === o.noOutput;
  }
}

/** `PhoneTrack` from PhoneTrack.kt. `art` is the decoded bitmap, if any. */
export class PhoneTrack {
  readonly app: string;
  readonly title: string;
  readonly artist: string;
  readonly album: string;
  readonly playing: boolean;
  readonly paused: boolean;
  readonly durationMs: number;
  readonly positionMs: number;
  readonly positionAt: number;
  readonly speed: number;
  readonly shuffle: boolean;
  readonly repeat: PhoneRepeat;
  readonly track: number;
  readonly tracks: number;

  constructor(app: string, title: string, artist: string, album: string, playing: boolean,
    paused: boolean, durationMs: number, positionMs: number, positionAt: number, speed: number,
    shuffle: boolean, repeat: PhoneRepeat, track: number, tracks: number) {
    this.app = app;
    this.title = title;
    this.artist = artist;
    this.album = album;
    this.playing = playing;
    this.paused = paused;
    this.durationMs = durationMs;
    this.positionMs = positionMs;
    this.positionAt = positionAt;
    this.speed = speed;
    this.shuffle = shuffle;
    this.repeat = repeat;
    this.track = track;
    this.tracks = tracks;
  }

  position(elapsedMs: number): number {
    if (!this.playing) {
      return this.positionMs;
    }
    const rate = Number.isFinite(this.speed) ? this.speed : 1;
    const p = this.positionMs + Math.trunc((elapsedMs - this.positionAt) * rate);
    return this.durationMs > 0 ? Math.min(Math.max(p, 0), this.durationMs) : Math.max(0, p);
  }

  /** Kotlin `data class` equality over every field this port carries. */
  equals(o: PhoneTrack | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    return this.app === o.app && this.title === o.title && this.artist === o.artist
      && this.album === o.album && this.playing === o.playing && this.paused === o.paused
      && this.durationMs === o.durationMs && this.positionMs === o.positionMs
      && this.positionAt === o.positionAt && this.speed === o.speed
      && this.shuffle === o.shuffle && this.repeat === o.repeat && this.track === o.track
      && this.tracks === o.tracks;
  }
}

/** `NpShown` from Track.kt. */
export class NpShown {
  readonly track: number | null;
  readonly durationMs: number;
  readonly artist: string;
  readonly album: string;
  readonly title: string;
  readonly next: string;
  readonly later: string[];
  readonly art: ArtRef | null;
  readonly from: string;
  readonly nextId: number | null;

  constructor(track: number | null, durationMs: number, artist: string, album: string,
    title: string, next: string, later: string[], art: ArtRef | null, from: string,
    nextId: number | null = null) {
    this.track = track;
    this.durationMs = durationMs;
    this.artist = artist;
    this.album = album;
    this.title = title;
    this.next = next;
    this.later = later;
    this.art = art;
    this.from = from;
    this.nextId = nextId;
  }

  nextLine(i: number): string {
    if (i === 0) {
      return this.next;
    }
    return i - 1 < this.later.length ? this.later[i - 1] : '';
  }

  static readonly NONE: NpShown = new NpShown(null, 0, '', '', '', '', [], null, '');

  /** Kotlin `data class` equality: every field, with `later` compared element-wise. */
  equals(o: NpShown | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    if (this.track !== o.track || this.durationMs !== o.durationMs || this.artist !== o.artist
      || this.album !== o.album || this.title !== o.title || this.next !== o.next
      || this.from !== o.from || this.nextId !== o.nextId || this.later.length !== o.later.length) {
      return false;
    }
    if (this.art !== o.art && !(this.art !== null && o.art !== null && this.art.equals(o.art))) {
      return false;
    }
    for (let i = 0; i < this.later.length; i++) {
      if (this.later[i] !== o.later[i]) {
        return false;
      }
    }
    return true;
  }

  static ofRows(rows: Row[]): NpShown {
    if (rows.length === 0) {
      return NpShown.NONE;
    }
    const r = rows[0];
    const next = rows.length > 1 ? rows[1].title : '';
    const later: string[] = [];
    for (let i = LATER_FROM; i < rows.length; i++) {
      later.push(rows[i].title);
    }
    return new NpShown(r.id, r.durationMs === null ? 0 : r.durationMs, r.sub,
      r.album === null ? '' : r.album, r.title, next, later, r.art, '',
      rows.length > 1 ? rows[1].id : null);
  }

  static ofPhone(p: PhoneTrack): NpShown {
    let h = FNV_BASIS;
    const texts: string[] = [p.title, p.artist, p.album];
    for (let t = 0; t < texts.length; t++) {
      const bytes = utf8(texts[t] + '\n');
      for (let i = 0; i < bytes.length; i++) {
        h = Math.imul(h ^ (bytes[i] & BYTE), FNV_PRIME) & FNV_MASK;
      }
    }
    const count = (p.track > 0 && p.tracks > 0) ? `${p.track} of ${p.tracks}` : '';
    return new NpShown(h & ID_MASK, p.durationMs, p.artist, p.album, p.title, count, [], null,
      p.app.trim().length === 0 ? '' : `from ${p.app}`);
  }
}

/** UTF-8 bytes of `s`, as `(t + "\n").toByteArray()` produces. */
function utf8(s: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < s.length; i++) {
    let c = s.charCodeAt(i);
    if (c >= 0xD800 && c <= 0xDBFF && i + 1 < s.length) {
      const d = s.charCodeAt(i + 1);
      if (d >= 0xDC00 && d <= 0xDFFF) {
        c = 0x10000 + ((c - 0xD800) << 10) + (d - 0xDC00);
        i++;
      }
    }
    if (c < 0x80) {
      out.push(c);
    } else if (c < 0x800) {
      out.push(0xC0 | (c >> 6), 0x80 | (c & 0x3F));
    } else if (c < 0x10000) {
      out.push(0xE0 | (c >> 12), 0x80 | ((c >> 6) & 0x3F), 0x80 | (c & 0x3F));
    } else {
      out.push(0xF0 | (c >> 18), 0x80 | ((c >> 12) & 0x3F), 0x80 | ((c >> 6) & 0x3F), 0x80 | (c & 0x3F));
    }
  }
  return out;
}

/** `npTime` from Track.kt: `m:ss`, truncating toward zero. */
export function npTime(ms: number): string {
  const total = Math.max(Math.trunc(ms / SECOND), 0);
  const sec = total % MINUTE;
  return `${Math.trunc(total / MINUTE)}:${sec < PAD ? '0' : ''}${sec}`;
}

/** `npRemaining` from Track.kt. */
export function npRemaining(durationMs: number, posMs: number): string {
  return '-' + npTime(durationMs - Math.min(posMs, durationMs));
}

/** `NpFeed` from Variant.kt, as a tagged pair. */
export class NpFeed {
  readonly own: PlayerState | null;
  readonly phone: PhoneTrack | null;

  constructor(own: PlayerState | null, phone: PhoneTrack | null) {
    this.own = own;
    this.phone = phone;
  }
}

/**
 * `LibraryState` from kit/api/Library.kt, narrowed to the fields `NpReadKey`
 * compares. The original also carries a `Card` enum; only "did it change"
 * matters here, so the enum is carried as its ordinal.
 */
export class LibraryState {
  readonly card: number;
  readonly first: boolean;

  constructor(card: number = 0, first: boolean = false) {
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

  static readonly PRESENT: LibraryState = new LibraryState(0, false);
}

/** `NpReadKey` from Track.kt: what a queue read was asked for. */
export class NpReadKey {
  readonly serial: number;
  readonly track: number | null;
  readonly index: number;
  readonly queueRevision: number;
  readonly queueSize: number;
  readonly repeat: Repeat;
  readonly generation: number;
  readonly library: LibraryState;
  readonly next: number;

  constructor(serial: number, track: number | null, index: number, queueRevision: number,
    queueSize: number, repeat: Repeat, generation: number, library: LibraryState, next: number) {
    this.serial = serial;
    this.track = track;
    this.index = index;
    this.queueRevision = queueRevision;
    this.queueSize = queueSize;
    this.repeat = repeat;
    this.generation = generation;
    this.library = library;
    this.next = next;
  }

  equals(o: NpReadKey | null): boolean {
    if (o === null) {
      return false;
    }
    if (this === o) {
      return true;
    }
    return this.serial === o.serial && this.track === o.track && this.index === o.index
      && this.queueRevision === o.queueRevision && this.queueSize === o.queueSize
      && this.repeat === o.repeat && this.generation === o.generation
      && this.library.equals(o.library) && this.next === o.next;
  }
}

/**
 * `NpQueueRead` from Track.kt, as one class with a tag.
 *
 * `Shown` / `NoRow` / `Failed` are the three sealed cases; `kind` is 0/1/2 in
 * that order. `rows` is empty for the last two and `cause` is the exception
 * text, which is all the log line reads.
 */
export class NpQueueRead {
  static readonly SHOWN: number = 0;
  static readonly NO_ROW: number = 1;
  static readonly FAILED: number = 2;

  readonly kind: number;
  readonly key: NpReadKey;
  readonly rows: Row[];
  readonly cause: string;

  constructor(kind: number, key: NpReadKey, rows: Row[] = [], cause: string = '') {
    this.kind = kind;
    this.key = key;
    this.rows = rows;
    this.cause = cause;
  }

  static shown(key: NpReadKey, rows: Row[]): NpQueueRead {
    return new NpQueueRead(NpQueueRead.SHOWN, key, rows);
  }

  static noRow(key: NpReadKey): NpQueueRead {
    return new NpQueueRead(NpQueueRead.NO_ROW, key);
  }

  static failed(key: NpReadKey, cause: string): NpQueueRead {
    return new NpQueueRead(NpQueueRead.FAILED, key, [], cause);
  }
}

/** `Variant.pick` from Variant.kt. */
export function variantPick(own: PlayerState | null, phone: PhoneTrack | null): NpFeed | null {
  if (own !== null && own.track !== null && own.playing) {
    return new NpFeed(own, null);
  }
  if (phone !== null && phone.playing) {
    return new NpFeed(null, phone);
  }
  if (own !== null && own.track !== null) {
    return new NpFeed(own, null);
  }
  return phone !== null ? new NpFeed(null, phone) : null;
}
