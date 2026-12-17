// Ported from kit/kit/.../kit/saver/mv/MvPlan.kt (GPL-3.0-or-later):
// turns SaverWords into the MV line plan — grouped lines, timing holds/gaps,
// chorus detection, section cuts and per-line reveal timings.

import { Tok } from '../../../gen/Tok';
import { charCount } from '../../text/GlyphRun';
import { SaverWords } from '../SaverWords';
import {
  saverStripped,
  swBlankCp,
  swCjkCp,
  swCjkStop,
  swPhraseCp,
  swStopCp
} from '../SaverWords';

const HIRAGANA: number = 0x3041;
const HIRAGANA_END: number = 0x309F;
const KATAKANA: number = 0x30A1;
const KATAKANA_END: number = 0x30FF;
const KATAKANA_EXT: number = 0x31F0;
const KATAKANA_EXT_END: number = 0x31FF;
const HALF_KANA: number = 0xFF66;
const HALF_KANA_END: number = 0xFF9F;
const RUN_MIN: number = 2;
const SPLIT_MIN: number = 4;
const TWO: number = 2;

const gapMs: number = Tok.motion_mvGap;
const openMs: number = Tok.motion_mvOpen;
const denseMs: number = Tok.motion_mvDense;
const staggerMs: number = Tok.motion_mvStagger;
const leadTypeMs: number = Tok.motion_mvLeadType;
const scatterMoveMs: number = Tok.motion_mvScatterMove;
const leadStepMs: number = Tok.motion_mvLeadStep;
export const mvSmallInMs: number = Tok.motion_mvSmallIn;
export const mvWordFadeMs: number = Tok.motion_saverWordFadeIn;
const spread: number = Tok.mvSpread;
const denseSpread: number = Tok.mvDenseSpread;
const chorusRun: number = Tok.mvChorusRun;
export const mvOutMs: number = Tok.motion_mvOut;
export const mvOverlapMs: number = Tok.motion_mvOverlap;

export class MvKind {
  static readonly Vert: number = 0;
  static readonly Lead: number = 1;
  static readonly Big: number = 2;
  static readonly Small: number = 3;
}

export class MvLine {
  ms: number;
  hold: number = 0;
  sung: number = 0;
  reveal: number = 0;
  main: number = -1;
  sub: number = -1;
  pair: number = -1;
  kind: number = MvKind.Small;
  chorus: boolean = false;
  entry: boolean = false;
  gap: boolean = false;
  blank: boolean = true;
  cut: boolean = false;
  half: boolean = false;

  constructor(ms: number) {
    this.ms = ms;
  }
}

export class MvSpan {
  a: number;
  b: number;

  constructor(a: number, b: number) {
    this.a = a;
    this.b = b;
  }
}

export class MvPlan {
  lines: MvLine[] = [];
  of: number[] = [];
  gaps: MvSpan[] = [];
  sections: number[] = [];
  chorus: boolean[] = [];
  median: number = 0;
  end: number = 0;
  first: number = -1;
  last: number = -1;
  dense: boolean = false;
  kana: boolean = false;
}

export function mvKana(s: string): boolean {
  let i = 0;
  while (i < s.length) {
    const c = s.codePointAt(i);
    const cp = c === undefined ? 0 : c;
    i += charCount(s, i);
    if ((cp >= HIRAGANA && cp <= HIRAGANA_END) || (cp >= KATAKANA && cp <= KATAKANA_END)
      || (cp >= KATAKANA_EXT && cp <= KATAKANA_EXT_END) || (cp >= HALF_KANA && cp <= HALF_KANA_END)) {
      return true;
    }
  }
  return false;
}

export function mvNorm(v: string): string {
  let out = '';
  let space = false;
  const t = saverStripped(v);
  for (let i = 0; i < t.length; i++) {
    const ch = t.charCodeAt(i);
    if (ch <= 0x20) {
      space = true;
      continue;
    }
    if (space && out.length > 0) {
      out += ' ';
    }
    space = false;
    out += (ch >= 0x41 && ch <= 0x5A) ? String.fromCharCode(ch + 32) : String.fromCharCode(ch);
  }
  return out;
}

