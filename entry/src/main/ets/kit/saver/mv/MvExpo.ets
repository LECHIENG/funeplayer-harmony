// Ported from kit/kit/.../kit/saver/mv/MvExpo.kt (GPL-3.0-or-later):
// exposure ramps and the shot-dissolve clock. Entry lines flash up, gaps and
// cuts dip the exposure, and overlapping events are folded into one gain/lift
// pair scaled by the saver's calm alpha (`mvExpo`). `mvShotMix` produces the
// 0..256 dissolve weight `MvStage` uses when two shots overlap.

import { Tok } from '../../../gen/Tok';
import { MvPlan } from './MvPlan';

const FULL: number = 256;
const TWO: number = 2;
const NEWEST: number = 8;
const ENTRY: number = 0;
const GAP: number = 1;
const CUT: number = 2;
const GAP_END: number = 3;

class ExpoKey {
  at: number;
  gain: number;
  lift: number;

  constructor(at: number, gain: number, lift: number) {
    this.at = Math.round(at);
    this.gain = Math.round(gain * FULL);
    this.lift = Math.round(lift * FULL);
  }
}

const expoE: ExpoKey[] = [
  new ExpoKey(Tok.motion_mvExpoE1, Tok.mvExpoE1G, Tok.mvExpoE1L),
  new ExpoKey(Tok.motion_mvExpoE2, Tok.mvExpoE2G, Tok.mvExpoE2L),
  new ExpoKey(Tok.motion_mvExpoE3, Tok.mvExpoE3G, Tok.mvExpoE3L),
  new ExpoKey(Tok.motion_mvExpoE4, Tok.mvExpoE4G, Tok.mvExpoE4L),
  new ExpoKey(Tok.motion_mvExpoE5, Tok.mvExpoE5G, Tok.mvExpoE5L),
  new ExpoKey(Tok.motion_mvExpoE6, Tok.mvExpoE6G, Tok.mvExpoE6L),
  new ExpoKey(Tok.motion_mvExpoE7, Tok.mvExpoE7G, Tok.mvExpoE7L),
  new ExpoKey(Tok.motion_mvExpoE8, Tok.mvExpoE8G, Tok.mvExpoE8L),
  new ExpoKey(Tok.motion_mvExpoE9, Tok.mvExpoE9G, Tok.mvExpoE9L)
];
const expoS: ExpoKey[] = [
  new ExpoKey(Tok.motion_mvExpoS1, Tok.mvExpoS1G, Tok.mvExpoS1L),
  new ExpoKey(Tok.motion_mvExpoS2, Tok.mvExpoS2G, Tok.mvExpoS2L),
  new ExpoKey(Tok.motion_mvExpoS3, Tok.mvExpoS3G, Tok.mvExpoS3L),
  new ExpoKey(Tok.motion_mvExpoS4, Tok.mvExpoS4G, Tok.mvExpoS4L),
  new ExpoKey(Tok.motion_mvExpoS5, Tok.mvExpoS5G, Tok.mvExpoS5L),
  new ExpoKey(Tok.motion_mvExpoS6, Tok.mvExpoS6G, Tok.mvExpoS6L),
  new ExpoKey(Tok.motion_mvExpoS7, Tok.mvExpoS7G, Tok.mvExpoS7L),
  new ExpoKey(Tok.motion_mvExpoS8, Tok.mvExpoS8G, Tok.mvExpoS8L),
  new ExpoKey(Tok.motion_mvExpoS9, Tok.mvExpoS9G, Tok.mvExpoS9L),
  new ExpoKey(Tok.motion_mvExpoS10, Tok.mvExpoS10G, Tok.mvExpoS10L)
];
const expoC: ExpoKey[] = [
  new ExpoKey(Tok.motion_mvExpoC1, Tok.mvExpoC1G, Tok.mvExpoC1L),
  new ExpoKey(Tok.motion_mvExpoC2, Tok.mvExpoC2G, Tok.mvExpoC2L),
  new ExpoKey(Tok.motion_mvExpoC3, Tok.mvExpoC3G, Tok.mvExpoC3L),
  new ExpoKey(Tok.motion_mvExpoC4, Tok.mvExpoC4G, Tok.mvExpoC4L),
  new ExpoKey(Tok.motion_mvExpoC5, Tok.mvExpoC5G, Tok.mvExpoC5L),
  new ExpoKey(Tok.motion_mvExpoC6, Tok.mvExpoC6G, Tok.mvExpoC6L),
  new ExpoKey(Tok.motion_mvExpoC7, Tok.mvExpoC7G, Tok.mvExpoC7L),
  new ExpoKey(Tok.motion_mvExpoC8, Tok.mvExpoC8G, Tok.mvExpoC8L),
  new ExpoKey(Tok.motion_mvExpoC9, Tok.mvExpoC9G, Tok.mvExpoC9L)
];
const expoG: ExpoKey[] = [
  new ExpoKey(Tok.motion_mvExpoG1, Tok.mvExpoG1G, Tok.mvExpoG1L),
  new ExpoKey(Tok.motion_mvExpoG2, Tok.mvExpoG2G, Tok.mvExpoG2L),
  new ExpoKey(Tok.motion_mvExpoG3, Tok.mvExpoG3G, Tok.mvExpoG3L),
  new ExpoKey(Tok.motion_mvExpoG4, Tok.mvExpoG4G, Tok.mvExpoG4L),
  new ExpoKey(Tok.motion_mvExpoG5, Tok.mvExpoG5G, Tok.mvExpoG5L),
  new ExpoKey(Tok.motion_mvExpoG6, Tok.mvExpoG6G, Tok.mvExpoG6L),
  new ExpoKey(Tok.motion_mvExpoG7, Tok.mvExpoG7G, Tok.mvExpoG7L)
];
const kinds: ExpoKey[][] = [expoE, expoS, expoC, expoG];

