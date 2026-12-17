// Ported 1:1 from kit/kit/.../kit/overlay/Volume.kt (GPL-3.0-or-later).
//
// This is the volume HUD's model only: the state machine, the animation legs,
// the hit testing, the vertical volume slide and the seek readout. The drawing
// (`VolumeLayer.kt`) and the host wiring (`MusicHost.kt`'s `VolumeHost` /
// `openVolume` / `volPress` / `volStep`) are not ported here, so nothing
// imports this file yet and no pixel moves.
//
// Fidelity notes.
//   * Kotlin `Long` is `number` here. Every Long in this file is a millisecond
//     stamp or a count, far below 2^53, so the arithmetic stays exact.
//   * Every Float boundary is `Math.fround`ed, exactly as Curves.ets and
//     Motion.ets do: a Float parameter or field is frounded on the way in, a
//     Float return on the way out, and Float arithmetic in between is frounded
//     after each operation.
//   * Gen.kt emits every numeric token as `const val x = <v>f`, so `Tok.*` and
//     the board's `vol_*` are Floats in the original; each read is frounded.
//   * ArkTS has no nested classes or enums, so `Hit` / `Act` / `Drag` / `Up` /
//     `Pos` are hoisted to module level as `VolumeHit` / `VolumeAct` /
//     `VolumeDrag` / `VolumeUp` / `VolumePos`.
//   * ArkTS forbids a field and a method with the same name, so four private
//     members are renamed and the public methods keep the original names:
//     `hit` -> `downHit`, `keep` -> `keepPct`, `near` -> `nearArr`, and the
//     private `pressEnd()` -> `pressEndAt()` (the `pressEnd` field stays).
//   * `crossLines` returns a `VolumeCross` instead of a `Pair`, and `hit`'s
//     `Triple` list is a `VolumePart` array.
//   * `String.format(Locale.ROOT, "%d:%02d:%02d", ...)` becomes `pad2`, which
//     writes the same digits for the non-negative values it is called with.
//   * `Double.roundToLong()` (ties toward +Infinity) is the exact round-half-up
//     below; `.toLong()` / `.toInt()` are truncation toward zero.
//   * `AdjustHud.ets` keeps its own copy of `VolumeHud.closeMs()`; it is left
//     untouched and the companion's statics live here.

import { Tok } from '../../gen/Tok';
import { Board, Boardv1 } from '../../gen/TokBoard';
import { Curves } from '../motion/Curves';
import { OverHud, Press, lerp } from '../motion/Motion';
import { TiltPose, platePose } from '../proj/Proj';
import { Axis, axisOf } from '../touch/Gesture';

const HALF = 2;
const PAD = 10;
const PCT = 100;
const MS_S = 1000;
const MIN_S = 60;
const HOUR_S = 3600;
const HOUR_MS = 3600000;

/** `TokBoard.v1`, the original's default board. */
const V1: Board = new Boardv1();

function f(v: number): number {
  return Math.fround(v);
}

/** Kotlin's `Long.toInt()` / `Double.toInt()`: truncation toward zero. */
function toInt(v: number): number {
  return v < 0 ? Math.ceil(v) : Math.floor(v);
}

/**
 * Exact round-half-up (toward +Infinity), matching java.lang.Math.round(double),
 * which is what Kotlin's `Double.roundToLong()` calls. `Math.floor(v + 0.5)` is
 * NOT equivalent: for v = 0.49999999999999994 it returns 1.
 */
function roundToLong(v: number): number {
  const fl = Math.floor(v);
  return (v - fl) >= 0.5 ? fl + 1 : fl;
}

function coerceIn(v: number, lo: number, hi: number): number {
  return v < lo ? lo : (v > hi ? hi : v);
}

function pad2(v: number): string {
  return v < 10 ? '0' + v.toString() : v.toString();
}

/** `inside(gx, gy, half)` from `VolumeHud.hit`, with the closure's x / y passed in. */
function inside(x: number, y: number, gx: number, gy: number, half: number): boolean {
  return x >= f(gx - half) && x < f(gx + half) && y >= f(gy - half) && y < f(gy + half);
}

export class VolumeLine {
  readonly a: number;
  readonly dx: number;

  constructor(a: number, dx: number) {
    this.a = f(a);
    this.dx = f(dx);
  }
}

export class VolumeLook {
  readonly group: number;
  readonly k: number;
  readonly size: number;
  readonly number: number;
  readonly exit: number;
  readonly text: number;
  readonly textDx: number;
  readonly scrim: number;
  readonly exitGlow: number;
  readonly press: number;
  readonly line: VolumeLine[];
  readonly old: VolumeLine[];
  readonly cross: boolean;
  readonly seek: number;

  constructor(group: number, k: number, size: number, num: number, exit: number, text: number,
    textDx: number, scrim: number, exitGlow: number, press: number, line: VolumeLine[],
    old: VolumeLine[], cross: boolean, seek: number = 0) {
    this.group = f(group);
    this.k = f(k);
    this.size = f(size);
    this.number = f(num);
    this.exit = f(exit);
    this.text = f(text);
    this.textDx = f(textDx);
    this.scrim = f(scrim);
    this.exitGlow = f(exitGlow);
    this.press = f(press);
    this.line = line;
    this.old = old;
    this.cross = cross;
    this.seek = f(seek);
  }
}

/** `VolumeHud.Hit`. */
export enum VolumeHit { None, Exit, Plus, Minus, Prev, Ring, Next }

/** `VolumeHud.Act`. */
export enum VolumeAct { None, Pass, Plus, Minus, Prev, Ring, Next, Volume, Seek, Draw, SeekEnd }

/** `VolumeHud.Drag`. */
enum VolumeDrag { Tap, Volume, Seek, Off }

/** `VolumeHud.Up`. */
enum VolumeUp { Held, Acted, Idle, Cancelled }

/** `VolumeHud.Pos`. */
export class VolumePos {
  readonly on: boolean;
  readonly ms: number;
  readonly dur: number;
  readonly track: number;

  constructor(on: boolean = false, ms: number = 0, dur: number = 0, track: number = 0) {
    this.on = on;
    this.ms = ms;
    this.dur = dur;
    this.track = track;
  }
}

/** One `Triple` of `VolumeHud.hit`'s parts list. */
class VolumePart {
  readonly hit: VolumeHit;
  readonly gx: number;
  readonly gy: number;
  readonly half: number;