/** MvPlan.mvCut: the best cut index for a line (edge nearest the middle). */
export function mvCut(s: string): number {
  const len = s.length;
  let best = 0;
  let mid = 0;
  let cost = Number.MAX_VALUE;
  let near = Number.MAX_VALUE;
  let prev = 0;
  let prevCjk = false;
  let p = 0;
  while (p < len) {
    const at = p;
    const c = s.codePointAt(p);
    const cp = c === undefined ? 0 : c;
    p += charCount(s, p);
    const cjk = swCjkCp(cp);
    const d = Math.abs(at * TWO - len);
    if (at > 0 && !swBlankCp(cp)) {
      if (d < near) {
        near = d;
        mid = at;
      }
      const edge = swBlankCp(prev) || swPhraseCp(prev) || swCjkStop(prev) || swStopCp(prev) || cjk !== prevCjk;
      if (edge && d < cost) {
        cost = d;
        best = at;
      }
    }
    prev = cp;
    prevCjk = cjk;
  }
  return best !== 0 ? best : mid;
}

/** MvPlan.mvBytes: char offsets of non-blank code points. */
export function mvBytes(t: string): number[] {
  const out: number[] = [];
  let p = 0;
  while (p < t.length) {
    const cp = t.codePointAt(p);
    const c = cp === undefined ? 0 : cp;
    if (!swBlankCp(c)) {
      out.push(p);
    }
    p += charCount(t, p);
  }
  return out;
}

export function mvStagger(w: SaverWords, l: MvLine, kind: number, main: number,
  bytes: number[], dense: boolean, median: number): number[] {
  const at: number[] = [];
  for (let i = 0; i < bytes.length; i++) {
    at.push(0);
  }
  if (bytes.length === 0) {
    return at;
  }
  const order: number[] = [];
  for (let i = 0; i < bytes.length; i++) {
    order.push(i);
  }
  order.sort((a: number, b: number): number => bytes[a] - bytes[b]);
  const step = kind === MvKind.Lead ? leadTypeMs : staggerMs;
  const ws = main >= 0 && main < w.words.length ? w.words[main] : [];
  if (ws.length > 0) {
    const of: number[] = [];
    const count: number[] = [];
    const seen: number[] = [];
    for (let i = 0; i < bytes.length; i++) {
      of.push(0);
    }
    for (let i = 0; i < ws.length; i++) {
      count.push(0);
      seen.push(0);
    }
    for (let k = 0; k < order.length; k++) {
      let c = 0;
      while (c + 1 < ws.length && ws[c + 1].byte <= bytes[order[k]]) {
        c++;
      }
      of[order[k]] = c;
      count[c]++;
    }
    const tail = l.gap ? l.sung : l.hold;
    for (let k = 0; k < order.length; k++) {
      const c = of[order[k]];
      const span = Math.max(0, (c + 1 < ws.length ? ws[c + 1].ms : tail) - ws[c].ms);
      at[order[k]] = ws[c].ms + (seen[c]++) * Math.min(step, Math.floor(span / count[c]));
    }
    return at;
  }
  const sung = l.gap ? (median > 0 ? Math.min(l.sung, median) : l.sung) : l.hold;
  const reach = Math.floor(sung * (dense ? denseSpread : spread) + 0.5);
  const gap = order.length > 1 ? Math.min(step, Math.floor(reach / (order.length - 1))) : 0;
  for (let k = 0; k < order.length; k++) {
    at[order[k]] = k * gap;
  }
  return at;
}

export function mvReveal(kind: number, last: number): number {
  if (kind === MvKind.Vert) {
    return last + scatterMoveMs;
  }
  if (kind === MvKind.Lead) {
    return last + TWO * leadStepMs;
  }
  if (kind === MvKind.Small) {
    return last + mvSmallInMs;
  }
  return last + mvWordFadeMs;
}