const upMs: number = Tok.motion_mvFlashUp;
const holdMs: number = Tok.motion_mvFlashHold;
const mixMs: number = Math.max(1, Tok.motion_mvShotMix);
const inEMs: number = Tok.motion_mvShotInE;
const inSMs: number = Tok.motion_mvShotInS;
const cutMs: number = Tok.motion_mvCut;
export const mvSwapMs: number = Math.max(1, Math.floor(cutMs / 3)) + (cutMs - Math.floor(cutMs / 2));

export class MvExpo {
  gain: number = FULL;
  lift: number = 0;

  set(g: number, l: number): void {
    this.gain = g;
    this.lift = l;
  }
}

export class MvMixAt {
  at: number[] = [];
  from: number[] = [];
  pivot: number = -1;
  next: number = -1;
  until: number = -1;

  constructor() {
    for (let i = 0; i < NEWEST; i++) {
      this.at.push(0);
      this.from.push(0);
    }
  }
}

class ExpoVisit {
  kind: number;
  at: number;

  constructor(kind: number, at: number) {
    this.kind = kind;
    this.at = at;
  }
}

function lead(d: ExpoKey[]): number {
  return TWO * d[0].at - d[1].at;
}

function events(p: MvPlan, from: number, to: number): ExpoVisit[] {
  const out: ExpoVisit[] = [];
  let before = 0;
  let after = 0;
  for (let k = 0; k < kinds.length; k++) {
    before = Math.max(before, -lead(kinds[k]));
    after = Math.max(after, kinds[k][kinds[k].length - 1].at);
  }
  const ahead = Math.max(holdMs, mvSwapMs);
  for (let i = 0; i < p.lines.length; i++) {
    const l = p.lines[i];
    if (l.ms - ahead > to + before) {
      break;
    }
    if (l.ms - ahead <= to + before && l.ms - ahead >= from - after) {
      if (l.entry && l.ms >= upMs + holdMs) {
        out.push(new ExpoVisit(ENTRY, l.ms - holdMs));
      }
      if (l.cut) {
        let end = false;
        for (let k = 0; k < p.gaps.length; k++) {
          if (p.gaps[k].b === l.ms && p.gaps[k].b < p.end) {
            end = true;
          }
        }
        out.push(new ExpoVisit(end ? GAP_END : CUT, l.ms - mvSwapMs));
      }
    }
  }
  for (let k = 0; k < p.gaps.length; k++) {
    const g = p.gaps[k];
    if (g.a > 0 && g.a + upMs >= from - after && g.a + upMs <= to + before) {
      out.push(new ExpoVisit(GAP, g.a + upMs));
    }
  }
  return out;
}

function gainLo(): number {
  let m = FULL;
  for (let k = 0; k < kinds.length; k++) {
    for (let j = 0; j < kinds[k].length; j++) {
      m = Math.min(m, kinds[k][j].gain);
    }
  }
  return m;
}

