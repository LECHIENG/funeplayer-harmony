// Ported 1:1 from kit/screens/.../music/queue/QueueModel.kt (GPL-3.0-or-later).
//
// The queue page's model: the machine's own queue, read through `Paging` over
// `Listing.Queue`, with the row that is on air keeping the accent. The number
// line is "index of size" rather than a song count; an empty queue says
// "nothing here" once it has been read.
//
// Fidelity notes.
//   * `suspend fun show` / `sync` are ordinary calls — the library answers
//     synchronously (QueueView hands out the transport's rows).
//   * `mutableStateOf` / `mutableIntStateOf` fields become plain numbers and
//     strings: the port redraws from one frame callback, so there is no
//     snapshot to notify.
//   * `PlayerState` is `kit/np/Track.ets`'s narrowed port (queue size, queue
//     revision, index, track, service); the fields the queue page reads are
//     the ones it carries.
//   * `lists: List<ListTouch>` is the original's way to reach a lazy list's
//     count/toRow/toPx. The port has no lazy list, so the override is not
//     carried: `PageModel.lists()` stays empty, and `drop()` only turns
//     `present` off, the way `ListViewModel.drop` does.
//   * `wake: Channel<Unit>` has no coroutine counterpart; `poke()` reaches the
//     pane's host callback and that is the whole wake path here.
//   * `tap` / `verb` are ported as plain calls: they take the port's `Player`
//     and a state reader (`() => PlayerState`), because the model has no
//     `MusicSource` to reach the machine through. `Stale` is `StaleError`.
//   * `QUEUE_EMPTY` is declared here, as in the original; `lists/ListView.ets`
//     imports it from here (M9-a).
//   * `ready()` keeps the original's `stated && (size == 0 || (opened ||
//     untracked) && row(track.first) != null)`, so a page that has a state but
//     no read yet still reports not-ready.

import { Kind, LibraryView, Listing, Row, libraryView } from '../../../api/Library';
import { FocusTrack } from '../../../Focus';
import { GlowPair } from '../../../Glow';
import { PressSlots } from '../../../PressSlots';
import { RowSpec, RowTrack, ThumbFade } from '../../../np/ThumbFade';
import { PlayerState } from '../../../np/Track';
import { Player, StaleError } from '../../../play/Player';
import { RowModel } from '../../../Rows';
import { Tok } from '../../../../gen/Tok';
import { MusicPage, PageModel } from '../MusicPage';
import { Paging } from '../Paging';
import { cardLine } from '../hub/HubSet';
import { ListLook, ListPane } from '../lists/ListPane';
import { MOVE_DOWN, MOVE_UP, PLAY_NEXT, REMOVE, SheetFrom, SheetKind, SheetTarget } from '../overlay/Sheets';

/** `QUEUE_EMPTY`: the hint an empty queue shows. */
export const QUEUE_EMPTY: string = 'nothing here';

/** `OF`: the word between the playing index and the queue size. */
const OF: string = ' of ';

/** `keyAt`'s answer: a row id plus which duplicate of it this is. */
class QueueKey {
  readonly id: number;
  readonly dup: number;

  constructor(id: number, dup: number) {
    this.id = id;
    this.dup = dup;
  }
}

/** `keyOf`'s answer: the three state fields a sync is keyed on. */
class QueueSeen {
  readonly revision: number;
  readonly index: number;
  readonly size: number;

  constructor(revision: number, index: number, size: number) {
    this.revision = revision;
    this.index = index;
    this.size = size;
  }

  equals(o: QueueSeen | null): boolean {
    if (o === null) {
      return false;
    }
    return this.revision === o.revision && this.index === o.index && this.size === o.size;
  }
}

