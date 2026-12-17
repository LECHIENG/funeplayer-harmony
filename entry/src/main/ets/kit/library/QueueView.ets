// `Rows(queue)` over the shell's own queue: the read path `Listing.Queue` needs.
//
// The original's queue rows come from the engine (`Query.Rows(Listing.Queue, …)`)
// or, in the fake, from `queueRows(store.queue.ids, store.services)`
// (kit/fake/.../Catalog.kt:176-183). This port has no engine and its index
// document holds no queue, so the shell's transport keeps the queue's rows
// itself (the machine's `ids()` resolved through the rows that were queued) and
// this view hands them to every reader of `Listing.Queue`.
//
// What is here and what is not.
//   * `page` / `sections` / `indexOf` answer `Listing.QUEUE` from the transport's
//     rows; every other listing and every track lookup goes to the base view.
//   * `jump` stays the base's — the original's queue rail is never consulted
//     (the queue page has no letter strip), and the base answers `null`.
//   * The fake's `Kind.Service` row (`Fixture.SERVICE`) has no counterpart: this
//     port's queue only ever holds library tracks, so no row is service-typed.

import { ArtRef, Kind, LibraryView, Listing, Page, Row, TrackIds, TrackInfo } from '../api/Library';
import { Section } from '../Section';

export class QueueView implements LibraryView {
  private readonly base: LibraryView;
  private readonly rows_: () => Row[];
  private readonly rev_: () => number;

  constructor(base: LibraryView, rows: () => Row[], revision: () => number) {
    this.base = base;
    this.rows_ = rows;
    this.rev_ = revision;
  }

  generation(): number {
    return this.base.generation();
  }

  /**
   * `page`: the queue window, sliced the way `LibraryView.page` slices every
   * other listing — `count` 0 answers the offset with no rows, and the total is
   * always the whole queue.
   */
  page(listing: Listing, offset: number, count: number): Page {
    if (listing.kind !== Listing.QUEUE) {
      return this.base.page(listing, offset, count);
    }
    const all: Row[] = this.rows_();
    const from: number = offset < 0 ? 0 : offset;
    const to: number = from + count > all.length ? all.length : from + count;
    const rows: Row[] = from >= all.length ? [] : all.slice(from, to);
    return new Page(this.base.generation(), from, all.length, rows, this.rev_());
  }

  /** `sections`: one letter per row, from the row's own title (`queueRows`). */
  sections(listing: Listing): Uint8Array {
    if (listing.kind !== Listing.QUEUE) {
      return this.base.sections(listing);
    }
    const all: Row[] = this.rows_();
    const out: Uint8Array = new Uint8Array(all.length);
    for (let i = 0; i < all.length; i++) {
      out[i] = Section.key(all[i].title, false).letter;
    }
    return out;
  }

  jump(listing: Listing, letter: number, count: number): Page | null {
    return this.base.jump(listing, letter, count);
  }

  /** `indexOf`: the first row with this kind and id, or null. */
  indexOf(listing: Listing, kind: Kind, id: number): number | null {
    if (listing.kind !== Listing.QUEUE) {
      return this.base.indexOf(listing, kind, id);
    }
    const all: Row[] = this.rows_();
    for (let i = 0; i < all.length; i++) {
      if (all[i].kind === kind && all[i].id === id) {
        return i;
      }
    }
    return null;
  }

  trackInfo(track: number): TrackInfo | null {
    return this.base.trackInfo(track);
  }

  trackIds(track: number): TrackIds | null {
    return this.base.trackIds(track);
  }

  pinned(kind: Kind, id: number): boolean {
    return this.base.pinned(kind, id);
  }

  artRef(track: number): ArtRef | null {
    return this.base.artRef(track);
  }

  art(ref: ArtRef, maxSide: number): Uint8Array | null {
    return this.base.art(ref, maxSide);
  }
}
