// Ported 1:1 from kit/core/.../core/Lrc.kt (GPL-3.0-or-later).
//
// Fidelity notes. The parser works on raw bytes throughout, so this port keeps
// `number[]` byte arrays rather than JS strings: Kotlin's `String.toByteArray()`
// and `decode()` disagree about malformed UTF-8, and the reference output shows
// exactly what each does (latin1 fallback, U+FFFD for a broken sequence). Every
// Long here stays well inside the double-safe range, and integer division is
// truncating, so `Math.trunc` stands in for Kotlin's `/` on Long.

export const LRC_CAP = 64 << 10;
export const LRC_LINE_MAX = 4096;
export const LRC_MAX_STAMP_MS = 100 * 3600 * 1000;
const MAX_OFFSET_MS = 3600 * 1000;
const MAX_LINES = 1024;
const SPACE = 0x20;
const TAB = 0x09;
const CR = 0x0d;
const LF = 0x0a;
const OPEN = 0x5b;
const CLOSE = 0x5d;
const LT = 0x3c;
const GT = 0x3e;
const COLON = 0x3a;
const DOT = 0x2e;
const BAD = 0xfffd;
const WORD = 8;

/** `Lrc.Have`. */
export const HAVE_NONE = 0;
export const HAVE_SYNCED = 1;
export const HAVE_PLAIN = 2;

/** `Lrc.Word`: a byte offset into the line text and the word's relative ms. */
export class LrcWord {
  readonly byte: number;
  readonly ms: number;

  constructor(byte: number, ms: number) {
    this.byte = byte;
    this.ms = ms;
  }
}

/** `Lrc.Line`. */
export class LrcLine {
  ms: number;
  readonly text: string;
  readonly words: LrcWord[];
  readonly endMs: number;

  constructor(ms: number, text: string, words: LrcWord[], endMs: number) {
    this.ms = ms;
    this.text = text;
    this.words = words;
    this.endMs = endMs;
  }

  copy(ms: number, words: LrcWord[], endMs: number): LrcLine {
    return new LrcLine(ms, this.text, words, endMs);
  }
}

/** `Lrc.Parsed`. */
export class LrcParsed {
  readonly lines: LrcLine[];
  readonly plain: string[];

  constructor(lines: LrcLine[], plain: string[]) {
    this.lines = lines;
    this.plain = plain;
  }

  get have(): number {
    if (this.lines.length > 0) {
      return HAVE_SYNCED;
    }
    return this.plain.length > 0 ? HAVE_PLAIN : HAVE_NONE;
  }
}

function haveName(h: number): string {
  return h === HAVE_SYNCED ? 'Synced' : (h === HAVE_PLAIN ? 'Plain' : 'None');
}

/** `Bytes`: a window onto a byte array, always read as unsigned. */
class Bytes {
  readonly b: number[];
  readonly from: number;
  readonly to: number;

  constructor(b: number[], from: number, to: number) {
    this.b = b;
    this.from = from;
    this.to = to;
  }

  get size(): number {
    return this.to - this.from;
  }

  at(i: number): number {
    return this.b[this.from + i] & 0xff;
  }

  sub(a: number, z: number = this.size): Bytes {
    return new Bytes(this.b, this.from + a, this.from + Math.min(z, this.size));
  }

  indexOf(c: number, start: number = 0): number {
    for (let i = start; i < this.size; i++) {
      if (this.at(i) === c) {
        return i;
      }
    }
    return -1;
  }

  text(): string {
    return decode(this.b, this.from, this.to);
  }

  trim(): Bytes {
    let a = 0;
    let z = this.size;
    while (a < z && this.at(a) <= SPACE) {
      a++;
    }
    while (z > a && this.at(z - 1) <= SPACE) {
      z--;
    }
    return this.sub(a, z);
  }
}

function digits(s: Bytes, lo: number, hi: number): number | null {
  if (s.size < lo || s.size > hi) {
    return null;
  }
  let v = 0;
  for (let i = 0; i < s.size; i++) {
    const c = s.at(i);
    if (c < 0x30 || c > 0x39) {
      return null;
    }
    v = v * 10 + (c - 0x30);
  }
  return v;
}

function stamp(t: Bytes): number | null {
  const c = t.indexOf(COLON);
  if (c < 0) {
    return null;
  }
  const rest = t.sub(c + 1);
  let f = -1;
  for (let i = 0; i < rest.size; i++) {
    if (rest.at(i) === DOT || rest.at(i) === COLON) {
      f = i;
      break;
    }
  }
  const m = digits(t.sub(0, c), 1, 4);
  if (m === null) {
    return null;
  }
  const s = digits(f < 0 ? rest : rest.sub(0, f), 1, 2);
  if (s === null) {
    return null;
  }
  if (s >= 60) {
    return null;
  }
  let frac = 0;
  if (f >= 0) {
    const fs = rest.sub(f + 1);
    const d = digits(fs, 1, 3);
    if (d === null) {
      return null;
    }
    frac = d;
    for (let k = fs.size; k < 3; k++) {
      frac *= 10;
    }
  }
  return (m * 60 + s) * 1000 + frac;
}

