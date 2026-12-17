// Ported from kit/kit/.../kit/saver/SaverWords.kt + kit/screens/.../saver/SaverWordsFeed.kt
// (GPL-3.0-or-later): how lyrics / queue lines are fed to the saver lanes —
// the line list, start-line lookup, dedupe, long-line cutting and the
// `Src.First` initial echo of the nearest title.
//
// Index units: the Kotlin works on UTF-8 bytes; this port uses UTF-16 code
// units throughout (same as Saver.ets spans), so `stripped`/`plain`/`bare`
// work on strings and `byte` offsets are char indices.

import { charCount } from '../text/GlyphRun';
import { LyricsModel } from '../np/LyricsModel';
import { LrcLine } from '../np/Lrc';

export const WORD_SLACK_MS: number = 250;
export const SW_TRIES: number = 4;
export const SW_OPENER_MIN: number = 4;
const INITIAL_PASSES: number = 2;
const LINE_PASSES: number = 2;
const PARA_MAX: number = 1024;

export class SaverWord {
  readonly byte: number;
  readonly ms: number;

  constructor(byte: number, ms: number) {
    this.byte = byte;
    this.ms = ms;
  }
}

export class SaverWords {
  readonly lines: string[];
  readonly ms: number[];
  readonly dur: number;
  readonly ends: number[];
  readonly words: SaverWord[][];

  constructor(lines: string[], ms: number[], dur: number,
    ends: number[] = [], words: SaverWord[][] = []) {
    this.lines = lines;
    this.ms = ms;
    this.dur = dur;
    this.ends = ends;
    this.words = words;
  }
}

