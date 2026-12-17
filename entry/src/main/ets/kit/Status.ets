// Ported 1:1 from kit/kit/.../kit/Status.kt (state + layout + draw sequence)
// (GPL-3.0-or-later).
//
// The status bar: the clock on the left, and on the right a battery readout, a
// Bluetooth mark, a play/pause/seek mark, a wifi fan, and a speaker with its
// waves. This file is `Play`, `StatusState`, `StatusText`, `StatusInk`,
// `statusRow`, `drawStatus` and `outline`.
//
// Fidelity notes.
//   * `drawStatus` is a sequence, not a computation: the right edge walks left as
//     each mark is placed, and whether a mark is drawn at all depends on whether
//     the remaining space still fits it. The port keeps the sequence and the same
//     order, because the order *is* the layout.
//   * `right` is an Int throughout, and every step subtracts `size + gap` or a
//     measured width rounded up with `ceil`. The port does the same, so a mark
//     lands on the same pixel.
//   * The battery has three presentations: a percentage word (when `percent` is
//     set, or when the level is low and the accent is off), a stroked outline (when
//     `box.batteryW > 0`), or the glyph with a fill bar. The order of those three
//     tests is the original's and matters.
//   * `outline` draws a battery case from seven rectangles plus the nub's two
//     chamfer rows, then the level bar. `sk` is one ninth of the height and the
//     level bar's inset is an eighteenth, so a small battery still has a visible
//     rim; `max(1, …)` keeps each stroke at least a pixel.
//   * `outline` returns `n0` — the case's left edge before the nub — and the caller
//     subtracts `gap` from that, so the nub's width is part of the mark.
//   * The wifi fan dims each of its three arcs to `alpha * Tok.alpha_low` once the
//     level is passed; `level < 0` lights all three.
//   * The volume readout only draws when the clock, the mark and the gap still
//     leave room past `px(box.left, stdPpu) + gap`. That test is done in pixels,
//     so the port keeps it in pixels.
//   * `seekForward`/`seekBack` are nudged right by half a glyph box plus two
//     glyph-boxes' worth of the mark's width, which optically centres the
//     asymmetric triangle inside its square slot.
//   * The painter is a callback interface rather than a DrawScope. The original
//     calls `drawRect`/`glyph`/`wifi`/`word` on the scope; the port takes a
//     `StatusPainter` with the same four calls, so the sequence can be recorded
//     and compared without a Canvas, and a real Canvas can implement it later.
//   * `timeStyle` merges the role's base style with a per-line size and tracking.
//     The port keeps the two fields the merge changes (`textPx` and `trackPx`),
//     because `roleStyle`/`Fonts.style` are the text stack's, not this file's.
//   * `rememberStatusInk` and the `Status` composable are the Compose entry points;
//     they measure the three words and hand them to `StatusInk`. The port keeps
//     `StatusInk` as the carrier and leaves measuring to the caller.

import { Scale, Roles, px, textPx } from './Fonts';
import { StatusBox, StatusLine } from './Layout';
import { Tok } from '../gen/Tok';
import { Glyph, Glyphs } from '../gen/Glyphs';
import { Word } from './text/Words';

/** `PERCENT`: the battery scale. */
const PERCENT = 100;
/** `HALF`: the divisor for centring. */
const HALF = 2;
/** `SEEK_INK_DX`: the seek marks' optical nudge, in glyph boxes. */
const SEEK_INK_DX = 2;
/** `SKIN`: the battery case's stroke is one ninth of its height. */
const SKIN = 9;
/** `LEVEL_X`, `LEVEL_Y`: the level bar's inset divisors. */
const LEVEL_X = 18;
const LEVEL_Y = 10;
/** `ROUND_X`, `ROUND_Y`: the level bar's rounding divisors. */
const ROUND_X = 9;
const ROUND_Y = 5;

/** `Play`: what the transport mark shows. */
export enum Play {
  None = 0,
  Playing = 1,
  Paused = 2,
  SeekForward = 3,
  SeekBack = 4,
}

/** `StatusState`: everything the bar reports. */
export class StatusState {
  readonly clock: string;
  readonly battery: number;
  readonly percent: boolean;
  readonly play: Play;
  readonly bluetooth: boolean;
  readonly wifi: number;
  readonly volume: number;

  constructor(clock: string, battery: number, percent: boolean, play: Play,
    bluetooth: boolean, wifi: number, volume: number) {
    this.clock = clock;
    this.battery = battery;
    this.percent = percent;
    this.play = play;
    this.bluetooth = bluetooth;
    this.wifi = wifi;
    this.volume = volume;
  }
}