  constructor(hit: VolumeHit, gx: number, gy: number, half: number) {
    this.hit = hit;
    this.gx = gx;
    this.gy = gy;
    this.half = half;
  }
}

/** The `Pair` `crossLines` returns: the incoming lines and the outgoing ones. */
class VolumeCross {
  readonly inLines: VolumeLine[];
  readonly outLines: VolumeLine[];

  constructor(inLines: VolumeLine[], outLines: VolumeLine[]) {
    this.inLines = inLines;
    this.outLines = outLines;
  }
}

export class VolumeHud implements OverHud {
  private board_: Board;
  private w_: number;
  private h_: number;

  private rev: number = 0;

  private shownOn: boolean = false;
  private percentV: number = 0;
  private playingOn: boolean = false;
  private artistText: string = '';
  private titleText: string = '';
  private oldArtistText: string = '';
  private oldTitleText: string = '';
  private heldOn: boolean = false;
  private ownsOn: boolean = false;
  private dropsOn: boolean = false;
  private seekingOn: boolean = false;
  private exitLitOn: boolean = false;
  private readoutText: string = '';
  private seekToV: number = 0;
  private seekLeftText: string = '';
  private seekRightText: string = '';
  readonly exitPress: Press = new Press();

  private inAt: number = 0;
  private fadeAt: number = -1;
  private chgAt: number = -1;
  private closeAt: number = -1;
  private backAt: number = -1;
  private heldAt: number = -1;
  private numShift: number = 0;
  private crossAt: number = -1;
  private backFrom: number = 1.0;
  private scrimFrom: number = 1.0;
  private closeFrom: number = 1.0;
  private closeScrim: number = 1.0;
  private numFrom: number = 1.0;
  private closeK: number = 1.0;
  private closeSize: number = 1.0;
  private atRest: boolean = false;
  private crossSwap: boolean = false;
  private outFrom: VolumeLine[] = [new VolumeLine(1, 0), new VolumeLine(1, 0)];
  private row: boolean = false;
  private drag: VolumeDrag = VolumeDrag.Tap;
  private downHit: VolumeHit = VolumeHit.None;
  private from: number = 0;
  private to: number = 0;
  private keepPct: number = -1;
  private step: number = toInt(Tok.volume_stepDefault);
  private x0: number = 0;
  private y0: number = 0;
  private ax: number = 0;
  private ay: number = 0;
  private ly: number = 0;
  private at: VolumePos = new VolumePos();
  private bottomBandOn: boolean = true;
  private tilt: boolean = false;
  private tiltTap: boolean = false;
  private tiltFrom: number = 0;
  private tiltLift: number = 0;
  private rx: number = 0.0;
  private ry: number = 0.0;
  private frx: number = 0.0;
  private fry: number = 0.0;
  private tiltDown: number = -1;
  private inFrom: number = -1;
  private upAt: number = -1;
  private upFrom: number = -1;
  private press: VolumeHit = VolumeHit.None;
  private pressUp: number = -1;
  private pressEnd: VolumeUp = VolumeUp.Held;
  private nearArr: number[] = [-1, -1, -1, -1];
  private glyph: VolumeHit = VolumeHit.None;
  private glyphAt: number = -1;
  private holdDir: number = 0;
  private holdTouch: boolean = false;
  private keyHeld: boolean = false;
  private seekDir: number = 0;
  private seekIn: number = -1;
  private seekEnd: number = -1;
  private seekOut: number = -1;
  private numCut: number = -1;
  private seekDur: number = 0;
  private seekPos: number = -1;

  constructor(board: Board = V1, w: number = Tok.canvasW, h: number = board.canvasH) {
    this.board_ = board;
    this.w_ = f(w);
    this.h_ = f(h);
  }

  get board(): Board {
    return this.board_;
  }

  set board(v: Board) {
    this.board_ = v;
  }

  get w(): number {
    return this.w_;
  }

  set w(v: number) {
    this.w_ = f(v);
  }

  get h(): number {
    return this.h_;
  }

  set h(v: number) {
    this.h_ = f(v);
  }

  get revision(): number {
    return this.rev;
  }

  get shown(): boolean {
    return this.shownOn;
  }

  get percent(): number {
    return this.percentV;
  }

  get playing(): boolean {
    return this.playingOn;
  }

  get artist(): string {
    return this.artistText;
  }

  get title(): string {
    return this.titleText;
  }

  get oldArtist(): string {
    return this.oldArtistText;
  }

  get oldTitle(): string {
    return this.oldTitleText;
  }

  get held(): boolean {
    return this.heldOn;
  }

  get owns(): boolean {
    return this.ownsOn;
  }

  get drops(): boolean {
    return this.dropsOn;
  }

  get seeking(): boolean {
    return this.seekingOn;
  }

  get exitLit(): boolean {
    return this.exitLitOn;
  }

  get readout(): string {
    return this.readoutText;
  }

  get seekTo(): number {
    return this.seekToV;
  }

  get seekLeft(): string {
    return this.seekLeftText;
  }

  get seekRight(): string {
    return this.seekRightText;
  }

  get bottomBand(): boolean {
    return this.bottomBandOn;
  }

  set bottomBand(v: boolean) {
    this.bottomBandOn = v;
  }

  get holding(): boolean {
    return this.holdDir !== 0;
  }

  private bump(): void {
    this.rev++;
  }

  private progress(e: number, d: number): number {
    if (d <= 0) {
      return 1.0;
    }
    const v = f(f(e) / f(d));
    return v < 0 ? 0 : (v > 1 ? 1 : v);
  }

  private endAt(): number {
    return this.inAt + toInt(Tok.motion_volumeOpenEnd);
  }

  private numberAt(): number {
    return Math.max(this.endAt(), this.chgAt) + this.numShift + toInt(Tok.motion_volumeNumberHold);
  }

  private tiltHold(): number {
    return this.tiltTap ? toInt(Tok.motion_volumeTiltTapHold) : 0;
  }

  private restFrom(now: number): void {
    this.fadeAt = (this.heldOn || this.keyHeld)
      ? -1
      : Math.max(this.endAt(), now) + toInt(Tok.motion_volumeRestHold);
  }

  private holdEnd(now: number): void {
    if (this.heldAt >= 0) {
      this.numShift += now - this.heldAt;
    }
    this.heldAt = -1;
  }