/** `QueueModel` — QueueModel.kt:41-249. */
export class QueueModel extends PageModel {
  readonly paging: Paging;
  readonly pane: ListPane;
  private index_: number = -1;
  private size_: number = 0;
  /** `loaded`: has the queue been opened? */
  loaded: boolean = false;
  /** 列表超滚位移（px），队列页按 -over 平移行实现回弹。 */
  over: number = 0;
  private stated: boolean = false;
  private untracked: boolean = false;
  private shown: string | null = null;
  private opened_: boolean = false;
  private seen: QueueSeen | null = null;

  constructor(entry: number) {
    super(entry, MusicPage.queue());
    this.paging = new Paging(Listing.queue());
    this.pane = new ListPane();
    this.pane.paging = this.paging;
  }

  /** `track`: the pane's scroll offset. */
  get track(): RowTrack {
    return this.pane.track;
  }

  /** `ppu`: pixels per unit, from the last layout. */
  get ppu(): number {
    return this.pane.ppu;
  }

  set ppu(v: number) {
    this.pane.ppu = v;
  }

  /** `counted`: the row count `go` last installed. */
  get counted(): number {
    return this.pane.counted;
  }

  set counted(v: number) {
    this.pane.counted = v;
  }

  get focus(): FocusTrack {
    return this.pane.focus;
  }

  get press(): PressSlots {
    return this.pane.press;
  }

  get glow(): GlowPair {
    return this.pane.glow;
  }

  get fade(): ThumbFade {
    return this.pane.fade;
  }

  /** `index`: the row on air, or -1 before the first state. */
  get index(): number {
    return this.index_;
  }

  /** `size`: the queue's length, or 0 before the first state. */
  get size(): number {
    return this.size_;
  }

  /** `rowsShown`: how many rows the page shows (none while a card line is up). */
  get rowsShown(): number {
    return cardLine(this.card).length !== 0 ? 0 : this.size_;
  }

  /** `opened`: has `open` placed the page? */
  get opened(): boolean {
    return this.opened_;
  }

  get pitch(): number {
    return this.pane.pitch;
  }

  get view(): number {
    return this.pane.view;
  }

  get aim(): number {
    return this.pane.aim;
  }

  get aims(): number {
    return this.pane.aims;
  }

  /** `poke()`: ask the host for a frame. */
  poke(): void {
    this.pane.poke();
  }

  /** `row(i)`: the row at an absolute index, from the current window. */
  row(i: number): Row | null {
    return this.pane.row(i);
  }

  /** `revision`: the read's queue revision, or -1 before the first read. */
  get revision(): number {
    const w = this.paging.window();
    return w === null ? -1 : w.revision;
  }

  /** `geometry(spec)`: adopt a new layout. */
  geometry(spec: RowSpec): void {
    this.pane.geometry(spec);
  }

  /** `rowModel(i)`: the drawing half of row `i`, accented while it is on air. */
  rowModel(i: number): RowModel | null {
    const r = this.row(i);
    if (r === null) {
      return null;
    }
    return new RowModel(0, r.title, r.sub, '', (i + 1).toString(), '',
      false, i === this.index_);
  }

  /** `count()`: "index of size", "0 of 0", or null once read empty. */
  count(): string | null {
    if (this.loaded && this.size_ === 0) {
      return null;
    }
    if (this.size_ === 0) {
      return '0' + OF + '0';
    }
    return (this.index_ + 1).toString() + OF + this.size_.toString();
  }

  /** `countLine()`: the line under the header, frozen at the open count. */
  countLine(): string | null {
    if (cardLine(this.card).length !== 0) {
      return null;
    }
    const c = this.count();
    if (c === null) {
      return null;
    }
    return this.shown === null ? c : this.shown;
  }

  /** `empty()`: a read queue with no rows. */
  empty(): boolean {
    return this.loaded && this.size_ === 0;
  }

  /** `line()`: the card notice, or the empty hint. */
  line(): string | null {
    const l = cardLine(this.card);
    if (l.length !== 0) {
      return l;
    }
    return this.empty() ? QUEUE_EMPTY : null;
  }