/** `StatusText`: the three measured words, null where the bar has no such mark. */
export class StatusText {
  readonly clock: Word | null;
  readonly percent: Word | null;
  readonly volume: Word | null;

  constructor(clock: Word | null, percent: Word | null, volume: Word | null) {
    this.clock = clock;
    this.percent = percent;
    this.volume = volume;
  }
}

/** `StatusInk`: everything one frame of the bar needs. */
export class StatusInk {
  readonly state: StatusState;
  readonly text: StatusText;
  readonly line: StatusLine;
  readonly scale: Scale;
  readonly box: StatusBox;

  constructor(state: StatusState, text: StatusText, line: StatusLine, scale: Scale,
    box: StatusBox) {
    this.state = state;
    this.text = text;
    this.line = line;
    this.scale = scale;
    this.box = box;
  }
}

/**
 * `StatusPainter`: the four draw calls the bar makes.
 *
 * `rect` is the inner fill, `glyph` a mark in its square slot, `wifi` the fan, and
 * `word` a measured string. The original calls these on a DrawScope; the port
 * takes an interface so the sequence can be replayed without a Canvas.
 */
export interface StatusPainter {
  rect(x: number, y: number, w: number, h: number, argb: number, alpha: number): void;
  glyph(g: Glyph, cx: number, cy: number, slot: number, argb: number, alpha: number): void;
  wifi(cx: number, cy: number, slot: number, level: number, argb: number, alpha: number): void;
  word(t: Word, x: number, baseline: number, argb: number, alpha: number): void;
}

/**
 * `timeStyle(s, line)`: the clock's style for this line.
 *
 * The original merges the role's base style with `Fonts.style(role, line.textPx,
 * …, role.tracking * ppu, s.minStem)`. Both inputs are the text stack's, so the
 * port exposes the two fields the merge resolves to and lets the caller build the
 * style.
 */
export class TimeStyle {
  readonly textPx: number;
  readonly trackPx: number;

  constructor(textPx: number, trackPx: number) {
    this.textPx = textPx;
    this.trackPx = trackPx;
  }
}

/** `timeStyle(s, line)`: the clock's resolved size and tracking. */
export function timeStyle(s: Scale, line: StatusLine): TimeStyle {
  return new TimeStyle(line.textPx, Math.fround(Math.fround(Roles.time.tracking) * Math.fround(s.ppu)));
}

/** `statusRow(ink, accent, accentOff, alpha)`: draw the bar. */
export function statusRow(p: StatusPainter, ink: StatusInk, white: number, accent: number,
  accentOff: boolean, alpha: number): void {
  drawStatus(p, ink.state, ink.text, ink.line, ink.scale, ink.box, white, accent, accentOff, alpha);
}

/**
 * `drawStatus`: the bar's draw sequence.
 *
 * `white` is the foreground ARGB (the original's `Ink.white`), `accent` the accent
 * colour, and `accentOff` whether the accent is disabled — a low battery then
 * shows its percentage instead of tinting the case.
 */