export function mvPlan(w: SaverWords): MvPlan {
  const p = new MvPlan();
  const n = w.lines.length;
  if (n <= 0 || w.ms.length !== n) {
    return p;
  }
  const of: number[] = [];
  for (let i = 0; i < n; i++) {
    of.push(-1);
  }
  p.of = of;
  let i = 0;
  while (i < n) {
    const l = new MvLine(w.ms[i]);
    let j = i + 1;
    while (j < n && w.ms[j] === l.ms) {
      j++;
    }
    for (let k = i; k < j; k++) {
      if (saverStripped(w.lines[k]).length === 0) {
        continue;
      }
      if (l.main < 0) {
        l.main = k;
      } else if (l.sub < 0) {
        l.sub = k;
      }
    }
    l.blank = l.main < 0;
    if (l.blank) {
      l.main = i;
    }
    for (let k = i; k < j; k++) {
      p.of[k] = p.lines.length;
    }
    p.lines.push(l);
    i = j;
  }
  const gap = gapMs;
  const m = p.lines.length;
  p.end = Math.max(w.dur, p.lines[m - 1].ms + gap);
  if (p.lines[0].ms > gap) {
    p.gaps.push(new MvSpan(0, p.lines[0].ms));
  }
  for (let k = 0; k < m; k++) {
    const l = p.lines[k];
    const stamp = Math.max(1, (k + 1 < m ? p.lines[k + 1].ms : p.end) - l.ms);
    let next = p.end;
    let q = k + 1;
    while (q < m && next === p.end) {
      if (!p.lines[q].blank) {
        next = p.lines[q].ms;
      }
      q++;
    }
    const end = (l.blank || l.main >= w.ends.length) ? -1 : w.ends[l.main];
    l.gap = !l.blank && next - l.ms > gap;
    l.hold = end >= 0 ? Math.min(Math.max(end, 1), stamp) : stamp;
    l.sung = l.blank ? 0 : (l.gap && end < 0 ? Math.min(stamp, Math.floor(gap / TWO)) : l.hold);
    if (l.gap) {
      p.gaps.push(new MvSpan(l.ms + l.sung, next));
    }
    if (!l.blank) {
      if (p.first < 0) {
        p.first = k;
      }
      p.last = k;
    }
  }
  const spans: MvSpan[] = [];
  for (let gi = 0; gi < p.gaps.length; gi++) {
    const s = p.gaps[gi];
    if (p.first < 0 || s.a <= p.lines[p.first].ms) {
      continue;
    }
    if (spans.length > 0 && s.a <= spans[spans.length - 1].b) {
      spans[spans.length - 1].b = Math.max(spans[spans.length - 1].b, s.b);
    } else {
      spans.push(new MvSpan(s.a, s.b));
    }
  }
  p.gaps = spans;
  const key: string[] = [];
  for (let k = 0; k < m; k++) {
    key.push(p.lines[k].blank ? '' : mvNorm(w.lines[p.lines[k].main]));
  }
  const run = Math.max(RUN_MIN, chorusRun);
  for (let a = 0; a < m; a++) {
    let b = a + 1;
    while (b < m && key[a].length > 0) {
      let len = 0;
      while (b + len < m && a + len < b && key[a + len].length > 0 && key[a + len] === key[b + len]) {
        len++;
      }
      let keys = 1;
      for (let k = 1; k < len; k++) {
        if (key[a + k] !== key[a]) {
          keys++;
        }
      }
      if (len >= run && keys >= TWO) {
        for (let k = 0; k < len; k++) {
          p.lines[a + k].chorus = true;
          p.lines[b + k].chorus = true;
        }
      }
      b++;
    }
  }
  const deltas: number[] = [];
  let was = false;
  let after = true;
  let prev = -1;
  p.sections.push(0);
  for (let k = 0; k < m; k++) {
    const l = p.lines[k];
    if (l.blank) {
      after = after || l.gap;
      continue;
    }
    l.entry = l.chorus && (!was || after);
    if (prev >= 0 && (l.chorus !== was || after)) {
      p.sections.push(l.ms);
    }
    if (prev >= 0 && !after) {
      deltas.push(l.ms - p.lines[prev].ms);
    }
    was = l.chorus;
    after = l.gap;
    prev = k;
  }
  const seenSec: number[] = [];
  for (let k = 0; k < p.sections.length; k++) {
    if (seenSec.indexOf(p.sections[k]) < 0) {
      seenSec.push(p.sections[k]);
    }
  }
  seenSec.sort((a: number, b: number): number => a - b);
  p.sections = seenSec;
  for (let gi = 0; gi < p.gaps.length; gi++) {
    const s = p.gaps[gi];
    const at = mvLineFrom(p, s.b);
    if (s.b < p.end && at < m && p.lines[at].ms === s.b) {
      p.lines[at].cut = !p.lines[at].entry;
    }
  }
  if (p.first >= 0 && p.lines[p.first].ms > openMs) {
    p.lines[p.first].cut = !p.lines[p.first].entry;
  }
  for (let si = 0; si < p.sections.length; si++) {
    const a = p.sections[si];
    let at: MvLine | null = null;
    for (let k = 0; k < m; k++) {
      if (!p.lines[k].blank && p.lines[k].ms >= a) {
        at = p.lines[k];
        break;
      }
    }
    if (at !== null && a > 0) {
      at.cut = !at.entry;
    }
    p.chorus.push(at !== null && at.chorus);
  }
  let s = 0;
  while (s < p.sections.length) {
    if (!p.chorus[s]) {
      s++;
      continue;
    }
    const to = s + 1 < p.sections.length ? p.sections[s + 1] : Number.MAX_VALUE;
    const seq: number[] = [];
    for (let k = 0; k < m; k++) {
      if (!p.lines[k].blank && p.lines[k].ms >= p.sections[s] && p.lines[k].ms < to) {
        seq.push(k);
      }
    }
    if (seq.length < SPLIT_MIN) {
      s++;
      continue;
    }
    const l = p.lines[seq[Math.floor(seq.length / TWO)]];
    l.entry = true;
    l.half = true;
    p.sections.splice(s + 1, 0, l.ms);
    p.chorus.splice(s + 1, 0, true);
    s += TWO;
  }
  if (deltas.length > 0) {
    const sorted = deltas.slice();
    sorted.sort((a: number, b: number): number => a - b);
    p.median = sorted[Math.floor(sorted.length / TWO)];
  }
  p.dense = p.median > 0 && p.median < denseMs;
  for (let k = 0; k < m; k++) {
    const l = p.lines[k];
    if (!l.blank && ((l.main >= 0 && mvKana(w.lines[l.main])) || (l.sub >= 0 && mvKana(w.lines[l.sub])))) {
      p.kana = true;
    }
  }
  for (let k = 0; k < m; k++) {
    const l = p.lines[k];
    if (!l.blank) {
      l.kind = l.chorus ? MvKind.Big : MvKind.Small;
    }
  }
  for (let k = 0; k < m; k++) {
    const l = p.lines[k];
    if (l.blank) {
      continue;
    }
    const at = mvStagger(w, l, l.kind, l.main, mvBytes(w.lines[l.main]), p.dense, p.median);
    let last = 0;
    for (let kk = 0; kk < at.length; kk++) {
      if (at[kk] > last) {
        last = at[kk];
      }
    }
    l.reveal = mvReveal(l.kind, last);
  }
  return p;
}

export function mvLineFrom(p: MvPlan, ms: number): number {
  let lo = 0;
  let hi = p.lines.length;
  while (lo < hi) {
    const mid = (lo + hi) >>> 1;
    if (p.lines[mid].ms < ms) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  return lo;
}

export function mvLineAt(p: MvPlan, pos: number): number {
  let lo = 0;
  let hi = p.lines.length;
  while (lo < hi) {
    const mid = (lo + hi) >>> 1;
    if (pos < p.lines[mid].ms) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  return lo - 1;
}

export function mvOffIn(p: MvPlan, i: number): number {
  const l = p.lines[i];
  if (l.pair > i) {
    return mvOffIn(p, l.pair);
  }
  if (l.gap || i + 1 >= p.lines.length) {
    return l.ms + l.sung;
  }
  const n = p.lines[i + 1];
  return n.blank ? n.ms : Math.max(l.ms, n.ms + mvOverlapMs - mvOutMs);
}