  /** `look(i, now, focusShown)`: one row's alpha, focus and glow. */
  look(i: number, now: number, focusShown: boolean): ListLook {
    return this.pane.look(i, now, focusShown, Tok.type_listPrimary_alpha,
      Tok.type_listPrimary_alphaDim);
  }

  animating(now: number): boolean {
    return this.pane.animating(now);
  }

  wakeAt(now: number): number | null {
    return this.pane.wakeAt(now);
  }

  tick(now: number, thumb: boolean, moving: boolean): void {
    this.pane.tick(now, thumb, moving);
  }

  /**
   * `ready`: has a state arrived and either the queue is empty or the page is
   * placed (or the machine has no track at all) with the first row readable?
   */
  ready(): boolean {
    return this.stated && (this.size_ === 0
      || (this.opened_ || this.untracked) && this.row(this.track.first) !== null);
  }

  /**
   * `state(st)`: install the three fields the page reads from the machine.
   *
   * Renamed from the original's `state` because `PageModel.state()` is the
   * page's state bag in this port.
   */
  setState(st: PlayerState): void {
    this.index_ = st.index;
    this.size_ = st.queueSize;
    this.stated = true;
    this.untracked = st.track === null && st.service === null;
  }

  /** `show(v, first, last)`: widen the window; nothing to do before a size. */
  show(v: LibraryView, first: number, last: number): void {
    if (this.size_ === 0) {
      return;
    }
    this.paging.show(v, Math.max(0, first), last);
  }

  /**
   * `open(st, now)`: place the page the first time it can be placed.
   *
   * Returns true when it placed, so the host can ask for a frame.
   */
  open(st: PlayerState, now: number): boolean {
    if (this.opened_ || (st.track === null && st.service === null)
      || this.paging.window() === null) {
      return false;
    }
    this.opened_ = true;
    this.setState(st);
    this.shown = this.count();
    this.seen = this.keyOf(st);
    this.place(st.index, now, false);
    return true;
  }

  /** `keyOf(st)`: the three state fields a change is read from. */
  private keyOf(st: PlayerState): QueueSeen {
    return new QueueSeen(st.queueRevision, st.index, st.queueSize);
  }

  /** `changed(st)`: has the machine moved since the last sync? */
  changed(st: PlayerState): boolean {
    const seen = this.seen;
    return seen === null || !seen.equals(this.keyOf(st));
  }

  /** `keyAt(i)`: row `i`'s id plus its duplicate ordinal, or null. */
  private keyAt(i: number): QueueKey | null {
    const w = this.paging.window();
    if (w === null) {
      return null;
    }
    const r = w.row(i);
    if (r === null) {
      return null;
    }
    let dup = 0;
    for (let k = w.offset; k < i; k++) {
      const o = w.row(k);
      if (o !== null && o.id === r.id) {
        dup++;
      }
    }
    return new QueueKey(r.id, dup);
  }

  /** `find(key)`: where that same row sits now, or -1. */
  private find(key: QueueKey): number {
    const w = this.paging.window();
    if (w === null) {
      return -1;
    }
    let n = 0;
    for (let i = w.offset; i < w.end(); i++) {
      const r = w.row(i);
      if (r === null || r.id !== key.id) {
        continue;
      }
      if (n === key.dup) {
        return i;
      }
      n++;
    }
    return -1;
  }

  /**
   * `sync(v, st, now)`: re-read the queue after the machine moved.
   *
   * The focused row is followed by id (and duplicate ordinal) so a remove or a
   * move keeps the same row under the finger; when it is gone the focus is
   * clamped into the new size. The scroll offset is kept relative to that row.
   */
  sync(v: LibraryView, st: PlayerState, now: number): void {
    const key = this.keyAt(this.focus.row);
    const off = this.focus.row * this.pitch - this.track.q;
    this.setState(st);
    this.paging.reload(v);
    if (this.paging.window() === null && this.size_ > 0) {
      this.paging.show(v, 0, 0);
    }
    this.shown = this.count();
    this.pane.reset();
    if (this.size_ === 0) {
      this.pane.focus.set(0, 0, now, false);
      this.pane.go(this.size_);
      this.seen = this.keyOf(st);
      return;
    }
    let at = key === null ? -1 : this.find(key);
    if (at < 0) {
      at = Math.min(Math.max(this.focus.row, 0), this.size_ - 1);
    }
    this.pane.focus.set(at, this.size_, now, false);
    this.pane.go(this.size_, null, at * this.pitch - off);
    this.poke();
    this.seen = this.keyOf(st);
  }

