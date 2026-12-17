// Ported 1:1 from kit/screens/.../host/NowPlayingFeed.kt (GPL-3.0-or-later).
//
// The pure half of the Now Playing feed: which feed is playing, what the queue
// read asks for, how a read result lands in the model, and what each action does.
// The @Composable `NowPlayingFeed` and the art `LaunchedEffect` stay in
// `pages/Index.ets`, because they are ArkUI wiring rather than logic.
//
// Fidelity notes.
//   * `queueRows` pages the queue listing through the caller's `viewed`, exactly
//     as the original: `from = index - 1` (0 at the head), a window of
//     `index - from + 1 + next` rows, then a wrap-around read when Repeat.All is
//     on and the window is short of `next` rows.
//   * `npQueueRead` tolerates Busy / Disconnected / NoCard / Stale and rethrows
//     everything else — the same four classes, in the same order.
//   * `npAct`'s Favorite path mirrors `listEdit(true, "") { on = toggle(t) }`:
//     a sheet result wins over the toast, and the toast only prints when the
//     toggle actually ran.

import { NpAct, NowPlayingModel } from './NowPlayingModel';
import {
  NpQueueRead, NpReadKey, NpShown, PhoneRepeat, PhoneTrack, PlayerState, Repeat, Row,
} from './Track';

/** `Play` from kit/Status.kt, as the ordinal of the enum. */
export class Play {
  static readonly NONE: number = 0;
  static readonly PLAYING: number = 1;
  static readonly PAUSED: number = 2;
  static readonly SEEK_FORWARD: number = 3;
  static readonly SEEK_BACK: number = 4;

  static nameOf(v: number): string {
    switch (v) {
      case Play.PLAYING:
        return 'Playing';
      case Play.PAUSED:
        return 'Paused';
      case Play.SEEK_FORWARD:
        return 'SeekForward';
      case Play.SEEK_BACK:
        return 'SeekBack';
      default:
        return 'None';
    }
  }
}

export const FAV_ADDED: string = 'added to favorites';
export const FAV_REMOVED: string = 'removed from favorites';

/** `NpFeed` from Variant.kt, discriminated by which side is non-null. */
export class NpFeedView {
  readonly own: PlayerState | null;
  readonly phone: PhoneTrack | null;

  constructor(own: PlayerState | null, phone: PhoneTrack | null) {
    this.own = own;
    this.phone = phone;
  }
}

/**
 * `playOf`: what the transport should show for `feed`.
 *
 * Own: nothing when the queue is empty, otherwise playing/paused. Phone: playing
 * if the app says so, paused if it says that, nothing otherwise — note the phone
 * side ignores the queue size entirely.
 */
export function playOf(feed: NpFeedView | null): number {
  if (feed === null) {
    return Play.NONE;
  }
  const own = feed.own;
  if (own !== null) {
    if (own.queueSize === 0) {
      return Play.NONE;
    }
    return own.playing ? Play.PLAYING : Play.PAUSED;
  }
  const p = feed.phone;
  if (p === null) {
    return Play.NONE;
  }
  if (p.playing) {
    return Play.PLAYING;
  }
  if (p.paused) {
    return Play.PAUSED;
  }
  return Play.NONE;
}

/** `leadOf`: the line above the title — the app name in variant mode. */
export function leadOf(np: NowPlayingModel): string {
  return np.variant ? np.shown.from : np.shown.artist;
}

export function nextRepeat(r: Repeat): Repeat {
  switch (r) {
    case Repeat.Off:
      return Repeat.All;
    case Repeat.All:
      return Repeat.One;
    default:
      return Repeat.Off;
  }
}

export function nextPhoneRepeat(r: PhoneRepeat): PhoneRepeat {
  switch (r) {
    case PhoneRepeat.Off:
      return PhoneRepeat.All;
    case PhoneRepeat.All:
      return PhoneRepeat.One;
    default:
      return PhoneRepeat.Off;
  }
}

export function npHasTrack(np: NowPlayingModel): boolean {
  return np.shown.track !== null;
}

/** `npInfoTrack`: the track an info sheet would open, or null in service mode. */
export function npInfoTrack(np: NowPlayingModel): number | null {
  return np.state.service !== null ? null : np.shown.track;
}

/** A `LibraryView` page of queue rows. */
export interface QueueView {
  page(offset: number, count: number): Row[];
}

