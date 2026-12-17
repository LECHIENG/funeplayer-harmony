// Ported 1:1 from kit/screens/.../host/DeleteExits.kt and music/Focus.kt
// (GPL-3.0-or-later).
//
// Two one-liners that the host calls on every frame: which open pages point at a
// row that was just deleted, and whether the accent ink may show.
//
// Fidelity notes. `pages.indices.filter` becomes an explicit loop so the result
// order is the index order the original guarantees.

import { MusicPage } from '../music/MusicPage';

/**
 * `deleteExits`: the indices of open pages that show a deleted album or artist.
 *
 * A page is an exit when it *is* the album/artist that went away. Everything
 * else — a listing that merely contains the row, the hub, Now Playing — stays.
 */
export function deleteExits(pages: (MusicPage | null)[], albums: Set<number>,
  artists: Set<number>): number[] {
  const out: number[] = [];
  for (let i = 0; i < pages.length; i++) {
    const p = pages[i];
    if (p === null) {
      continue;
    }
    if (p.kind === MusicPage.ALBUM && albums.has(p.id)) {
      out.push(i);
    } else if (p.kind === MusicPage.ARTIST && artists.has(p.id)) {
      out.push(i);
    }
  }
  return out;
}

/**
 * `accentShown`: the accent ink is drawn unless the focus ring is hidden or a
 * sheet covers the page.
 */
export function accentShown(hideFocus: boolean, covered: boolean): boolean {
  return !hideFocus && !covered;
}