  /** `place(i, now, animate)`: put focus on row `i` and scroll to it. */
  place(i: number, now: number, animate: boolean): void {
    this.pane.place(i, this.size_, now, animate);
  }

  /** `aimTo(q)`: aim the list at an offset. */
  aimTo(q: number): void {
    this.pane.aimTo(q);
  }

  /** `afterScroll(off, now)`: pull focus back into the band. */
  afterScroll(off: number, now: number): void {
    this.pane.afterScroll(off, this.size_, now);
  }

  /**
   * `target(i)`: the sheet a long press on row `i` opens.
   *
   * A service row is not a library row, so it carries no track id; every queue
   * row here is a library track, as `QueueView` only ever resolves library
   * ids. `slot`/`cur`/`size` feed the word list (play next up and down).
   */
  target(i: number): SheetTarget | null {
    const r = this.row(i);
    if (r === null) {
      return null;
    }
    const library = r.kind !== Kind.Service;
    const w = this.paging.window();
    return new SheetTarget(SheetKind.Queue, r.title, Listing.queue(),
      w === null ? 0 : w.generation, 0, library ? r.id : null,
      null, 0, 0, false, i, this.index_, this.size_, this.revision, library,
      null, SheetFrom.Queue);
  }

  /**
   * `tap(i)`: start the queue's own slot — `src.player.playAt(i, revision)`.
   *
   * A stale revision (the queue was edited between the read and the tap) plays
   * nothing and answers false, the original's `catch (_: Stale) { false }`.
   */
  tap(i: number, p: Player): boolean {
    const rev = this.revision;
    if (rev < 0 || this.row(i) === null) {
      return false;
    }
    try {
      p.playAt(i, rev);
      return true;
    } catch (e) {
      if (e instanceof StaleError) {
        return false;
      }
      throw e instanceof Error ? e : new Error('queue tap failed');
    }
  }

  /**
   * `verb(word, i, rev, now)`: edit the machine's queue through the player.
   *
   * REMOVE drops the slot, PLAY_NEXT moves it after the current one, MOVE_UP /
   * MOVE_DOWN swap neighbours. After a successful write the window is re-read
   * with the player's state and focus lands on the row's new home (one after
   * the current row for PLAY_NEXT); a stale revision writes nothing.
   */
  verb(word: string, i: number, rev: number, p: Player, state: () => PlayerState,
    now: number): void {
    if (rev < 0) {
      return;
    }
    let to = -1;
    try {
      if (word === REMOVE) {
        p.remove(i, rev);
        to = i;
      } else if (word === PLAY_NEXT) {
        p.playNextAt(i, rev);
        to = -1;
      } else if (word === MOVE_UP) {
        p.move(i, i - 1, rev);
        to = i - 1;
      } else if (word === MOVE_DOWN) {
        p.move(i, i + 1, rev);
        to = i + 1;
      } else {
        return;
      }
    } catch (e) {
      if (e instanceof StaleError) {
        return;
      }
      throw e instanceof Error ? e : new Error('queue verb failed');
    }
    const st = state();
    const v = libraryView();
    if (v !== null) {
      this.sync(v, st, now);
    }
    this.place(to < 0 ? st.index + 1 : to, now, true);
  }

  drop(): void {
    // The original also clears `lists`; the port's ListTouch list lives in the
    // arbiter, not the pane, so only the drawing predicate is turned off.
    this.pane.present = (): boolean => false;
  }
}