  private tiltIn(now: number, snap: boolean): void {
    this.tiltFrom = snap ? 1.0 : this.tiltK(now);
    this.frx = this.rx;
    this.fry = this.ry;
    this.tilt = true;
    this.upAt = -1;
    this.tiltDown = now;
    this.inFrom = -1;
  }

  private tiltUp(now: number, tap: boolean): void {
    if (!this.tilt || this.upAt >= 0) {
      return;
    }
    const k = this.tiltK(now);
    if (this.tiltFrom > 0 && this.tiltFrom < 1) {
      const p = this.poseAt(k);
      this.rx = p.rx / k;
      this.ry = p.ry / k;
    }
    this.tiltFrom = 0.0;
    this.tiltLift = k;
    this.upAt = now;
    this.upFrom = -1;
    this.tiltTap = tap;
  }

  show(now: number, percent: number, playing: boolean, artist: string, title: string): void {
    if (!this.visible(now)) {
      this.inAt = now;
      this.chgAt = -1;
      this.closeAt = -1;
      this.backAt = -1;
      this.crossAt = -1;
      this.pressUp = -1;
      this.heldAt = -1;
      this.crossSwap = false;
      this.press = VolumeHit.None;
      this.exitPress.reset();
      this.numShift = 0;
      this.numFrom = 1.0;
      this.atRest = false;
      this.tilt = false;
      this.upAt = -1;
      this.seekIn = -1;
      this.seekEnd = -1;
      this.seekOut = -1;
      this.numCut = -1;
      this.seekDir = 0;
      this.artistText = artist;
      this.titleText = title;
    } else {
      if (this.closing(now) || (this.fadeAt >= 0 && now >= this.fadeAt)) {
        this.revive(now);
      }
      if (percent !== this.percentV && this.seekDir === 0) {
        this.numFrom = this.numberK(now);
        this.chgAt = now;
        this.numShift = 0;
        if (this.heldOn && this.seekIn < 0) {
          this.heldAt = now;
        }
        this.numCut = -1;
        if (this.seekIn >= 0 && this.seekOut < 0 && this.seekEnd >= 0) {
          this.seekEnd = Math.min(this.seekEnd, now - toInt(Tok.seekReadoutHold));
        } else if (this.seekIn >= 0 && this.seekOut < 0) {
          this.seekOut = now;
        }
      }
      this.setTrack(playing, artist, title, now);
    }
    this.exitLitOn = this.exitLitOn && this.ownsOn;
    this.shownOn = true;
    this.percentV = percent;
    this.playingOn = playing;
    this.restFrom(now);
    this.bump();
  }

  dismiss(): void {
    this.fadeAt = -1;
    this.closeAt = -1;
    this.pressUp = -1;
    this.press = VolumeHit.None;
    this.exitPress.reset();
    this.shownOn = false;
    this.tilt = false;
    this.upAt = -1;
    this.seekIn = -1;
    this.seekEnd = -1;
    this.seekOut = -1;
    this.numCut = -1;
    this.seekDir = 0;
    this.keyHeld = false;
    this.dropTouch();
    this.bump();
  }

  setTrack(playing: boolean, artist: string, title: string, now: number = -1): boolean {
    const flip = playing !== this.playingOn;
    this.playingOn = playing;
    if (artist === this.artistText && title === this.titleText) {
      if (flip) {
        this.bump();
      }
      return flip;
    }
    if (now < 0 || !this.shownOn) {
      this.crossAt = -1;
      this.crossSwap = false;
    } else if (this.crossAt < 0 || now - this.crossAt >= toInt(Tok.motion_volumeTextInAt)) {
      let inLines: VolumeLine[] = [new VolumeLine(1, 0), new VolumeLine(1, 0)];
      if (this.crossAt >= 0) {
        inLines = this.crossLines(now - this.crossAt).inLines;
      }
      this.outFrom = inLines;
      this.crossAt = now;
      this.crossSwap = true;
      this.oldArtistText = this.artistText;
      this.oldTitleText = this.titleText;
    }
    this.artistText = artist;
    this.titleText = title;
    this.bump();
    return true;
  }

  hide(now: number): void {
    if (this.closeAt < 0 && this.shownOn) {
      const l = this.look(now);
      this.closeFrom = this.rest(now);
      this.closeScrim = this.scrimK(now);
      this.closeK = l.k;
      this.closeSize = l.size;
      this.closeAt = now;
    }
    if (this.press !== VolumeHit.None && this.pressUp < 0) {
      this.pressUp = now;
      this.pressEnd = VolumeUp.Cancelled;
    }
    this.tiltUp(now, this.drag === VolumeDrag.Tap);
    this.holdEnd(now);
    this.dropTouch();
    this.bump();
  }

  revive(now: number): void {
    this.backFrom = this.rest(now);
    this.scrimFrom = this.scrimK(now);
    this.backAt = now;
    this.closeAt = -1;
    this.atRest = true;
    this.bump();
  }

  visible(now: number): boolean {
    return this.shownOn
      && !(this.closeAt >= 0 && now >= this.closeAt + VolumeHud.closeMs())
      && !(this.fadeAt >= 0 && now >= this.fadeAt + toInt(Tok.motion_volumeRestSlow)
        + toInt(Tok.motion_volumeScrimOut));
  }

  opening(now: number): boolean {
    return this.shownOn && now < this.endAt();
  }

  closing(now: number): boolean {
    return this.closeAt >= 0 || (this.fadeAt >= 0 && now >= this.fadeAt + toInt(Tok.motion_volumeRestSlow));
  }

  tapClosing(now: number): boolean {
    return this.closeAt >= 0 && now < this.closeAt + VolumeHud.closeMs();
  }

  get hiding(): boolean {
    return this.closeAt >= 0;
  }

  rest(now: number): number {
    if (!this.shownOn) {
      return 0.0;
    }
    if (this.closeAt >= 0) {
      return f(this.closeFrom * f(1.0 - this.progress(now - this.closeAt, toInt(Tok.motion_volumeTouchClose))));
    }
    const backMs = toInt(Tok.motion_volumeNumberBack);
    const back = this.backAt >= 0
      ? Math.min(1.0, f(this.backFrom + this.progress(now - this.backAt, backMs)))
      : 1.0;
    if (this.fadeAt < 0 || now < this.fadeAt) {
      return back;
    }
    const slow = toInt(Tok.motion_volumeRestSlow);
    if (now < this.fadeAt + slow) {
      return lerp(back, f(Tok.motion_volumeRestLevel), this.progress(now - this.fadeAt, slow));
    }
    return lerp(f(Tok.motion_volumeRestLevel), 0.0,
      this.progress(now - this.fadeAt - slow, toInt(Tok.motion_volumeRestFast)));
  }

