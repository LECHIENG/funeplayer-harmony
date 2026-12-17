// Ported 1:1 from kit/screens/.../music/search/SearchQuery.kt lines 10-61
// (GPL-3.0-or-later).
//
// The search box's state: the text being typed, whether the field is open, the
// word under the field ("3 songs", "no results"), and five counters the frame
// pump keys on.
//
// Fidelity notes.
//   * `settle` (SearchQuery.kt:63) is not here: it is suspend, waits
//     Tok.input_searchDebounceMs and belongs to the host. Everything the hub
//     model touches is the original text.
//   * `mutableStateOf`/`mutableIntStateOf` become plain fields (the port has one
//     frame callback, no snapshots).
//   * `searchBytes` counts UTF-8 bytes. The original calls
//     `encodeToByteArray().size`; the loop below is the same count done by hand,
//     because the port must not depend on a platform text encoder existing.

/** `MAX_BYTES`: how many bytes of query the library accepts. */
export const MAX_BYTES: number = 64;

/** `NO_RESULTS`: the word the field shows when nothing matched. */
export const NO_RESULTS: string = 'no results';

/** `searchWord(n)`: the result count, as the field prints it. */
export function searchWord(n: number): string {
  if (n === 0) {
    return NO_RESULTS;
  }
  if (n === 1) {
    return '1 song';
  }
  return `${n} songs`;
}

/** `searchBytes(text)`: the UTF-8 length the library measures the query in. */
export function searchBytes(text: string): number {
  let n = 0;
  for (let i = 0; i < text.length; i++) {
    const c = text.charCodeAt(i);
    if (c < 0x80) {
      n += 1;
    } else if (c < 0x800) {
      n += 2;
    } else if (c >= 0xD800 && c <= 0xDBFF) {
      n += 4; // a surrogate pair is one 4-byte code point
      i++;
    } else {
      n += 3;
    }
  }
  return n;
}

/** `SearchQuery`: the open field's text and the counters around it. */
export class SearchQuery {
  text: string;
  open: boolean = false;
  word: string = '';
  armed: boolean = false;
  fresh: boolean = false;
  landing: boolean = false;
  commits: number = 0;
  opens: number = 0;
  shows: number = 0;
  ends: number = 0;

  constructor(first: string) {
    this.text = first;
  }

  /** `openField(committed)`: focus the field, starting from what was committed. */
  openField(committed: string): void {
    this.text = committed;
    this.word = '';
    this.armed = false;
    this.fresh = true;
    this.open = true;
    this.opens = this.opens + 1;
  }

  /** `show()`: the field was made visible again. */
  show(): void {
    if (this.open) {
      this.shows = this.shows + 1;
    }
  }

  /** `shut(committed)`: close the field, keeping the committed query as the text. */
  shut(committed: string): void {
    this.text = committed;
    this.word = '';
    this.armed = false;
    this.open = false;
  }

  /** `ended()`: the field's exit animation finished. */
  ended(): void {
    this.ends = this.ends + 1;
  }

  /** `committed(land)`: a query was accepted, so the pages will reload. */
  committed(land: boolean): void {
    this.landing = land;
    this.commits = this.commits + 1;
  }
}
