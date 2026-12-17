// Ported 1:1 from kit/screens/.../music/hub/Hub.kt lines 330-364
// (GPL-3.0-or-later).
//
// The state a hub page keeps across a page switch: the set, one pane per pivot,
// the folder stack, and the two bits that say where the thumb fade is. It exists
// as its own class because the page stack can drop a `HubModel` and hand the same
// `HubState` to the next one, which is what makes going back into the hub resume
// where you left it.
//
// Fidelity notes.
//   * `mutableStateOf`/`mutableIntStateOf`/`mutableLongStateOf` become plain
//     fields (one frame callback, no snapshots).
//   * `HubSet.Music` is `instanceof MusicSet`; the set is a class, not an enum.
//   * `track.at(0)` is `track.q = 0`: RowTrack's offset is public here, and the
//     original's `at` only assigns it.

import { Listing } from '../../../api/Library';
import { ThumbFade } from '../../../np/ThumbFade';
import { HUB_FOLDERS, HUB_PLAYLISTS } from './HubMap';
import { HubPane } from './HubPane';
import { MusicSet } from './HubSet';
import { FolderLevel } from './HubTypes';
import type { HubSet } from './HubSet';

export class HubState {
  /** `set`: the pivots this hub is showing. */
  set: HubSet;
  /** `panes`: one per pivot, in pivot order. */
  readonly panes: HubPane[];
  /** `folder`: the folder the folder pivot is showing (0 until the root is known). */
  folder: number = 0;
  /** `base`: the root folder id, once the library said what it is. */
  base: number = 0;
  /** `levels`: the folder stack, outermost first. */
  readonly levels: FolderLevel[] = [];
  /** `settle`: a folder level whose scroll offset is owed. */
  settle: FolderLevel | null = null;
  /** `settleFrom`: the folder the settle started from. */
  settleFrom: number = 0;
  /** `entered`: the folder list was just entered, so focus starts at the top. */
  entered: boolean = false;
  /** `songs`: how many songs the library holds, or -1 before the first read. */
  songs: number = -1;
  /** `fade`: the scrollbar fade, shared by every pivot. */
  readonly fade: ThumbFade = new ThumbFade();
  /** `home`: the page was entered from the home screen, so reset the folder. */
  home: boolean = false;

  constructor(first?: HubSet) {
    this.set = first === undefined ? new MusicSet() : first;
    const ps: HubPane[] = [];
    const words = this.set.pivots();
    for (let i = 0; i < words.length; i++) {
      ps.push(new HubPane(i, this.set.listing(i, 0)));
    }
    this.panes = ps;
  }

  /**
   * `open()`: the hub was entered from outside.
   *
   * Every press ring is dropped, the grid pivot takes focus at the top, and the
   * playlists pivot is invalidated so its counts are read again. Then, only if the
   * entry came from home, the folder stack is unwound to the root — a back into
   * the hub keeps the folder you were in.
   */
  open(): void {
    for (const pn of this.panes) {
      pn.press.reset();
      pn.glow.off();
      pn.down = -1;
    }
    const a = this.panes[this.set.grid()];
    a.setFocus(0, 0, 0, false);
    a.col = 0;
    a.track.q = 0;
    if (this.set instanceof MusicSet) {
      this.panes[HUB_PLAYLISTS].gen = -1;
    }
    if (!this.home) {
      return;
    }
    this.home = false;
    if (this.folder === this.base) {
      return;
    }
    this.levels.length = 0;
    this.folder = this.base;
    this.settle = new FolderLevel(this.base, -1, -1, null, '');
    this.settleFrom = -1;
    this.entered = false;
    this.panes[HUB_FOLDERS].into(Listing.folder(this.base));
  }
}