  scrimK(now: number): number {
    if (!this.shownOn) {
      return 0.0;
    }
    if (this.closeAt >= 0) {
      const e = now - this.closeAt + toInt(Tok.motion_volumeTouchScrimLead);
      return f(this.closeScrim * f(1.0 - Curves.easeOut.at(
        this.progress(e, toInt(Tok.motion_volumeTouchScrim)))));
    }
    const inK = this.backAt >= 0
      ? Math.min(1.0, f(this.scrimFrom
        + this.progress(now - this.backAt, toInt(Tok.motion_volumeNumberBack))))
      : this.progress(now - this.inAt + toInt(Tok.motion_volumeScrimLead), toInt(Tok.motion_volumeOpen));
    if (this.fadeAt < 0) {
      return inK;
    }
    const out = this.fadeAt + toInt(Tok.motion_volumeRestSlow);
    return now < out
      ? inK
      : f(inK * f(1.0 - this.progress(now - out, toInt(Tok.motion_volumeScrimOut))));
  }

  numberK(now: number): number {
    if (!this.shownOn) {
      return 0.0;
    }
    const t = (this.heldOn && this.heldAt >= 0) ? Math.min(now, this.heldAt) : now;
    const hAt = this.numberAt();
    const fade = toInt(Tok.motion_volumeNumberFade);
    let own = t < hAt ? 1.0 : f(1.0 - Curves.easeIn.at(this.progress(t - hAt, fade)));
    if (this.numCut >= 0) {
      own = Math.min(own, f(1.0 - Curves.easeIn.at(this.progress(now - this.numCut, fade))));
    }
    if (this.chgAt >= 0 && this.numFrom < 1.0) {
      own = Math.min(own, f(this.numFrom
        + this.progress(now - this.chgAt, toInt(Tok.motion_volumeNumberBack))));
    }
    return own;
  }

  seekK(now: number): number {
    if (this.seekIn < 0) {
      return 0.0;
    }
    const inMs = toInt(Tok.motion_seekReadoutIn);
    let k = this.progress(now - this.seekIn, inMs);
    const hold = toInt(Tok.seekReadoutHold);
    if (this.seekOut >= 0) {
      k = Math.min(k, f(1.0 - this.progress(now - this.seekOut, inMs)));
    } else if (this.seekEnd >= 0 && now >= this.seekEnd + hold) {
      k = Math.min(k, f(1.0 - Curves.easeIn.at(
        this.progress(now - this.seekEnd - hold, toInt(Tok.motion_volumeNumberFade)))));
    }
    return k;
  }

  look(now: number): VolumeLook {
    const nowF = f(now);
    if (!this.shownOn) {
      const z: VolumeLine[] = [new VolumeLine(0, 0), new VolumeLine(0, 0)];
      return new VolumeLook(0, 1, 1, 0, 0, 0, 0, 0, this.exitPress.lit(nowF), this.pressK(now), z, z, false);
    }
    const r = this.rest(now);
    const e = now - this.inAt;
    const lead = toInt(Tok.motion_volumeGroupLead);
    let k = this.atRest ? 1.0 : Curves.powOut17.at(this.progress(e + lead, toInt(Tok.motion_volumeGroup)));
    let size = f(f(Tok.motion_volumeGroupScale) + f(f(1.0 - f(Tok.motion_volumeGroupScale)) * k));
    const slow = toInt(Tok.motion_volumeRestSlow);
    if (this.closeAt >= 0) {
      k = this.closeK;
      size = this.closeSize;
    } else if (this.fadeAt >= 0 && now >= this.fadeAt && now < this.fadeAt + slow) {
      k = lerp(1.0, f(Tok.motion_volumeCloseSlowK), this.progress(now - this.fadeAt, slow));
      size = 1.0;
    } else if (this.fadeAt >= 0 && now >= this.fadeAt + slow) {
      const p = this.progress(now - this.fadeAt - slow, toInt(Tok.motion_volumeRestFast));
      k = lerp(f(Tok.motion_volumeCloseSlowK), f(Tok.motion_volumeCloseK), p);
      size = lerp(1.0, f(Tok.motion_volumeCloseSize), p);
    }
    const group = f(Curves.cubicOut.at(this.progress(e + lead, toInt(Tok.motion_volumeGroupFade))) * r);
    const num = Curves.powOut17.at(this.progress(e - toInt(Tok.motion_volumeNumberAt),
      toInt(Tok.motion_volumeNumberIn)));
    const number = f(f(num * this.numberK(now)) * r);
    const exitIn = Curves.powOut17.at(this.progress(e - toInt(Tok.motion_volumeExitAt),
      toInt(Tok.motion_volumeExitIn)));
    const text = f(Curves.easeOut.at(this.progress(e - toInt(Tok.motion_volumeTextFadeAt),
      toInt(Tok.motion_volumeTextFadeIn))) * r);
    const slid = Curves.easeOut.at(this.progress(e - toInt(Tok.motion_volumeTextAt),
      toInt(Tok.motion_volumeTextSlide)));
    const textDx = f(f(Tok.motion_volumeTextShift) * f(1.0 - slid));
    let line: VolumeLine[] = [new VolumeLine(text, textDx), new VolumeLine(text, textDx)];
    let old: VolumeLine[] = [new VolumeLine(0, 0), new VolumeLine(0, 0)];
    const cross = this.crossAt >= 0;
    if (cross) {
      const c = this.crossLines(now - this.crossAt);
      line = c.inLines.map((l: VolumeLine): VolumeLine => new VolumeLine(f(l.a * text), f(textDx + l.dx)));
      old = c.outLines.map((l: VolumeLine): VolumeLine => new VolumeLine(f(l.a * text), f(textDx + l.dx)));
    }
    return new VolumeLook(group, k, size, number, f(exitIn * r), text, textDx, this.scrimK(now),
      this.exitPress.lit(nowF), this.pressK(now), line, old, cross, f(this.seekK(now) * r));
  }

