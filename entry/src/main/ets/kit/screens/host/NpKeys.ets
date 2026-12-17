// Ported 1:1 from kit/screens/.../host/NpKeys.kt (GPL-3.0-or-later).
//
// The words a Now Playing sheet lists, in order: repeat, shuffle, then — unless
// the phone variant is showing — favourite, queue, info (local files only), one
// word per art option, and the lyric offset.
//
// Fidelity notes.
//   * `Repeat`/`PhoneRepeat` are the enums from kit/np/Track.ets.
//   * `np.state`, `np.phone` and `np.favorite` are plain fields in the port, and
//     `variant` / `heartShown()` are its getter and method — the original's
//     `np.state` is a `by`-delegated property and `variant` a getter too.

import { PhoneRepeat, Repeat } from '../../np/Track';
import type { NowPlayingModel } from '../../np/NowPlayingModel';

/** `KEY_REPEAT`, `KEY_SHUFFLE`, `FAV_ADD`, `FAV_REMOVE`, `KEY_QUEUE`, `LYRICS_OFFSET`. */
export const KEY_REPEAT: string = 'repeat ';
export const KEY_SHUFFLE: string = 'shuffle ';
export const FAV_ADD: string = 'add to favorites';
export const FAV_REMOVE: string = 'remove from favorites';
export const KEY_QUEUE: string = 'queue';
export const LYRICS_OFFSET: string = 'lyrics offset';

/** `INFO`, from music/overlay/TrackInfo.kt, as the sheet's word. */
export const INFO: string = 'info';

const ON: string = 'on';
const OFF: string = 'off';
const ALL: string = 'all';
const ONE: string = 'one';

/** `NpKeyVerb`: a sheet word and what it does. */
export class NpKeyVerb {
  readonly word: string;
  readonly act: () => void;

  constructor(word: string, act: () => void) {
    this.word = word;
    this.act = act;
  }
}

/** `repeatWord`. */
export function repeatWord(r: Repeat): string {
  switch (r) {
    case Repeat.All:
      return ALL;
    case Repeat.One:
      return ONE;
    default:
      return OFF;
  }
}

/** `phoneRepeatWord`. */
export function phoneRepeatWord(r: PhoneRepeat): string {
  switch (r) {
    case PhoneRepeat.All:
      return ALL;
    case PhoneRepeat.One:
      return ONE;
    default:
      return OFF;
  }
}

/**
 * `npKeyWords`: the sheet's words, in the order the original builds them.
 *
 * The phone variant reports its own repeat and shuffle when it has them, and
 * stops after those two: the rest of the list is about this app's library, and
 * a phone variant has none.
 */
export function npKeyWords(np: NowPlayingModel, local: boolean, lyrics: boolean,
  art: string[]): string[] {
  const p = np.phone;
  const repeat = p !== null ? phoneRepeatWord(p.repeat) : repeatWord(np.state.repeat);
  const shuffle = (p !== null ? p.shuffle : np.state.shuffle) ? ON : OFF;
  const words: string[] = [KEY_REPEAT + repeat, KEY_SHUFFLE + shuffle];
  if (np.variant) {
    return words;
  }
  if (np.heartShown()) {
    words.push(np.favorite ? FAV_REMOVE : FAV_ADD);
  }
  words.push(KEY_QUEUE);
  if (local) {
    words.push(INFO);
  }
  for (let i = 0; i < art.length; i++) {
    words.push(art[i]);
  }
  if (lyrics) {
    words.push(LYRICS_OFFSET);
  }
  return words;
}
