// Ported 1:1 from app/src/main/kotlin/net/seilent/funeplayer/launcher/ui/StackSaver.kt
// (GPL-3.0-or-later) — the saved-state codec for the page stack.
//
// What is ported, and what is not. `SavedPage` / `SavedStack` / `StackKeep`,
// `savedOf` / `savedFrom`, the `StackSaver` list-saver as `stackSaved` /
// `stackFrom`, `savedStack`, `restoredSearch` and `restoreStack` are ported.
// The original's `Screen` sealed type has no counterpart in this port: its stack
// holds `MusicEntry` alone, so the `Screen.Drawer` / `Screen.Settings` /
// `Screen.Eq` / `Screen.Rescan` / `Screen.ArtBrowse` / `Screen.ArtPick` arms of
// `savedOf` / `savedFrom` — and the `drawer()` call `restoreStack` makes for the
// drawer screen — are absent rather than faked as a screen type.
//
// Fidelity notes.
//   * `Long` ids are numbers, exact below 2^53; `(v.firstOrNull() as? Long)` is
//     an integer check.
//   * `stack.pages.asReversed()` walks the array backwards.
//   * `stack.entries` is a `var` upstream and a getter / setter pair here.
//   * `listSaver`'s `save` writes `listOf<Any>(s.entries) + s.pages.mapNotNull(
//     ::savedOf)`; `stackSaved` builds the same plain `Object[]` tree, which
//     `stackFrom` reads back the way `restore` does.

import { Anchor, MusicPage, PageModels } from '../kit/screens/music/MusicPage';
import { HubModel } from '../kit/screens/music/hub/HubModel';
import { ListViewModel } from '../kit/screens/music/lists/ListView';
import {
  MusicEntry, SavedMusic, musicSaved, savedMusic,
} from '../kit/screens/host/MusicModels';
import { PageStack } from '../kit/stack/PageStack';

/** `SavedPage(screen, pivot, anchor, state)`. */
export class SavedPage {
  readonly screen: MusicEntry;
  readonly pivot: number;
  readonly anchor: Anchor | null;
  readonly state: Object[] | null;

  constructor(screen: MusicEntry, pivot: number = 0, anchor: Anchor | null = null,
    state: Object[] | null = null) {
    this.screen = screen;
    this.pivot = pivot;
    this.anchor = anchor;
    this.state = state;
  }
}

/** `SavedStack(entries, pages)`. */
export class SavedStack {
  readonly entries: number;
  readonly pages: SavedPage[];

  constructor(entries: number, pages: SavedPage[]) {
    this.entries = entries;
    this.pages = pages;
  }
}

/** `StackKeep(restored)` with its `save` closure. */
export class StackKeep {
  readonly restored: SavedStack | null;
  save: () => SavedStack;

  constructor(restored: SavedStack | null) {
    this.restored = restored;
    this.save = (): SavedStack =>
      this.restored === null ? new SavedStack(0, []) : this.restored;
  }
}

/** `savedOf(p)`: the one arm this port has, the music screen's. */
function savedOf(p: SavedPage): Object[] | null {
  return savedMusic(p.screen, p.pivot, p.anchor, p.state);
}

/** `savedFrom(v)`: the one arm this port has, the music screen's. */
function savedFrom(v: Object[]): SavedPage | null {
  const m: SavedMusic | null = musicSaved(v);
  return m === null ? null : new SavedPage(m.entry, m.pivot, m.anchor, m.state);
}

/** `StackSaver`'s `save`. */
export function stackSaved(k: StackKeep): Object[] {
  const s = k.save();
  const out: Object[] = [s.entries];
  for (let i = 0; i < s.pages.length; i++) {
    const v = savedOf(s.pages[i]);
    if (v !== null) {
      out.push(v);
    }
  }
  return out;
}

/** `StackSaver`'s `restore`. */
export function stackFrom(v: Object[]): StackKeep | null {
  const first: Object | undefined = v.length > 0 ? v[0] : undefined;
  if (typeof first !== 'number' || !Number.isInteger(first as number)) {
    return null;
  }
  const pages: SavedPage[] = [];
  for (let i = 1; i < v.length; i++) {
    const item: Object = v[i];
    if (Array.isArray(item)) {
      const p = savedFrom(item as Object[]);
      if (p !== null) {
        pages.push(p);
      }
    }
  }
  return new StackKeep(new SavedStack(first as number, pages));
}

/** `savedStack(stack, models)`. */
export function savedStack(stack: PageStack<MusicEntry>, models: PageModels): SavedStack {
  const pages: SavedPage[] = [];
  for (let i = 0; i < stack.pages.length; i++) {
    const s = stack.pages[i];
    const m = models.get(s.entry);
    pages.push(new SavedPage(s, m === null ? 0 : m.pivot, m === null ? null : m.anchor,
      m === null ? null : m.state()));
  }
  return new SavedStack(stack.entries, pages);
}

/** `restoredSearch(stack, models)`. */
export function restoredSearch(stack: PageStack<MusicEntry>, models: PageModels): string | null {
  for (let i = stack.pages.length - 1; i >= 0; i--) {
    const sc = stack.pages[i];
    if (sc.page.kind !== MusicPage.SEARCH) {
      continue;
    }
    const m = models.get(sc.entry);
    if (m instanceof HubModel) {
      const c = m.committed();
      return c.length > 0 ? c : null;
    }
  }
  return null;
}

/** `restoreStack(stack, saved, models, drawer)` without the drawer screen. */
export function restoreStack(stack: PageStack<MusicEntry>, saved: SavedStack | null,
  models: PageModels): void {
  const keep = new Set<number>();
  if (saved !== null) {
    for (let i = 0; i < saved.pages.length; i++) {
      keep.add(saved.pages[i].screen.entry);
    }
  }
  models.retain(keep);
  if (saved === null) {
    return;
  }
  stack.entries = saved.entries;
  for (let i = 0; i < saved.pages.length; i++) {
    const p = saved.pages[i];
    const s = p.screen;
    models.restore(s.entry, s.page, p.pivot, p.anchor, p.state);
    const m = models.get(s.entry);
    if (m instanceof ListViewModel && m.head === null) {
      m.head = s.head;
    }
    stack.pages.push(s);
  }
}