  private crossLines(c: number): VolumeCross {
    const atIn = toInt(Tok.motion_volumeTextInAt);
    const gone = this.progress(c, toInt(Tok.motion_volumeTextOut));
    const shift = f(f(Tok.motion_volumeTextOutShift) * gone);
    const old: VolumeLine[] = [
      new VolumeLine(
        f(this.outFrom[0].a * f(1.0 - this.progress(c, toInt(Tok.motion_volumeTextOutFade)))),
        f(this.outFrom[0].dx - shift)),
      new VolumeLine(
        f(this.outFrom[1].a * f(1.0 - Curves.easeOut.at(gone))),
        f(this.outFrom[1].dx - f(shift * f(Tok.motion_volumeTextTitleOut)))),
    ];
    const come = c < atIn ? 0.0 : this.progress(c - atIn, toInt(Tok.motion_volumeTextIn));
    const inA = c < atIn ? 0.0 : this.progress(c - atIn, toInt(Tok.motion_volumeTextInFade));
    const left = f(f(Tok.motion_volumeTextInShift) * f(1.0 - come));
    const inLines: VolumeLine[] = [
      new VolumeLine(inA, left),
      new VolumeLine(inA, f(left * f(Tok.motion_volumeTextTitleIn))),
    ];
    return new VolumeCross(inLines, old);
  }

  private dropTouch(): void {
    if (this.tilt && this.upAt < 0) {
      this.tilt = false;
    }
    this.heldOn = false;
    this.seekingOn = false;
    this.holdTouch = false;
    this.glyph = VolumeHit.None;
    this.holdDir = 0;
    this.glyphAt = -1;
    this.drag = VolumeDrag.Tap;
    if (this.ownsOn) {
      this.ownsOn = false;
      this.dropsOn = true;
    }
  }

  touch(): void {
    this.ownsOn = false;
    this.dropsOn = false;
    this.bump();
  }

  cancel(now: number): void {
    if (!this.ownsOn) {
      return;
    }
    if (this.press !== VolumeHit.None && this.pressUp < 0) {
      this.pressUp = now;
      this.pressEnd = VolumeUp.Cancelled;
    }
    this.tiltUp(now, this.drag === VolumeDrag.Tap);
    this.holdEnd(now);
    this.dropTouch();
    this.exitLitOn = false;
    this.exitPress.cancel(f(now));
    this.restFrom(now);
    this.bump();
  }

  anchor(percent: number): void {
    if (this.drag !== VolumeDrag.Volume) {
      return;
    }
    this.from = percent;
    this.to = percent;
    this.keepPct = percent;
    this.ay = this.ly;
  }

  setStep(pct: number): void {
    this.step = pct;
  }

  setNear(below: number, above: number, below2: number, above2: number): void {
    const v: number[] = [below, above, below2, above2];
    for (let i = 0; i < v.length; i++) {
      this.nearArr[i] = v[i];
    }
    this.bump();
  }

  near(i: number): number {
    return this.nearArr[i];
  }

  number(): number {
    return this.to;
  }

  took(percent: number): void {
    this.keepPct = percent;
  }

  keep(): number {
    return (this.ownsOn && this.drag === VolumeDrag.Volume) ? this.keepPct : -1;
  }

  pendingSeek(): number | null {
    return this.seekingOn ? this.seekToV : null;
  }

  seekMoved(): boolean {
    return this.seekToV !== this.at.ms;
  }

  seekTrack(): number {
    return this.at.track;
  }

  hit(x: number, y: number, k: number = 1.0, size: number = 1.0): VolumeHit {
    const px = f(x);
    const py = f(y);
    const kf = f(k);
    const sf = f(size);
    const r = f(f(f(Tok.vol_hit) / HALF) * sf);
    const cx = f(f(Tok.canvasW) / HALF);
    const ringY = f(this.board_.vol_ringY);
    if (inside(px, py, f(Tok.vol_exitX), f(this.board_.vol_exitY), f(f(Tok.adjustExit) / HALF))) {
      return VolumeHit.Exit;
    }
    const parts: VolumePart[] = [
      new VolumePart(VolumeHit.Plus, cx, f(ringY + f(f(this.board_.vol_plusY - ringY) * kf)), r),
      new VolumePart(VolumeHit.Minus, cx, f(ringY + f(f(this.board_.vol_minusY - ringY) * kf)), r),
      new VolumePart(VolumeHit.Prev, f(cx - f(f(Tok.vol_skipX) * kf)), ringY, r),
      new VolumePart(VolumeHit.Ring, cx, ringY, f(f(f(Tok.vol_ring) / HALF) * sf)),
      new VolumePart(VolumeHit.Next, f(cx + f(f(Tok.vol_skipX) * kf)), ringY, r),
    ];
    let best: VolumeHit = VolumeHit.None;
    let nearest = 0.0;
    for (let i = 0; i < parts.length; i++) {
      const p = parts[i];
      if (!inside(px, py, p.gx, p.gy, p.half)) {
        continue;
      }
      const dx = f(px - p.gx);
      const dy = f(py - p.gy);
      const d = f(f(f(dx * dx) + f(dy * dy)));
      if (best === VolumeHit.None || d < nearest) {
        best = p.hit;
        nearest = d;
      }
    }
    return best;
  }

  private tap(x1: number, y1: number): boolean {
    const dx = f(f(x1) - this.x0);
    const dy = f(f(y1) - this.y0);
    const slop = f(Tok.touchSlop);
    return f(f(f(dx * dx) + f(dy * dy))) <= f(f(slop) * f(slop));
  }

  down(now: number, x: number, y: number): VolumeAct {
    const px = f(x);
    const py = f(y);
    if (!this.visible(now) || this.closing(now)
      || (this.bottomBandOn && py >= f(this.h_ - f(Tok.gesture_bottom)))) {
      return VolumeAct.Pass;
    }
    const lk = this.look(now);
    if (this.fadeAt >= 0 && now >= this.fadeAt) {
      this.revive(now);
    }
    this.ownsOn = true;
    this.heldOn = true;
    this.dropsOn = false;
    this.seekingOn = false;
    this.fadeAt = -1;
    this.drag = VolumeDrag.Tap;
    this.downHit = this.atRest ? this.hit(px, py) : this.hit(px, py, lk.k, lk.size);
    this.atRest = true;
    this.press = this.downHit === VolumeHit.Exit ? VolumeHit.None : this.downHit;
    this.pressUp = -1;
    this.pressEnd = VolumeUp.Held;
    this.glyph = (this.downHit === VolumeHit.Prev || this.downHit === VolumeHit.Next)
      ? this.downHit
      : VolumeHit.None;
    this.glyphAt = this.glyph !== VolumeHit.None ? now : -1;
    this.heldAt = this.glyph !== VolumeHit.None ? -1 : now;
    this.holdDir = 0;
    this.holdTouch = false;
    this.exitLitOn = this.downHit === VolumeHit.Exit;
    if (this.exitLitOn) {
      this.exitPress.down(f(now));
    }
    const half = f(f(Tok.vol_hit) / HALF);
    this.row = py >= f(f(this.board_.vol_ringY) - half) && py < f(f(this.board_.vol_ringY) + half);
    this.x0 = px;
    this.y0 = py;
    this.ly = py;
    if (this.press !== VolumeHit.None) {
      this.tiltIn(now, true);
      this.tiltAt(px, py);
    }
    this.bump();
    return VolumeAct.Draw;
  }