/** Runs `block` with the library view, retrying is the caller's job. */
export interface QueueSource {
  viewed(block: (v: QueueView) => Row[]): Row[];
}

/**
 * `queueRows`: the rows around the current index, plus the wrap-around.
 *
 * `from` backs up one row so `prev` can be read; the window then starts at
 * `index - from`, which is 0 at the head and 1 elsewhere. With Repeat.All and a
 * short window, the head of the queue is appended to fill up to `next` rows.
 */
export function queueRows(source: QueueSource, s: PlayerState, next: number): QueueWindow {
  if (s.index < 0) {
    return new QueueWindow(null, []);
  }
  const from = s.index > 0 ? s.index - 1 : 0;
  const got = source.viewed((v: QueueView) => v.page(from, s.index - from + 1 + next));
  const prev = s.index > 0 && got.length > 0 ? got[0].id : null;
  const rows: Row[] = [];
  const start = s.index - from;
  for (let i = start; i < got.length && rows.length < 1 + next; i++) {
    rows.push(got[i]);
  }
  const wrap = Math.min(next, s.queueSize - 1) - (rows.length - 1);
  if (s.repeat === Repeat.All && rows.length > 0 && wrap > 0) {
    const head = source.viewed((v: QueueView) => v.page(0, wrap));
    for (let i = 0; i < head.length && i < wrap; i++) {
      rows.push(head[i]);
    }
  }
  return new QueueWindow(prev, rows);
}

/** `Pair<Long?, List<Row>>` as a class, because ArkTS has no tuples. */
export class QueueWindow {
  readonly prev: number | null;
  readonly rows: Row[];

  constructor(prev: number | null, rows: Row[]) {
    this.prev = prev;
    this.rows = rows;
  }
}

/** The failures a queue read tolerates instead of propagating. */
export class ReadFault {
  static readonly BUSY: number = 0;
  static readonly DISCONNECTED: number = 1;
  static readonly NO_CARD: number = 2;
  static readonly STALE: number = 3;
  static readonly OTHER: number = 4;

  static of(e: Error): number {
    const n = e.name;
    if (n === 'Busy') {
      return ReadFault.BUSY;
    }
    if (n === 'Disconnected') {
      return ReadFault.DISCONNECTED;
    }
    if (n === 'NoCard') {
      return ReadFault.NO_CARD;
    }
    if (n === 'Stale') {
      return ReadFault.STALE;
    }
    return ReadFault.OTHER;
  }

  static tolerated(kind: number): boolean {
    return kind !== ReadFault.OTHER;
  }
}

/**
 * `npQueueRead`: reads the window and lands it in the model.
 *
 * A tolerated failure is logged and recorded as `Failed`; anything else
 * propagates. On success the model either syncs (nothing shown yet) or changes,
 * and the read ends as `Shown` or `NoRow`.
 */
export function npQueueRead(np: NowPlayingModel, source: QueueSource, s: PlayerState,
  key: NpReadKey, log: (line: string) => void, now: () => number): void {
  let win: QueueWindow;
  try {
    win = queueRows(source, s, key.next);
  } catch (e) {
    const err = e as Error;
    if (!ReadFault.tolerated(ReadFault.of(err))) {
      throw err;
    }
    log(`now playing queue read at ${s.index}: ${err.message}`);
    // The original stores the exception; the port stores its class name, which
    // is what the reference dump prints and all anything downstream reads.
    np.readEnds(NpQueueRead.failed(key, err.name));
    return;
  }
  np.prevId = win.prev;
  const n = NpShown.ofRows(win.rows);
  if (np.shown.track === null) {
    np.sync(n, now());
  } else {
    np.changed(n, now());
  }
  np.readEnds(win.rows.length === 0 ? NpQueueRead.noRow(key) : NpQueueRead.shown(key, win.rows));
}

/** A sheet outcome: `Toast` carries a line, `Close` does not. */
export class SheetResult {
  readonly kind: number;
  readonly line: string;
  readonly title: string;

  constructor(kind: number, line: string = '', title: string = '') {
    this.kind = kind;
    this.line = line;
    this.title = title;
  }

  static readonly CLOSE: number = 0;
  static readonly TOAST: number = 1;
}

