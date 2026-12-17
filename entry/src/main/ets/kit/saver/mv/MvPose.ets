// Ported from kit/kit/.../kit/saver/mv/MvPose.kt (GPL-3.0-or-later):
// the camera pose of the cover-pixel wall. Every line of the plan is a shot:
// the Intro opens from the rest zoom, verse shots alternate a pan and a tilt,
// a cut settles its roll, and a gap pulls the frame back toward the rest pose.

import { Tok } from '../../../gen/Tok';
import { MvKind, MvPlan } from './MvPlan';

const MS_PER_S: number = 1000;
const LAND_MS: number = 1000;

export class MvPose {
  scale: number = 1;
  sx: number = 0;
  sy: number = 0;
  ax: number = 0;
  ay: number = 0;
  roll: number = 0;

  set(o: MvPose): void {
    this.scale = o.scale;
    this.sx = o.sx;
    this.sy = o.sy;
    this.ax = o.ax;
    this.ay = o.ay;
    this.roll = o.roll;
  }

  put(x: number, y: number, px: number, py: number, s: number, r: number): void {
    this.scale = s;
    this.sx = x;
    this.sy = y;
    this.ax = px;
    this.ay = py;
    this.roll = r;
  }
}

function clamp(v: number, lo: number, hi: number): number {
  return v < lo ? lo : (v > hi ? hi : v);
}

function easeOutCubic(p: number): number {
  const u = 1 - clamp(p, 0, 1);
  return 1 - u * u * u;
}

function easeInOut(p: number): number {
  const x = clamp(p, 0, 1);
  return x < 0.5 ? 2 * x * x : 1 - 2 * (1 - x) * (1 - x);
}

/** `MvCamera.pose`: the pose the wall holds at track position `pos`. */
export class MvCamera {
  readonly w: number;
  readonly h: number;
  private readonly rest: number = Tok.mvZoom;
  private readonly pan: number = Tok.mvHoldPan;
  private readonly tilt: number = Tok.mvTilt;
  private readonly rollDeg: number = Tok.mvRoll;
  private readonly openMs: number = Math.max(1, Tok.motion_mvOpen);
  private readonly rollTau: number = Math.max(1, Tok.motion_mvRoll);
  private readonly settle: number = Math.max(1, Tok.motion_mvReframeEnd);
  private lastLine: number = -1;
  private shotAt: number = 0;
  private shotMove: number = 0;
  private shotRoll: number = 0;

  constructor(w: number, h: number) {
    this.w = w;
    this.h = h;
  }

  reset(): void {
    this.lastLine = -1;
    this.shotAt = 0;
    this.shotMove = 0;
    this.shotRoll = 0;
  }

  /** Which shot move a line uses: 1 a pan, 2 a tilt (verse alternates). */
  private moveOf(p: MvPlan, i: number): number {
    const l = p.lines[i];
    if (l.kind === MvKind.Lead) {
      return i % 2 === 0 ? 1 : 2;
    }
    if (l.cut || l.entry) {
      return i % 2 === 0 ? 2 : 1;
    }
    return i % 2 === 0 ? 1 : 2;
  }

  pose(p: MvPlan | null, pos: number, now: number, o: MvPose): void {
    const open = easeOutCubic((now % 1000000) / this.openMs);
    const s0 = this.rest + (1 - this.rest) * (1 - open);
    const pan0 = this.w * this.pan * 0.5;
    const s = s0;
    if (p === null || p.lines.length === 0 || pos < 0) {
      o.put(0, 0, this.w / 2, this.h / 2, s0, this.rollDeg * (1 - open));
      return;
    }
    // Find the shot owning `pos` (the last line started at or before it).
    let i = -1;
    for (let k = 0; k < p.lines.length; k++) {
      if (p.lines[k].ms <= pos && !p.lines[k].blank) {
        i = k;
      }
    }
    if (i < 0) {
      o.put(0, 0, this.w / 2, this.h / 2, s, this.rollDeg * (1 - open));
      return;
    }
    if (i !== this.lastLine) {
      this.lastLine = i;
      this.shotAt = p.lines[i].ms;
      this.shotMove = this.moveOf(p, i);
      this.shotRoll = p.lines[i].cut ? this.rollDeg : 0;
    }
    const age = Math.max(0, pos - this.shotAt);
    const dur = Math.max(LAND_MS, p.lines[i].hold > 0 ? p.lines[i].hold : Tok.motion_mvCut * 3);
    const k = easeInOut(age / dur);
    const dx = this.shotMove === 1 ? pan0 * (1 - k) : 0;
    const dy = this.shotMove === 2 ? this.h * this.tilt * 0.5 * (1 - k) : 0;
    const roll = this.shotRoll * (1 - clamp(age / this.settle, 0, 1));
    o.put(dx, dy, this.w / 2, this.h / 2, s, roll);
  }
}

/** `mvSettle`: the ease-out the open zoom uses before landing. */
export function mvSettle(t: number): number {
  const p = clamp(t / Tok.motion_mvOpen, 0, 1);
  return easeOutCubic(p);
}