  move(now: number, x: number, y: number, percent: number, pos: VolumePos): VolumeAct {
    const px = f(x);
    const py = f(y);
    if (!this.ownsOn) {
      return VolumeAct.None;
    }
    if (this.holdTouch) {
      if (this.tilt) {
        this.tiltAt(px, py);
      }
      const g = this.glyphHit(px, py);
      const was = this.holdDir;
      const fromGlyph = this.glyph;
      const lit = this.pressUp < 0 ? this.press : VolumeHit.None;
      if (this.holdDir !== 0 && g !== (this.holdDir > 0 ? VolumeHit.Next : VolumeHit.Prev)) {
        this.holdDir = 0;
        this.pressUp = now;
        this.pressEnd = VolumeUp.Cancelled;
      }
      if (this.holdDir === 0 && g !== this.glyph) {
        this.glyph = g;
        this.glyphAt = g !== VolumeHit.None ? now : -1;
        if (g !== VolumeHit.None) {
          this.press = g;
          this.pressUp = -1;
          this.pressEnd = VolumeUp.Held;
        }
      }
      this.bump();
      if (was !== 0 && this.holdDir === 0) {
        return VolumeAct.SeekEnd;
      }
      return (this.tilt || this.glyph !== fromGlyph
        || (this.pressUp < 0 ? this.press : VolumeHit.None) !== lit)
        ? VolumeAct.Draw
        : VolumeAct.None;
    }
    if (this.glyph !== VolumeHit.None && !this.tap(px, py)) {
      this.glyph = VolumeHit.None;
      this.glyphAt = -1;
      this.heldAt = now;
    }
    const slid = this.seekingOn;
    const a = this.slide(px, py, percent, pos);
    if (this.seekingOn && !slid && this.seekDir === 0 && this.seekIn >= 0 && this.seekOut < 0) {
      this.seekOut = now;
    }
    if (this.drag !== VolumeDrag.Tap && (!this.tilt || this.upAt >= 0)) {
      this.tiltIn(now, false);
    }
    if (this.tilt && this.upAt < 0) {
      this.tiltAt(px, py);
    }
    const lit = this.exitLitOn;
    const pressed = this.press !== VolumeHit.None && this.pressUp < 0;
    this.exitLitOn = lit && this.drag === VolumeDrag.Tap;
    if (lit && !this.exitLitOn) {
      this.exitPress.cancel(f(now));
    }
    if (pressed && this.drag !== VolumeDrag.Tap) {
      this.pressUp = now;
      this.pressEnd = VolumeUp.Cancelled;
    }
    this.bump();
    return (a === VolumeAct.None
      && (this.tilt || lit !== this.exitLitOn || (pressed && this.pressUp >= 0)))
      ? VolumeAct.Draw
      : a;
  }

  up(now: number, x: number, y: number): VolumeAct {
    const px = f(x);
    const py = f(y);
    if (!this.ownsOn) {
      return VolumeAct.None;
    }
    if (this.holdTouch) {
      const was = this.holdDir !== 0;
      this.tiltUp(now, this.tap(px, py));
      this.holdEnd(now);
      if (this.press !== VolumeHit.None && this.pressUp < 0) {
        this.pressUp = now;
        this.pressEnd = VolumeUp.Cancelled;
      }
      this.ownsOn = false;
      this.heldOn = false;
      this.holdTouch = false;
      this.holdDir = 0;
      this.glyph = VolumeHit.None;
      this.glyphAt = -1;
      this.restFrom(now);
      this.bump();
      return was ? VolumeAct.SeekEnd : VolumeAct.Draw;
    }
    this.glyph = VolumeHit.None;
    this.glyphAt = -1;
    const isTap = this.drag === VolumeDrag.Tap && this.tap(px, py);
    this.tiltUp(now, isTap);
    this.holdEnd(now);
    if (this.press !== VolumeHit.None && this.pressUp < 0) {
      this.pressUp = now;
      this.pressEnd = isTap ? VolumeUp.Acted : VolumeUp.Idle;
    }
    this.ownsOn = false;
    this.heldOn = false;
    this.restFrom(now);
    const d = this.drag;
    this.drag = VolumeDrag.Tap;
    this.bump();
    if (d === VolumeDrag.Seek) {
      this.seekingOn = false;
      return VolumeAct.Seek;
    }
    if (!isTap) {
      if (this.exitLitOn) {
        this.exitPress.tap(f(now), false);
      }
      this.exitLitOn = false;
      return VolumeAct.None;
    }
    switch (this.downHit) {
      case VolumeHit.Plus:
        return VolumeAct.Plus;
      case VolumeHit.Minus:
        return VolumeAct.Minus;
      case VolumeHit.Prev:
        return VolumeAct.Prev;
      case VolumeHit.Ring:
        return VolumeAct.Ring;
      case VolumeHit.Next:
        return VolumeAct.Next;
      default:
        this.exitPress.reset();
        this.hide(now);
        return VolumeAct.None;
    }
  }

  private glyphHit(x: number, y: number): VolumeHit {
    const h = this.hit(x, y);
    return (h === VolumeHit.Prev || h === VolumeHit.Next) ? h : VolumeHit.None;
  }

  holdDue(now: number): number {
    if (!this.ownsOn || this.holdDir !== 0 || this.glyph === VolumeHit.None || this.glyphAt < 0
      || this.drag !== VolumeDrag.Tap || now < this.glyphAt + toInt(Tok.seekHoldMs)) {
      return 0;
    }
    this.holdDir = this.glyph === VolumeHit.Next ? 1 : -1;
    this.holdTouch = true;
    this.glyphAt = -1;
    this.bump();
    return this.holdDir;
  }

