// Ported 1:1 from kit/kit/.../kit/Wrap.kt (GPL-3.0-or-later).
//
// Line breaking. `wrapRanges` is the one that matters: it splits a string into
// rows that fit `width64`, preferring to break at spaces and falling back to
// breaking inside a word only when a single word cannot fit on a line at all.
// `wrapAt` and `fitPrefix` answer the smaller question "how much of this string
// fits", used for ellipsised single lines.
//
// Fidelity notes.
//   * `nextCluster` is Kotlin's `p + Character.charCount(s.codePointAt(p))`,
//     capped at `end`. Despite the name it advances one code point, not one
//     grapheme cluster; that is what the original does and what the reference
//     dumps, so it is kept.
//   * `width` and `step` are callbacks taking UTF-16 indices, exactly as in the
//     original; the caller supplies the measurer.
//   * `wrapRanges` returns `List<Pair<Int, Int>>`; the port returns
//     `number[][]` of `[begin, end]`, the same shape the lyrics code already
//     used.
//   * `out += lb to le` is `out.push([lb, le])`; `if (out.size >= maxRows) break`
//     inside the inner loop breaks only that loop, which is why the port keeps a
//     bare `break` there rather than a labelled one.
//   * `wrapAt`'s `firstOrNull()` on a one-row wrap means "the first row, or
//     nothing"; the port keeps the empty-string fallback so `k == 0` skips the
//     space-skip branch exactly when the original does.
//   * `s.startsWith(line)` is `s.startsWith(line)`; with `k == line.length` and
//     `line` taken from `s` itself this is always true, but it is kept so a
//     future caller passing a sliced string still matches.

import { charCount } from './text/GlyphRun';

/** `nextCluster(s, p, end)`: the index after the code point at `p`, capped at `end`. */
export function nextCluster(s: string, p: number, end: number): number {
  return Math.min(end, p + charCount(s, p));
}

/**
 * `wrapRanges(s, width64, maxRows, width, step)`: the rows `s` breaks into.
 *
 * `width(b, e)` measures `s[b, e)`; `step(p, e)` returns the next break
 * candidate after `p` inside `s[p, e)`.
 *
 * The outer loop walks word by word. A word that still fits on the open line is
 * appended to it. A word that does not fit closes the open line and then is
 * packed character by character into as many rows as it needs, which is how a
 * single long word ends up broken mid-word instead of overflowing.
 */
export function wrapRanges(s: string, width64: number, maxRows: number,
  width: (b: number, e: number) => number,
  step: (p: number, e: number) => number): number[][] {
  const out: number[][] = [];
  // The line under construction: `[lb, le)`, and whether it holds anything.
  let lb = 0;
  let le = 0;
  let i = 0;
  let line = false;
  while (i < s.length && out.length < maxRows) {
    const sp = s.indexOf(' ', i);
    const we = sp < 0 ? s.length : sp;
    const next = sp < 0 ? s.length : sp + 1;
    // `cb` is where the line would start if this word were appended to it.
    const cb = line ? lb : i;
    if (width(cb, we) <= width64) {
      lb = cb;
      le = we;
      line = le > lb;
      i = next;
      continue;
    }
    // The word does not fit on the open line: close that line and start fresh.
    if (line) {
      out.push([lb, le]);
      line = false;
      if (out.length >= maxRows) {
        break;
      }
    }
    // Pack the word itself into rows of its own.
    let p = i;
    let pb = i;
    let pe = i;
    let part = false;
    while (p < we) {
      const q = step(p, we);
      if (part && width(pb, q) > width64) {
        out.push([pb, pe]);
        part = false;
        if (out.length >= maxRows) {
          break;
        }
        continue;
      }
      if (!part) {
        pb = p;
      }
      part = true;
      pe = q;
      p = q;
    }
    // Whatever is left of the word becomes the open line for the next word.
    lb = pb;
    le = pe;
    line = part;
    i = next;
  }
  if (line && out.length < maxRows) {
    out.push([lb, le]);
  }
  return out;
}

/** `fitPrefix(s, width64, width)`: the longest prefix of `s` that fits. */
export function fitPrefix(s: string, width64: number, width: (t: string) => number): number {
  let p = 0;
  let fit = 0;
  while (p < s.length) {
    const q = nextCluster(s, p, s.length);
    if (width(s.substring(0, q)) > width64) {
      break;
    }
    fit = q;
    p = q;
  }
  return fit;
}

/**
 * `wrapAt(s, width64, width)`: where to cut `s` for a single ellipsised line.
 *
 * The one-row wrap is preferred, because it breaks at a space. It is only
 * rejected when the rest of the string — after skipping the spaces that follow
 * the break — would still not fit, which means the break bought nothing and a
 * mid-word cut is better.
 */
export function wrapAt(s: string, width64: number, width: (t: string) => number): number {
  const rows = wrapRanges(s, width64, 1,
    (b: number, e: number): number => width(s.substring(b, e)),
    (p: number, e: number): number => nextCluster(s, p, e));
  const line = rows.length > 0 ? s.substring(rows[0][0], rows[0][1]) : '';
  const k = line.length;
  if (k > 0 && k < s.length && s.startsWith(line)) {
    let r: number | null = null;
    for (let j = k; j < s.length; j++) {
      if (s.charAt(j) !== ' ') {
        r = j;
        break;
      }
    }
    if (r === null || width(s.substring(r)) <= width64) {
      return k;
    }
  }
  return fitPrefix(s, width64, width);
}
