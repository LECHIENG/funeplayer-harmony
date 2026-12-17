// Ported 1:1 from kit/screens/.../music/Paging.kt (GPL-3.0-or-later).
//
// A listing is read in windows. `show(first, last)` makes sure the window covers
// the rows the view is about to draw, growing it by a page on either side when
// the new rows abut the old window and the library has not moved; otherwise it
// re-reads the whole span. Every read bumps a ticket (`asked`), and a read that
// lands after a newer one was started is discarded, so an out-of-order answer
// cannot clobber a fresher window.
//
// Fidelity notes.
//   * `suspend fun` becomes an ordinary call: the port has no coroutines and the
//     library answers synchronously.
//   * `var window by mutableStateOf(null)` becomes a plain field with a setter.
//     The port redraws from one frame callback, so there is no snapshot to
//     notify; every read the original does through `by` reads the field.
//   * `follow(revisions, view)` collects a flow; here it is `followStep`, which
//     the host calls when the revision changes. The rule the original encodes —
//     `drop(1)`, then reload — lives in the host's revision plumbing.
//   * `listOfNotNull(before, after)` becomes an explicit list; Kotlin's `any` on
//     it is a plain loop.

import { LibraryCaps, Listing, Page, Row } from '../../api/Library';
import type { LibraryView } from '../../api/Library';
import { Kind } from '../../api/Library';

/** `WINDOW`: how many rows ahead of the view a read asks for. */
const WINDOW: number = 64;

/** `Window`: one read of a listing, and the rows it holds. */
export class Window {
  readonly generation: number;
  readonly revision: number;
  readonly offset: number;
  readonly total: number;
  readonly rows: Row[];

  constructor(generation: number, revision: number, offset: number, total: number,
    rows: Row[]) {
    this.generation = generation;
    this.revision = revision;
    this.offset = offset;
    this.total = total;
    this.rows = rows;
  }

  /** `end`: the index one past the last row held. */
  end(): number {
    return this.offset + this.rows.length;
  }

  /** `row(i)`: the row at absolute index `i`, if it is in the window. */
  row(i: number): Row | null {
    const at = i - this.offset;
    return at >= 0 && at < this.rows.length ? this.rows[at] : null;
  }

  /** `has(first, last)`: does the window cover these rows? */
  has(first: number, last: number): boolean {
    return first >= this.offset && (last < this.end() || this.end() >= this.total);
  }
}

/** `Migration`: where a jump landed, and what it cost. */
export class Migration {
  readonly at: number;
  readonly busy: boolean;
  readonly found: boolean;

  constructor(at: number, busy: boolean = false, found: boolean = false) {
    this.at = at;
    this.busy = busy;
    this.found = found;
  }
}

/**
 * `Paging`: the window over one listing.
 *
 * `ahead` is `WINDOW` unless a caller asks for a different margin. The ticket
 * (`asked`) starts at 0 and is bumped by every read; `from`/`to` record the span
 * the last read asked for, which `reload` reuses so a revision change re-reads
 * exactly what is on screen.
 */
export class Paging {
  readonly listing: Listing;
  private readonly ahead: number;
  private win: Window | null = null;
  private asked: number = 0;
  private from: number = 0;
  private to: number = 0;

  constructor(listing: Listing, ahead: number = WINDOW) {
    this.listing = listing;
    this.ahead = ahead;
  }

  /** `window`: the current read, or null before the first one. */
  window(): Window | null {
    return this.win;
  }

  /** `whole`: read `[lo, hi)` in one call. */
  private whole(view: LibraryView, lo: number, hi: number): Window {
    const p: Page = view.page(this.listing, lo, hi - lo);
    return new Window(p.generation, p.revision, p.offset, p.total, p.rows);
  }

  /** `ask`: record the span and take a ticket. */
  private ask(lo: number, hi: number): number {
    this.from = lo;
    this.to = hi;
    this.asked = this.asked + 1;
    return this.asked;
  }

  /** `take`: install a read only if no newer one has started. */
  private take(mine: number, w: Window): void {
    if (mine === this.asked) {
      this.win = w;
    }
  }