  holdRefuse(): void {
    this.holdDir = 0;
    this.holdTouch = false;
  }

  private seekTextSet(pos: number): void {
    const t = coerceIn(pos, 0, Math.max(0, this.seekDur));
    this.seekLeftText = VolumeHud.seekText(t, this.seekDur);
    this.seekRightText = '-' + VolumeHud.seekText(this.seekDur - t, this.seekDur);
  }

  seekShow(dir: number, pos: number, dur: number, now: number, opened: boolean): void {
    if (dir === this.seekDir && pos === this.seekPos && dur === this.seekDur) {
      return;
    }
    if (this.seekDir === 0) {
      const fade = toInt(Tok.motion_volumeNumberFade);
      const k = this.numberK(now);
      this.seekIn = now - toInt(f(f(this.seekK(now)) * f(toInt(Tok.motion_seekReadoutIn))));
      if (opened) {
        this.numCut = now - fade;
      } else if (k >= 1.0) {
        this.numCut = now - toInt(f(f(Tok.seekNumberJoin) * f(fade)));
      } else if (this.chgAt >= 0 && this.numFrom < 1.0
        && now < this.chgAt + toInt(Tok.motion_volumeNumberBack)) {
        this.numCut = now - roundToLong(fade * Math.max(Math.sqrt(1.0 - k), f(Tok.seekNumberJoin)));
      }
      if (this.heldAt >= 0) {
        this.numShift += now - this.heldAt;
        this.heldAt = -1;
      }
      this.seekingOn = false;
    }
    this.seekDir = dir;
    this.seekEnd = -1;
    this.seekOut = -1;
    this.seekDur = dur;
    this.seekPos = pos;
    this.seekTextSet(pos);
    this.bump();
  }

  seekFinal(now: number): void {
    if (this.seekDir === 0) {
      return;
    }
    this.seekDir = 0;
    this.seekEnd = now;
    this.bump();
  }

  seekDrop(now: number): void {
    if (this.seekDir === 0) {
      return;
    }
    this.seekDir = 0;
    if (this.seekIn >= 0 && this.seekOut < 0) {
      this.seekOut = now;
    }
    this.bump();
  }

  seekCount(pos: number): boolean {
    const l = this.seekLeftText;
    const r = this.seekRightText;
    this.seekTextSet(pos);
    if (l === this.seekLeftText && r === this.seekRightText) {
      return false;
    }
    this.bump();
    return true;
  }

  lingering(now: number): boolean {
    return this.seekEnd >= 0 && this.seekK(now) > 0;
  }

  keyHold(on: boolean, now: number): void {
    if (on === this.keyHeld) {
      return;
    }
    this.keyHeld = on;
    if (on) {
      if (this.fadeAt >= 0 && now >= this.fadeAt) {
        this.revive(now);
      }
      this.fadeAt = -1;
    } else {
      this.restFrom(now);
    }
    this.bump();
  }

  seekFrame(now: number): void {
    const after = toInt(Tok.seekReadoutHold) + toInt(Tok.motion_volumeNumberFade);
    if (this.seekDir === 0
      && ((this.seekOut >= 0 && now >= this.seekOut + toInt(Tok.motion_seekReadoutIn))
        || (this.seekEnd >= 0 && now >= this.seekEnd + after))) {
      this.seekIn = -1;
      this.seekEnd = -1;
      this.seekOut = -1;
    }
  }

  private slide(x: number, y: number, percent: number, pos: VolumePos): VolumeAct {
    const was = this.ly;
    this.ly = y;
    if (this.drag === VolumeDrag.Tap) {
      if (this.tap(x, y)) {
        return VolumeAct.None;
      }
      this.ax = x;
      this.ay = y;
      this.from = percent;
      this.to = percent;
      this.keepPct = percent;
      if (axisOf(f(x - this.x0), f(y - this.y0)) === Axis.Vertical) {
        this.drag = VolumeDrag.Volume;
        return VolumeAct.None;
      }
      this.drag = (this.row && pos.on) ? VolumeDrag.Seek : VolumeDrag.Off;
      if (this.drag === VolumeDrag.Off) {
        return VolumeAct.None;
      }
      this.at = new VolumePos(pos.on, coerceIn(pos.ms, 0, pos.dur), pos.dur, pos.track);
      this.seekToV = this.at.ms;
      this.seekingOn = true;
      this.readoutText = VolumeHud.seekText(this.seekToV, this.at.dur);
      return VolumeAct.Draw;
    }
    if (this.drag === VolumeDrag.Volume) {
      if (percent !== this.keepPct) {
        this.from = percent;
        this.to = percent;
        this.keepPct = percent;
        this.ay = was;
        return VolumeAct.None;
      }
      const stride = f(this.board_.vol_slideStride);
      const d = f(f(this.ay) - f(y)) * this.step;
      const n = coerceIn(this.from + toInt((d + (d < 0 ? -stride : stride) / HALF) / stride), 0, PCT);
      if (n === this.to) {
        return VolumeAct.None;
      }
      this.to = n;
      return VolumeAct.Volume;
    }
    if (this.drag !== VolumeDrag.Seek) {
      return VolumeAct.None;
    }
    const span = HALF * f(Tok.overlayGlyphOffset);
    this.seekToV = coerceIn(this.at.ms + toInt(f(x - this.ax) * this.at.dur / span), 0, this.at.dur);
    const s = VolumeHud.seekText(this.seekToV, this.at.dur);
    if (s === this.readoutText) {
      return VolumeAct.None;
    }
    this.readoutText = s;
    return VolumeAct.Draw;
  }

  private tiltAt(x: number, y: number): void {
    const p = platePose(f(f(x) - f(f(this.w_) / HALF)), f(f(y) - f(f(this.h_) / HALF)),
      f(Tok.vol_tiltReach), f(Tok.vol_tilt));
    this.rx = p.rx;
    this.ry = p.ry;
  }

  tiltK(now: number): number {
    if (!this.tilt) {
      return 0.0;
    }
    if (this.upAt < 0) {
      const e = now - (this.inFrom >= 0 ? this.inFrom : this.tiltDown)
        + toInt(Tok.motion_volumeTiltInLead);
      return lerp(this.tiltFrom, 1.0, Curves.easeOut.at(this.progress(e, toInt(Tok.motion_volumeTiltIn))));
    }
    const start = this.upFrom >= 0 ? this.upFrom : this.upAt;
    const k = f(this.tiltLift * f(1.0 - this.progress(now - start - this.tiltHold(),
      toInt(Tok.motion_volumeTiltReturn))));
    return this.tiltTap ? f(k * f(Tok.motion_volumeTiltTapLevel)) : k;
  }