function offset(t: Bytes): number | null {
  if (t.size < 7) {
    return null;
  }
  const want = 'offset:';
  for (let i = 0; i < 7; i++) {
    const c = t.at(i);
    const low = (c >= 0x41 && c <= 0x5a) ? c + 32 : c;
    if (low !== want.charCodeAt(i)) {
      return null;
    }
  }
  let v = t.sub(7);
  while (v.size > 0 && v.at(0) === SPACE) {
    v = v.sub(1);
  }
  const neg = v.size > 0 && v.at(0) === 0x2d;
  if (v.size > 0 && (v.at(0) === 0x2d || v.at(0) === 0x2b)) {
    v = v.sub(1);
  }
  const n = digits(v, 1, 7);
  if (n === null) {
    return null;
  }
  const r = neg ? -n : n;
  return Math.min(Math.max(r, -MAX_OFFSET_MS), MAX_OFFSET_MS);
}

function idTag(t: Bytes): boolean {
  const c = t.indexOf(COLON);
  if (c <= 0) {
    return false;
  }
  for (let i = 0; i < c; i++) {
    const x = t.at(i);
    if (!(x >= 0x41 && x <= 0x5a) && !(x >= 0x61 && x <= 0x7a)) {
      return false;
    }
  }
  return true;
}

/** `next`: one UTF-8 sequence starting at `at`, or BAD. */
function nextSeq(b: number[], at: number): number[] {
  let p = at;
  let c = b[p++] & 0xff;
  if (c >= 0xf8 || (c >= 0x80 && c < 0xc0)) {
    return [BAD, p];
  }
  let n = 0;
  if (c >= 0xf0) {
    c = c & 0x07;
    n = 3;
  } else if (c >= 0xe0) {
    c = c & 0x0f;
    n = 2;
  } else if (c >= 0xc0) {
    c = c & 0x1f;
    n = 1;
  }
  while (n > 0) {
    if (p >= b.length || (b[p] & 0xc0) !== 0x80) {
      c = BAD;
      break;
    }
    c = (c << 6) | (b[p++] & 0x3f);
    n--;
  }
  return [c, p];
}

function utf8Valid(b: number[]): boolean {
  let i = 0;
  while (i < b.length) {
    if ((b[i] & 0x80) === 0) {
      i++;
      continue;
    }
    const before = i;
    const r = nextSeq(b, i);
    i = r[1];
    const replacement = b.length - before >= 3 && b[before] === 0xef && b[before + 1] === 0xbf
      && b[before + 2] === 0xbd;
    if (r[0] === BAD && !replacement) {
      return false;
    }
  }
  return true;
}

function latin1ToUtf8(b: number[]): number[] {
  const out: number[] = [];
  for (let i = 0; i < b.length; i++) {
    const c = b[i] & 0xff;
    if (c === 0) {
      break;
    }
    if (c < 0x80) {
      out.push(c);
    } else {
      out.push(0xc0 | (c >> 6));
      out.push(0x80 | (c & 0x3f));
    }
  }
  return out;
}

/**
 * `decode`: lenient UTF-8 decoding. A malformed sequence becomes U+FFFD; this
 * is what the reference output for "bad-utf8" shows (`[C3 28]` -> `Ã(`).
 */
export function decode(b: number[], from: number, to: number): string {
  let out = '';
  let i = from;
  while (i < to) {
    const c = b[i++] & 0xff;
    if (c < 0x80) {
      out += String.fromCharCode(c);
      continue;
    }
    let need = 0;
    let cp = 0;
    let lo = 0x80;
    let hi = 0xbf;
    if (c >= 0xc2 && c <= 0xdf) {
      need = 1;
      cp = c & 0x1f;
    } else if (c >= 0xe0 && c <= 0xef) {
      need = 2;
      cp = c & 0x0f;
      if (c === 0xe0) {
        lo = 0xa0;
      }
      if (c === 0xed) {
        hi = 0x9f;
      }
    } else if (c >= 0xf0 && c <= 0xf4) {
      need = 3;
      cp = c & 0x07;
      if (c === 0xf0) {
        lo = 0x90;
      }
      if (c === 0xf4) {
        hi = 0x8f;
      }
    } else {
      out += String.fromCharCode(BAD);
      continue;
    }
    while (need > 0) {
      const n = i < to ? (b[i] & 0xff) : -1;
      if (n < lo || n > hi) {
        break;
      }
      i++;
      cp = (cp << 6) | (n & 0x3f);
      lo = 0x80;
      hi = 0xbf;
      need--;
    }
    out += need > 0 ? String.fromCharCode(BAD) : String.fromCodePoint(cp);
  }
  return out;
}