export function drawStatus(p: StatusPainter, st: StatusState, texts: StatusText,
  line: StatusLine, s: Scale, box: StatusBox, white: number, accent: number,
  accentOff: boolean, a: number): void {
  const size = line.size;
  const top = line.top;
  const gap = line.gap;
  let right = line.right;
  const ta = Math.fround(Math.fround(Roles.time.alpha) * Math.fround(a));
  const cy = Math.fround(top + Math.trunc(size / HALF));

  /** `text`: draw a word right-aligned at `right`, and return its width rounded up. */
  const text = (t: Word, argb: number): number => {
    p.word(t, Math.fround(right - t.width), line.baseline, argb, ta);
    return Math.ceil(t.width);
  };

  const cx = (): number => Math.fround(right - Math.trunc(size / HALF));

  /** `mark`: draw a glyph centred in its slot, then step left past it. */
  const mark = (g: Glyph, argb: number): void => {
    p.glyph(g, cx(), cy, size, argb, a);
    right -= size + gap;
  };

  if (st.battery >= 0) {
    const low = st.battery < Tok.batteryLowPercent;
    const argb = low ? accent : white;
    const percent = texts.percent;
    if (percent !== null && (st.percent || (low && accentOff))) {
      right -= text(percent, argb) + gap;
    } else if (box.batteryW > 0) {
      right = outline(p, st.battery, right, top, size, box, s, argb, a) - gap;
    } else {
      const x0 = right - size;
      p.glyph(Glyphs.battery, Math.fround(x0 + Math.trunc(size / HALF)), cy,
        size, argb, a);
      const gb = Tok.glyphBox;
      const lx = x0 + Math.trunc(Math.fround(Math.fround(Tok.statusBatteryX * size) / gb));
      const lw = Math.trunc(Math.fround(
        Math.fround(Math.fround(Math.fround(Tok.statusBatteryW * size) *
          Math.fround(Math.min(st.battery, PERCENT))) / Math.fround(gb * PERCENT))));
      const y0 = top + Math.trunc(Math.fround(Math.fround(Tok.statusBatteryY * size) / gb));
      const y1 = top + Math.trunc(Math.fround(
        Math.fround(Math.fround(Tok.statusBatteryY + Tok.statusBatteryH) * size) / gb));
      p.rect(lx, y0, lw, y1 - y0, argb, a);
      right = x0 - gap;
    }
  }
  if (st.bluetooth) {
    mark(Glyphs.bluetooth, white);
  }
  if (st.play !== Play.None) {
    let g: Glyph;
    if (st.play === Play.Playing) {
      g = Glyphs.play;
    } else if (st.play === Play.Paused) {
      g = Glyphs.pause;
    } else if (st.play === Play.SeekForward) {
      g = Glyphs.seekForward;
    } else {
      g = Glyphs.seekBack;
    }
    const gb = Math.round(Tok.glyphBox);
    const dx = (st.play === Play.SeekForward || st.play === Play.SeekBack)
      ? Math.trunc(Math.fround(Math.fround(size * SEEK_INK_DX + Math.fround(gb / HALF)) / gb))
      : 0;
    p.glyph(g, Math.fround(Math.fround(right - Math.trunc(size / HALF)) + dx), cy, size, white, a);
    right -= size + gap;
  }
  if (st.wifi >= 0) {
    p.wifi(cx(), cy, size, st.wifi, white, a);
    right -= size + gap;
  }
  const clock = texts.clock;
  if (clock !== null) {
    right -= text(clock, white) + gap;
  }
  const left = px(box.left, s.stdPpu) + gap;
  const volume = texts.volume;
  if (volume !== null && right - Math.ceil(volume.width) - gap - size >= left) {
    right -= text(volume, white) + gap;
    p.glyph(Glyphs.speaker, cx(), cy, size, white, a);
    p.glyph(Glyphs.speakerWaves, cx(), cy, size, white, a);
  }
}

/**
 * `outline`: the stroked battery case plus its level bar; returns the case's left.
 *
 * `sk` is one ninth of the height, the nub's chamfers are one-pixel steps, and the
 * level bar is inset by a ninth horizontally and a fifth vertically. Every
 * `max(1, …)` keeps a stroke at least one pixel so a tiny battery still reads.
 */
export function outline(p: StatusPainter, battery: number, right: number, top: number,
  size: number, box: StatusBox, s: Scale, argb: number, a: number): number {
  const bw = px(box.batteryW, s.ppu);
  const bh = px(box.batteryH, s.ppu);
  const sk = Math.max(1, px(Math.fround(box.batteryH * HALF / SKIN), s.ppu));
  const nub = Math.max(1, px(box.batteryNub, s.ppu));
  const nh = Math.max(1, px(box.batteryNubH, s.ppu));
  const n0 = right - bw;
  const x0 = n0 + nub;
  const x1 = right;
  const y0 = top + Math.trunc(size / HALF) - Math.trunc(bh / HALF);
  const y1 = y0 + bh;
  const rect = (l: number, t: number, r: number, b: number): void => {
    p.rect(l, t, r - l, b - t, argb, a);
  };
  rect(x0, y0, x1, y0 + sk);
  rect(x0, y1 - sk, x1, y1);
  rect(x0, y0 + sk, x0 + sk, y1 - sk);
  rect(x1 - sk, y0 + sk, x1, y1 - sk);
  const ny = y0 + Math.trunc((bh - nh) / HALF);
  rect(n0, ny, x0, ny + nh);
  for (let k = 1; k <= Math.trunc(nub / HALF); k++) {
    rect(n0 + k, ny - k, x0, ny - k + 1);
    rect(n0 + k, ny + nh + k - 1, x0, ny + nh + k);
  }
  const iw = x1 - x0 - HALF * sk;
  const ih = bh - HALF * sk;
  const ix = Math.max(1, Math.trunc((iw + ROUND_X) / LEVEL_X));
  const iy = Math.max(1, Math.trunc((ih + ROUND_Y) / LEVEL_Y));
  const rx = x1 - sk - ix;
  const ly = y0 + sk + iy;
  const fw = iw - HALF * ix;
  rect(rx - Math.trunc(fw * Math.min(battery, PERCENT) / PERCENT), ly, rx, y1 - sk - iy);
  return n0;
}