  tiltFrame(now: number): void {
    if (this.tilt && this.upAt >= 0 && this.upFrom < 0) {
      this.upFrom = Math.max(this.upAt, now - this.tiltHold());
    }
    if (this.tilt && this.upAt < 0 && this.inFrom < 0) {
      this.inFrom = now;
    }
  }

  poseAt(k: number): TiltPose {
    const q = f(k);
    if (this.tiltFrom <= 0 || this.tiltFrom >= 1) {
      return new TiltPose(this.rx * q, this.ry * q);
    }
    const k0 = f(this.tiltFrom);
    const e = (q - k0) / (1 - k0);
    return new TiltPose(this.frx * k0 * (1 - e) + this.rx * e, this.fry * k0 * (1 - e) + this.ry * e);
  }

  pose(now: number): TiltPose {
    return this.poseAt(this.tiltK(now));
  }

  plate(): TiltPose {
    return new TiltPose(this.rx, this.ry);
  }

  pressed(): VolumeHit {
    return this.press;
  }

  pressK(now: number): number {
    if (this.press === VolumeHit.None) {
      return 0.0;
    }
    if (this.pressUp < 0) {
      return 1.0;
    }
    switch (this.pressEnd) {
      case VolumeUp.Acted:
      case VolumeUp.Idle:
        return now < this.pressEndAt() ? 1.0 : 0.0;
      case VolumeUp.Cancelled:
        return f(1.0 - this.progress(now - this.pressUp, toInt(Tok.motion_volumePressOff)));
      default:
        return 1.0;
    }
  }

  private pressEndAt(): number {
    if (this.press === VolumeHit.None || this.pressUp < 0) {
      return -1;
    }
    let d = 0;
    switch (this.pressEnd) {
      case VolumeUp.Idle:
        d = toInt(Tok.motion_touchReturnDelay);
        break;
      case VolumeUp.Acted:
        d = toInt(Tok.motion_volumeTiltTapHold);
        break;
      default:
        d = toInt(Tok.motion_volumePressOff);
        break;
    }
    return this.pressUp + d;
  }

  moving(now: number): boolean {
    if (!this.shownOn) {
      return false;
    }
    const out = toInt(Tok.motion_volumeRestSlow)
      + Math.max(toInt(Tok.motion_volumeRestFast), toInt(Tok.motion_volumeScrimOut));
    const back = toInt(Tok.motion_volumeNumberBack);
    const inMs = toInt(Tok.motion_seekReadoutIn);
    const seekLegs = this.seekIn >= 0 && this.seekK(now) > 0
      && (now < this.seekIn + inMs || (this.seekOut >= 0 && now < this.seekOut + inMs)
        || (this.seekEnd >= 0 && now >= this.seekEnd + toInt(Tok.seekReadoutHold)));
    const legs = (this.closeAt >= 0 && now < this.closeAt + VolumeHud.closeMs())
      || (this.fadeAt >= 0 && now >= this.fadeAt && now < this.fadeAt + out)
      || (!this.heldOn && now >= this.numberAt()
        && now < this.numberAt() + toInt(Tok.motion_volumeNumberFade))
      || (this.chgAt >= 0 && this.numFrom < 1.0 && now < this.chgAt + back)
      || (this.backAt >= 0 && now < this.backAt + back)
      || (this.pressEnd === VolumeUp.Cancelled && now < this.pressEndAt())
      || (this.numCut >= 0 && now < this.numCut + toInt(Tok.motion_volumeNumberFade))
      || seekLegs;
    return now < this.endAt() || legs || this.exitPress.moving(f(now))
      || (this.crossAt >= 0 && now < this.crossAt + VolumeHud.crossMs())
      || (this.tilt && this.upAt >= 0 && this.tiltK(now) > 0)
      || (this.tilt && this.upAt < 0 && this.tiltK(now) < 1.0);
  }

  wakeAt(now: number): number | null {
    const r = (this.tilt && this.upAt >= 0) ? this.upAt + this.tiltHold() : -1;
    const fast = this.fadeAt >= 0 ? this.fadeAt + toInt(Tok.motion_volumeRestSlow) : -1;
    const gone = this.fadeAt >= 0 ? fast + toInt(Tok.motion_volumeScrimOut) : -1;
    const cross = this.crossAt >= 0 ? this.crossAt + VolumeHud.crossMs() : -1;
    const due = this.exitPress.due(f(now));
    const exitDue = due !== null ? toInt(due) : -1;
    const glyphDue = (this.ownsOn && this.glyphAt >= 0) ? this.glyphAt + toInt(Tok.seekHoldMs) : -1;
    const linger = this.seekEnd >= 0 ? this.seekEnd + toInt(Tok.seekReadoutHold) : -1;
    const cands: number[] = [r, this.endAt(), (this.shownOn && !this.heldOn) ? this.numberAt() : -1,
      this.fadeAt, fast, gone, cross, this.pressEndAt(), exitDue, glyphDue, linger];
    let w: number | null = null;
    for (let i = 0; i < cands.length; i++) {
      const c = cands[i];
      if (c > now && (w === null || c < w)) {
        w = c;
      }
    }
    return w;
  }

  static closeMs(): number {
    return Math.max(toInt(Tok.motion_volumeTouchClose),
      toInt(Tok.motion_volumeTouchScrim) - toInt(Tok.motion_volumeTouchScrimLead));
  }

  static crossMs(): number {
    return Math.max(toInt(Tok.motion_volumeTextOutFade), toInt(Tok.motion_volumeTextOut),
      toInt(Tok.motion_volumeTextInAt)
        + Math.max(toInt(Tok.motion_volumeTextIn), toInt(Tok.motion_volumeTextInFade)));
  }

  static numberText(percent: number): string {
    return (percent < PAD ? '0' : '') + percent.toString();
  }

  static seekText(t: number, dur: number): string {
    const s = Math.max(0, toInt(t / MS_S));
    if (dur >= HOUR_MS) {
      return toInt(s / HOUR_S).toString() + ':' + pad2(toInt(s / MIN_S) % MIN_S) + ':' + pad2(s % MIN_S);
    }
    return toInt(s / MIN_S).toString() + ':' + pad2(s % MIN_S);
  }
}