/** The UTF-8 bytes of a JS string, matching `String.toByteArray(UTF_8)`. */
export function utf8Bytes(s: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < s.length; i++) {
    let c = s.charCodeAt(i);
    if (c >= 0xd800 && c <= 0xdbff && i + 1 < s.length) {
      const d = s.charCodeAt(i + 1);
      if (d >= 0xdc00 && d <= 0xdfff) {
        c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00);
        i++;
      }
    }
    if (c < 0x80) {
      out.push(c);
    } else if (c < 0x800) {
      out.push(0xc0 | (c >> 6), 0x80 | (c & 0x3f));
    } else if (c < 0x10000) {
      out.push(0xe0 | (c >> 12), 0x80 | ((c >> 6) & 0x3f), 0x80 | (c & 0x3f));
    } else {
      out.push(0xf0 | (c >> 18), 0x80 | ((c >> 12) & 0x3f), 0x80 | ((c >> 6) & 0x3f),
        0x80 | (c & 0x3f));
    }
  }
  return out;
}

function wordStamp(r: Bytes, at: number): number[] | null {
  const shut = r.at(at) === LT ? GT : CLOSE;
  let e = at + 1;
  while (e < r.size && ((r.at(e) >= 0x30 && r.at(e) <= 0x39) || r.at(e) === COLON || r.at(e) === DOT)) {
    e++;
  }
  if (e >= r.size || r.at(e) !== shut) {
    return null;
  }
  const ms = stamp(r.sub(at + 1, e));
  if (ms === null) {
    return null;
  }
  return [e + 1, ms];
}

class Stripped {
  readonly text: Bytes;
  readonly words: LrcWord[];
  readonly end: number;

  constructor(text: Bytes, words: LrcWord[], end: number) {
    this.text = text;
    this.words = words;
    this.end = end;
  }
}

/** `strip`: the line text with word stamps pulled out into per-word timings. */
function strip(s: Bytes, stamps: number[]): Stripped {
  const text: number[] = new Array(s.size).fill(0);
  const gap: number[] = new Array(s.size).fill(0);
  const bytes: number[] = [];
  const times: number[] = [];
  let n = 0;
  let g = 0;
  let first = -1;
  let last = -1;
  let pend = false;
  let k = 0;
  while (k < s.size && s.at(k) <= SPACE) {
    k++;
  }
  while (k < s.size) {
    const c = s.at(k);
    const w = (c === LT || c === OPEN) ? wordStamp(s, k) : null;
    if (w !== null) {
      if (first < 0) {
        first = w[1];
      }
      last = w[1];
      pend = true;
      k = w[0];
      continue;
    }
    if (c <= SPACE) {
      gap[g++] = c;
      k++;
      continue;
    }
    if (!pend) {
      for (let i = 0; i < g; i++) {
        text[n + i] = gap[i];
      }
      n += g;
    } else if (n > 0 && g > 0) {
      text[n++] = SPACE;
    }
    g = 0;
    if (pend) {
      bytes.push(n);
      times.push(last);
    }
    pend = false;
    text[n++] = c;
    k++;
  }
  const said = new Bytes(text, 0, n);
  if (first < 0) {
    return new Stripped(said, [], -1);
  }
  let base = -1;
  for (let i = 0; i < stamps.length; i++) {
    if (stamps[i] <= first && stamps[i] > base) {
      base = stamps[i];
    }
  }
  const from = base < 0 ? stamps[0] : base;
  const rel = (v: number): number => Math.min(Math.max(v - from, 0), 2147483647);
  let prev = 0;
  let at = 0;
  let to = 0;
  const words: LrcWord[] = [];
  for (let i = 0; i < bytes.length; i++) {
    prev = Math.max(prev, rel(times[i]));
    to += utf8Bytes(decode(text, at, bytes[i])).length;
    at = bytes[i];
    words.push(new LrcWord(to, prev));
  }
  return new Stripped(said, words, pend ? Math.max(prev, rel(last)) : -1);
}