  /**
   * `show`: make sure the window covers `[first, last]`.
   *
   * A read that covers the rows and matches the view's generation is a no-op.
   * Otherwise the span is widened by `ahead` on both sides. If the old window is
   * gone (different generation) or the new span does not touch it, the whole span
   * is read at once; if it does touch, only the missing side is read and the
   * three pieces are concatenated — but only when the extension agrees with the
   * old window's generation *and* revision, since a revision change means rows
   * moved and a splice would be wrong.
   */
  show(view: LibraryView, first: number, last: number): void {
    const lo = Math.max(0, first - this.ahead);
    const hi = last + 1 + this.ahead;
    const w = this.win;
    if (w !== null && w.generation === view.generation() && w.has(first, last)) {
      return;
    }
    const mine = this.ask(lo, hi);
    if (w === null || w.generation !== view.generation() || hi < w.offset || lo > w.end()) {
      this.take(mine, this.whole(view, lo, hi));
      return;
    }
    const before: Page | null = lo < w.offset ? view.page(this.listing, lo, w.offset - lo) : null;
    const after: Page | null = hi > w.end() && w.end() < w.total
      ? view.page(this.listing, w.end(), hi - w.end())
      : null;
    if (mine !== this.asked) {
      return;
    }
    const pages: Page[] = [];
    if (before !== null) {
      pages.push(before);
    }
    if (after !== null) {
      pages.push(after);
    }
    let moved = false;
    for (let i = 0; i < pages.length; i++) {
      if (pages[i].generation !== w.generation || pages[i].revision !== w.revision) {
        moved = true;
      }
    }
    if (moved) {
      this.take(mine, this.whole(view, lo, hi));
      return;
    }
    const rows: Row[] = [];
    if (before !== null) {
      for (let i = 0; i < before.rows.length; i++) {
        rows.push(before.rows[i]);
      }
    }
    for (let i = 0; i < w.rows.length; i++) {
      rows.push(w.rows[i]);
    }
    if (after !== null) {
      for (let i = 0; i < after.rows.length; i++) {
        rows.push(after.rows[i]);
      }
    }
    const offset = before !== null ? before.offset : w.offset;
    const total = pages.length > 0 ? pages[pages.length - 1].total : w.total;
    this.take(mine, new Window(w.generation, w.revision, offset, total, rows));
  }

  /**
   * `reload`: re-read the span the last read asked for.
   *
   * With `union` the span also covers the current window, so a reload never
   * shrinks what is on screen. A paging that has never read does nothing.
   */
  reload(view: LibraryView, union: boolean = true): void {
    if (this.asked === 0) {
      return;
    }
    let lo = this.from;
    let hi = this.to;
    const w = this.win;
    if (union && w !== null && hi >= w.offset && lo <= w.end()) {
      lo = Math.min(lo, w.offset);
      hi = Math.max(hi, w.end());
    }
    const mine = this.ask(lo, hi);
    this.take(mine, this.whole(view, lo, hi));
  }

  /**
   * `follow`: reload whenever the revision changes.
   *
   * The original is `revisions.drop(1).collect { reload(view()) }`: the first
   * value is the one already read, so it is skipped. The host calls `followStep`
   * for each new revision instead of collecting.
   */
  followStep(view: LibraryView): void {
    this.reload(view);
  }

  /**
   * `migrate`: put the window where a given row is.
   *
   * `indexOf` answers where the row sits in this listing; a `Busy` library is
   * reported rather than thrown, and the window falls back to `index` clamped
   * into `[0, total - 1]`. A newer read started during `indexOf` discards this
   * migration's window, but the position is still reported.
   */
  migrate(view: LibraryView, kind: Kind, id: number, index: number,
    caps: LibraryCaps = new LibraryCaps()): Migration {
    const mine = this.asked;
    let busy = false;
    let found: number | null = null;
    if (caps.indexOf(this.listing)) {
      try {
        found = view.indexOf(this.listing, kind, id);
      } catch (e) {
        if ((e as Error).name === 'Busy') {
          busy = true;
          found = null;
        } else {
          throw e as Error;
        }
      }
    }
    // `found ?: index.coerceIn(0, max(0, total - 1))` short-circuits: the
    // count-only page read happens only when `indexOf` had no answer.
    let at = 0;
    if (found !== null) {
      at = found;
    } else {
      const total = view.page(this.listing, 0, 0).total;
      at = Math.min(Math.max(index, 0), Math.max(0, total - 1));
    }
    if (mine !== this.asked) {
      return new Migration(at, busy, found !== null);
    }
    const lo = Math.max(0, at - this.ahead);
    const hi = at + 1 + this.ahead;
    this.take(this.ask(lo, hi), this.whole(view, lo, hi));
    return new Migration(at, busy, found !== null);
  }
}