/** SaverWords.startLine: the line that is showing at position `p` (ms). */
export function startLine(w: SaverWords, p: number): number {
  const n = w.lines.length;
  if (n <= 0) {
    return -1;
  }
  let i = 0;
  if (p >= 0 && w.ms.length > 0) {
    let lo = 0;
    let hi = w.ms.length;
    while (lo < hi) {
      const mid = (lo + hi) >> 1;
      if (w.ms[mid] <= p) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    i = Math.max(0, lo - 1);
  } else if (p >= 0 && w.dur > 0) {
    i = Math.min(n - 1, Math.max(0, Math.floor(p * n / w.dur)));
  }
  i = Math.min(i, n - 1);
  for (let k = 0; k < n; k++) {
    const j = (i + k) % n;
    if (!saverBare(w.lines[j])) {
      return j;
    }
  }
  return -1;
}

// ---- SaverChars.kt predicates ------------------------------------------

const IDEO_SPACE: number = 0x3000;
const NBSP: number = 0xA0;

export function swBlankCp(c: number): boolean {
  return c === 0x20 || c === 0x09 || c === IDEO_SPACE;
}

export function swCjkCp(c: number): boolean {
  return (c >= 0x1100 && c <= 0x11FF) || (c >= 0x2E80 && c <= 0x9FFF) ||
    (c >= 0xAC00 && c <= 0xD7AF) || (c >= 0xF900 && c <= 0xFAFF) ||
    (c >= 0xFF00 && c <= 0xFFEF) || (c >= 0x20000 && c <= 0x3FFFF);
}

export function swPhraseCp(c: number): boolean {
  return c === 0x2C || c === 0x3B || c === 0x3001 || c === 0x3002 || c === 0xFF0C || c === 0xFF01 || c === 0xFF1F;
}

/** SaverChars.leadCp: opening punctuation and blanks that cannot start a word. */
export function swLeadCp(c: number): boolean {
  return swBlankCp(c) || c === NBSP || (c >= 0x21 && c <= 0x2F) || (c >= 0x3A && c <= 0x40) ||
    (c >= 0x5B && c <= 0x60) || (c >= 0x7B && c <= 0x7E) || (c >= 0x2018 && c <= 0x201F) ||
    (c >= 0x3008 && c <= 0x3011) || c === 0xFF08 || c === 0xFF09 || c === 0x266A;
}

/** SaverChars.stopCp: sentence punctuation that `plain` may strip. */
export function swStopCp(c: number): boolean {
  return c === 0x2C || c === 0x2E || c === 0x3B || c === 0x3A || c === 0x3F || c === 0x21 ||
    c === 0x22 || c === 0x27 || c === 0xAB || c === 0xBB || (c >= 0x2018 && c <= 0x201F) || c === 0x2026;
}

/** SaverChars.cjkStop: CJK punctuation that `plain` always drops. */
export function swCjkStop(c: number): boolean {
  return c === 0x3001 || c === 0x3002 || (c >= 0x300C && c <= 0x300F) || c === 0xFF01 ||
    c === 0xFF0C || c === 0xFF0E || c === 0xFF1A || c === 0xFF1B || c === 0xFF1F;
}

/** SaverChars.stripped: trim chars <= space. */
export function saverStripped(v: string): string {
  let a = 0;
  let z = v.length;
  while (a < z && v.charCodeAt(a) <= 0x20) {
    a++;
  }
  while (z > a && v.charCodeAt(z - 1) <= 0x20) {
    z--;
  }
  return v.substring(a, z);
}

/** SaverChars.bare: blank, or a `[credit]` line. */
export function saverBare(v: string): boolean {
  const t = saverStripped(v);
  return t.length === 0 || (t.length >= 2 && t.charAt(0) === '[' && t.indexOf(']') === t.length - 1);
}

/** SaverChars.plain: drop CJK stops and edge sentence punctuation. */
export function saverPlain(v: string): string {
  const cps: number[] = [];
  let i = 0;
  while (i < v.length) {
    const c = v.codePointAt(i);
    const cp = c === undefined ? 0 : c;
    cps.push(cp);
    i += charCount(v, i);
  }
  const edge = (k: number): boolean => k >= cps.length || swBlankCp(cps[k]) || cps[k] === NBSP || swCjkCp(cps[k]);
  let out = '';
  for (let k = 0; k < cps.length; k++) {
    const c = cps[k];
    if (swCjkStop(c)) {
      continue;
    }
    if (swStopCp(c)) {
      let a = k;
      let z = k;
      while (a > 0 && swStopCp(cps[a - 1])) {
        a--;
      }
      while (z + 1 < cps.length && swStopCp(cps[z + 1])) {
        z++;
      }
      if (a === 0 || edge(a - 1) || edge(z + 1)) {
        continue;
      }
    }
    if (c === 0x20 && (out.length === 0 || out.charAt(out.length - 1) === ' ')) {
      continue;
    }
    out += String.fromCodePoint(c);
  }
  while (out.length > 0 && out.charAt(out.length - 1) === ' ') {
    out = out.substring(0, out.length - 1);
  }
  return out;
}

/** SaverChars.rtl: first strong character is right-to-left. */
export function saverRtl(s: string): boolean {
  let i = 0;
  while (i < s.length) {
    const c = s.codePointAt(i);
    const cp = c === undefined ? 0 : c;
    i += charCount(s, i);
    if ((cp >= 0x41 && cp <= 0x5A) || (cp >= 0x61 && cp <= 0x7A) ||
      (cp >= 0xC0 && cp <= 0x2B8)) {
      return false;
    }
    if ((cp >= 0x590 && cp <= 0x8FF) || (cp >= 0xFB1D && cp <= 0xFEFF)) {
      return true;
    }
  }
  return false;
}

/** SaverChars.bounded: cap a paragraph to PARA_MAX characters from one end. */
export function saverBounded(v: string, head: boolean): string {
  if (v.length <= PARA_MAX) {
    return v;
  }
  return head ? v.substring(0, PARA_MAX) : v.substring(v.length - PARA_MAX);
}

/** SaverChars.clusters: non-blank code points in [from, to). */
export function saverClusters(s: string, from: number, to: number): number {
  let n = 0;
  let at = from;
  while (at < to && at < s.length) {
    const c = s.codePointAt(at);
    const cp = c === undefined ? 0 : c;
    if (!swBlankCp(cp)) {
      n++;
    }
    at += charCount(s, at);
  }
  return n;
}

/**
 * SaverWords.initial: the first ink-bearing cluster of `s` (skipping leading
 * punctuation on pass 0). `inked` reports whether a candidate has ink.
 */
export function saverInitial(s: string, inked: (c: string) => boolean): string {
  for (let pass = 0; pass < INITIAL_PASSES; pass++) {
    let at = 0;
    let tries = 0;
    while (at < s.length && tries < SW_TRIES) {
      const next = at + charCount(s, at);
      const c = s.codePointAt(at);
      if (pass !== 0 || !swLeadCp(c === undefined ? 0 : c)) {
        tries++;
        const sub = s.substring(at, next);
        if (inked(sub)) {
          return sub;
        }
      }
      at = next;
    }
  }
  return '';
}

// ---- SaverWordsFeed.kt --------------------------------------------------

/** saverWordsOf: the lines the saver may show for the current track. */
export function saverWordsOf(m: LyricsModel, track: number | null, variant: boolean,
  on: boolean, dur: number): SaverWords | null {
  if (!on || !m.read(track, variant)) {
    return null;
  }
  if (m.lines.length > 0) {
    const lines: string[] = [];
    const ms: number[] = [];
    const ends: number[] = [];
    const words: SaverWord[][] = [];
    for (let i = 0; i < m.lines.length; i++) {
      const l: LrcLine = m.lines[i];
      lines.push(l.text);
      ms.push(l.ms);
      ends.push(l.endMs);
      const ws: SaverWord[] = [];
      for (let k = 0; k < l.words.length; k++) {
        ws.push(new SaverWord(l.words[k].byte, l.words[k].ms));
      }
      words.push(ws);
    }
    return new SaverWords(lines, ms, dur, ends, words);
  }
  if (m.plain.length > 0) {
    return new SaverWords(m.plain.slice(), [], dur);
  }
  return null;
}

/**
 * SaverWordsFeed: rebuilds SaverWords only when the key (on/track/lines/plain/
 * duration) changed. `of` returns undefined while the key is unchanged.
 */
export class SaverWordsFeed {
  private have: boolean = false;
  private on: boolean = false;
  private track: number | null = null;
  private lines: LrcLine[] | null = null;
  private plain: string[] | null = null;
  private dur: number = -1;

  of(m: LyricsModel, track: number | null, variant: boolean, on: boolean,
    dur: number): SaverWords | null | undefined {
    const read = on && m.read(track, variant);
    if (this.have && read === this.on && track === this.track && m.lines === this.lines
      && m.plain === this.plain && dur === this.dur) {
      return undefined;
    }
    this.have = true;
    this.on = read;
    this.track = track;
    this.lines = m.lines;
    this.plain = m.plain;
    this.dur = dur;
    return saverWordsOf(m, track, variant, on, dur);
  }
}