/** `Lrc.parse`. */
export function lrcParse(p: number[]): LrcParsed {
  if (p.length > LRC_CAP) {
    return new LrcParsed([], []);
  }
  const skip = (p.length >= 3 && p[0] === 0xef && p[1] === 0xbb && p[2] === 0xbf) ? 3 : 0;
  const raw = p.slice(skip);
  const bytes = utf8Valid(raw) ? raw : latin1ToUtf8(raw);
  const text = new Bytes(bytes, 0, bytes.length);
  const out: LrcLine[] = [];
  const plain: string[] = [];
  let shift = 0;
  let a = 0;
  let kept = 0;
  while (a < text.size) {
    let b = a;
    while (b < text.size && text.at(b) !== CR && text.at(b) !== LF) {
      b++;
    }
    const line = text.sub(a, b);
    a = b >= text.size ? text.size
      : b + 1 + ((text.at(b) === CR && b + 1 < text.size && text.at(b + 1) === LF) ? 1 : 0);
    const stamps: number[] = [];
    let i = 0;
    while (i < line.size && (line.at(i) === SPACE || line.at(i) === TAB)) {
      i++;
    }
    let tags = 0;
    let ids = 0;
    while (i < line.size && line.at(i) === OPEN) {
      const e = line.indexOf(CLOSE, i);
      if (e < 0) {
        break;
      }
      const tag = line.sub(i + 1, e);
      const st = stamp(tag);
      i = e + 1;
      if (st !== null) {
        stamps.push(st);
        let j = i;
        while (j < line.size && line.at(j) <= SPACE) {
          j++;
        }
        const f = (j < line.size && line.at(j) === OPEN) ? line.indexOf(CLOSE, j) : -1;
        if (f >= 0 && stamp(line.sub(j + 1, f)) !== null) {
          i = j;
        }
      } else {
        const off = offset(tag);
        if (off !== null) {
          shift = off;
        }
      }
      tags++;
      if (idTag(tag)) {
        ids++;
      }
    }
    if (stamps.length === 0) {
      const rest = line.sub(i).trim();
      if ((rest.size > 0 || ids < tags || tags === 0) && plain.length < MAX_LINES) {
        plain.push((tags > 0 ? line.trim() : rest).text());
      }
      continue;
    }
    const s = strip(line.sub(i), stamps);
    const said = s.text.text();
    const cost = s.text.size + WORD * s.words.length;
    for (let v = 0; v < stamps.length; v++) {
      if (out.length >= MAX_LINES || kept + cost > LRC_CAP) {
        break;
      }
      kept += cost;
      out.push(new LrcLine(stamps[v], said, s.words, s.end));
    }
  }
  if (out.length > 0) {
    plain.length = 0;
  }
  while (plain.length > 0 && plain[plain.length - 1].length === 0) {
    plain.pop();
  }
  const first = plain.findIndex(t => t.length > 0);
  const lines = out.map(l => l.copy(Math.min(l.ms - shift, LRC_MAX_STAMP_MS), l.words, l.endMs));
  // sortedBy is stable, so equal stamps keep their parse order.
  const order = lines.map((_, i) => i);
  order.sort((x, y) => (lines[x].ms - lines[y].ms) || (x - y));
  const sorted = order.map(i => lines[i]);
  return new LrcParsed(sorted, first < 0 ? [] : plain.slice(first));
}

function rebase(l: LrcLine, by: number): LrcLine {
  const words: LrcWord[] = [];
  for (let i = 0; i < l.words.length; i++) {
    const w = l.words[i];
    if (w.ms + by >= 0) {
      words.push(new LrcWord(w.byte, Math.trunc(w.ms + by)));
    }
  }
  const end = l.endMs < 0 ? l.endMs : (l.endMs + by >= 0 ? Math.trunc(l.endMs + by) : -1);
  return l.copy(l.ms, words, end);
}

/** `Lrc.shift`: retime every line, rebasing word stamps that would go negative. */
export function lrcShift(lines: LrcLine[], ms: number): LrcLine[] {
  return lines.map(it => {
    const at = it.ms - ms;
    const l = it.copy(Math.min(Math.max(at, 0), LRC_MAX_STAMP_MS), it.words, it.endMs);
    return at < 0 ? rebase(l, at) : l;
  });
}

/** `Lrc.cut`: truncate to LINE_MAX bytes without splitting a UTF-8 sequence. */
export function lrcCut(text: string): string {
  const b = utf8Bytes(text);
  if (b.length <= LRC_LINE_MAX) {
    return text;
  }
  let n = LRC_LINE_MAX;
  while (n > 0 && (b[n] & 0xc0) === 0x80) {
    n--;
  }
  return decode(b, 0, n > 0 ? n : LRC_LINE_MAX);
}

/** The reference dump's `have=` name. */
export function lrcHaveName(p: LrcParsed): string {
  return haveName(p.have);
}