/**
 * `listEdit(favorites, name) { edit() }`.
 *
 * `edit` returns null when it worked, or a sheet result to show instead. An
 * `IllegalStateException` becomes "not readable"; `NoCard` / `Busy` become "card
 * not available"; `Refused` shows its own text, or closes the sheet if blank.
 */
export function listEdit(favorites: boolean, name: string, edit: () => SheetResult | null): SheetResult | null {
  let out: SheetResult | null;
  try {
    out = edit();
  } catch (e) {
    const err = e as Error;
    if (err.name === 'IllegalStateException') {
      return new SheetResult(SheetResult.TOAST, favorites ? LIST_FAVS_UNREADABLE : LIST_NOT_READABLE, '');
    }
    if (err.name === 'NoCard' || err.name === 'Busy') {
      return new SheetResult(SheetResult.TOAST, LIST_CARD_GONE, '');
    }
    if (err.name === 'Refused') {
      const text = (err as RefusedError).text;
      return text.length === 0 ? new SheetResult(SheetResult.CLOSE) : new SheetResult(SheetResult.TOAST, text, '');
    }
    throw err;
  }
  return out;
}

export const LIST_NOT_READABLE: string = 'playlist not readable';
export const LIST_CARD_GONE: string = 'card not available';
export const LIST_FAVS_UNREADABLE: string = 'favorites not readable';

/** A `Refused` carries the line the sheet should print. */
export class RefusedError extends Error {
  readonly text: string;

  constructor(text: string = '') {
    super(text.length === 0 ? 'refused' : text);
    this.name = 'Refused';
    this.text = text;
  }
}

/** The player surface `npAct` / `npSkip` call. */
export interface FeedPlayer {
  state(): PlayerState;
  toggle(): void;
  next(): void;
  prev(): void;
  shuffle(on: boolean): void;
  repeat(mode: Repeat): void;
}

/** The favorites surface the Favorite action calls. */
export interface FeedFavorites {
  has(track: number): boolean;
  toggle(track: number): boolean;
}

/** The phone (external app) session the variant path drives. */
export interface PhoneSession {
  track(): PhoneTrack;
  toggle(): void;
  skip(d: number): void;
  shuffle(on: boolean): void;
  repeat(mode: PhoneRepeat): void;
}

/** Shows a toast line. */
export interface FeedToast {
  show(now: number, line: string, title: string): void;
}

/** `npSkip`: next / previous, on whichever side owns the feed. */
export function npSkip(d: number, np: NowPlayingModel, src: FeedSource | null, phone: PhoneSession | null): void {
  if (np.variant) {
    const p = phone;
    if (p === null) {
      return;
    }
    p.skip(d);
    return;
  }
  const player = src === null ? null : src.player;
  if (player === null) {
    return;
  }
  if (d > 0) {
    player.next();
  } else {
    player.prev();
  }
}

/** What `npAct` needs from the library side. */
export interface FeedSource {
  player: FeedPlayer;
  favorites: FeedFavorites;
}

/** `npAct`: the transport / mark actions. */
export function npAct(a: number, np: NowPlayingModel, src: FeedSource | null, phone: PhoneSession | null,
  toast: FeedToast, now: () => number): void {
  if (np.variant) {
    const p = phone;
    if (p === null) {
      return;
    }
    if (a === NpAct.Toggle) {
      p.toggle();
    } else if (a === NpAct.Shuffle) {
      p.shuffle(!p.track().shuffle);
    } else if (a === NpAct.Repeat) {
      p.repeat(nextPhoneRepeat(p.track().repeat));
    }
    return;
  }
  const source = src;
  if (source === null) {
    return;
  }
  const s = source.player.state();
  if (a === NpAct.Favorite) {
    const t = np.shown.track;
    if (t === null) {
      return;
    }
    let on = false;
    const done = listEdit(true, '', () => {
      on = source.favorites.toggle(t);
      return null;
    });
    if (done !== null) {
      if (done.kind === SheetResult.TOAST) {
        toast.show(now(), done.line, done.title);
      }
      return;
    }
    const at = now();
    np.favorite = on;
    toast.show(at, on ? FAV_ADDED : FAV_REMOVED, np.shown.title);
  } else if (a === NpAct.Shuffle) {
    source.player.shuffle(!s.shuffle);
  } else if (a === NpAct.Repeat) {
    source.player.repeat(nextRepeat(s.repeat));
  }
}