function gainHi(): number {
  let m = FULL;
  for (let k = 0; k < kinds.length; k++) {
    for (let j = 0; j < kinds[k].length; j++) {
      m = Math.max(m, kinds[k][j].gain);
    }
  }
  return m;
}

function liftLo(): number {
  let m = 0;
  for (let k = 0; k < kinds.length; k++) {
    for (let j = 0; j < kinds[k].length; j++) {
      m = Math.min(m, kinds[k][j].lift);
    }
  }
  return m;
}

function liftHi(): number {
  let m = 0;
  for (let k = 0; k < kinds.length; k++) {
    for (let j = 0; j < kinds[k].length; j++) {
      m = Math.max(m, kinds[k][j].lift);
    }
  }
  return m;
}

/** `mvExpo`: the gain/lift pair at `pos`, scaled by `calm` (0..256). */
export function mvExpo(p: MvPlan, pos: number, calm: number, out: MvExpo): void {
  let dg = 0;
  let dl = 0;
  const ev = events(p, pos, pos);
  for (let e = 0; e < ev.length; e++) {
    const d = kinds[ev[e].kind];
    const t = pos - ev[e].at;
    let x0 = lead(d);
    if (t < x0 || t >= d[d.length - 1].at) {
      continue;
    }
    let g0 = FULL;
    let l0 = 0;
    let i = 0;
    while (i < d.length && d[i].at <= t) {
      x0 = d[i].at;
      g0 = d[i].gain;
      l0 = d[i].lift;
      i++;
    }
    let xg = FULL;
    let xl = 0;
    if (i < d.length) {
      const span = Math.max(1, d[i].at - x0);
      xg = g0 + Math.floor((d[i].gain - g0) * (t - x0) / span);
      xl = l0 + Math.floor((d[i].lift - l0) * (t - x0) / span);
    }
    dg += xg - FULL;
    dl += xl;
  }
  const g = Math.min(gainHi(), Math.max(gainLo(), FULL + dg));
  const l = Math.min(liftHi(), Math.max(liftLo(), dl));
  out.set(FULL + Math.floor((g - FULL) * calm / FULL), Math.floor(l * calm / FULL));
}

/** `mvShotMix`: 0..256 into the newest dissolve event, or -1 when none runs. */
export function mvShotMix(p: MvPlan, pos: number, m: MvMixAt): number {
  m.pivot = -1;
  m.next = -1;
  m.until = -1;
  let end = -1;
  let n = 0;
  const ev = events(p, pos, pos);
  for (let e = 0; e < ev.length; e++) {
    const kind = ev[e].kind;
    const at = ev[e].at;
    const from = at + (kind === ENTRY ? inEMs : (kind === GAP ? inSMs : 0));
    if (at > pos) {
      continue;
    }
    if (n < NEWEST) {
      m.at[n] = at;
      m.from[n] = from;
      n++;
      continue;
    }
    let o = 0;
    for (let q = 1; q < n; q++) {
      if (m.at[q] < m.at[o] || (m.at[q] === m.at[o] && m.from[q] < m.from[o])) {
        o = q;
      }
    }
    if (at > m.at[o]) {
      m.at[o] = at;
      m.from[o] = from;
    }
  }
  for (let i = 1; i < n; i++) {
    const a = m.at[i];
    const f = m.from[i];
    let j = i - 1;
    while (j >= 0 && (m.at[j] > a || (m.at[j] === a && m.from[j] > f))) {
      m.at[j + 1] = m.at[j];
      m.from[j + 1] = m.from[j];
      j--;
    }
    m.at[j + 1] = a;
    m.from[j + 1] = f;
  }
  for (let i = 0; i < n; i++) {
    if (i > 0 && m.at[i] === m.at[i - 1]) {
      continue;
    }
    const from = Math.max(m.from[i], end);
    end = from + mixMs;
    if (pos < end) {
      let k = i + 1;
      while (k < n && m.at[k] === m.at[i]) {
        k++;
      }
      m.pivot = m.at[i];
      m.next = k < n ? m.at[k] : -1;
      m.until = end;
      return Math.floor(Math.min(mixMs, Math.max(0, pos - from)) * FULL / mixMs);
    }
  }
  return -1;
}