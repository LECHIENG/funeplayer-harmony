// Ported 1:1 from kit/kit/.../kit/Toast.kt (state machine + geometry)
// (GPL-3.0-or-later).
//
// The toast: the little band that slides down from the top of the screen (or up
// from the bottom) when a track starts, showing "Artist — Title", and that can be
// tapped to open the queue. This file is `toastPlace`, `toastOver`,
// `toastSurface`, `expOut6Inverse`, `ToastLook`, `Toast` and `ToastInk`.
//
// Fidelity notes.
//   * `phase(now)` is the single source of truth: `In`, `Hold`, `Out` or `Hidden`,
//     derived from `phase0` plus the three timestamps. Every other accessor calls
//     it, so the port does too — computing a phase once and passing it around
//     would let two readers disagree.
//   * The un-placed branch of `phase` is the one subtle case: before the first
//     `frame()` call the toast has no surface, so its lifetime is measured from
//     `inAt` and it can go straight from `In` to `Hidden` without ever passing
//     through `Hold` or `Out`. The port keeps that branch verbatim.
//   * `show()` re-entering during `In` or `Hold` only swaps the text and, for a
//     non-track toast, drops the press — it does not restart the timer. Only a
//     toast that is `Out` or `Hidden` restarts, and it inherits the current `pos`
//     and `fade` as its starting point, so a repeated toast slides from wherever
//     the old one had got to.
//   * `holdAt` is `now + inMs * (1 - inFrom)` truncated, so a toast that restarts
//     part-way through its rise holds for less time.
//   * `pos` divides in Float (`e.toFloat() / d`), so each of those is frounded;
//     `progress` coerces to 0..1 in Float.
//   * `outMs()` takes the later of the two exit animations: the fade starts at
//     `toastOutAt` and the slide at `toastOutMoveAt`, and the phase lasts until
//     both are done.
//   * `fade()` during `In` interpolates from `fadeFrom` to 1 across the remaining
//     travel, which is why a restarting toast does not flash. During `Out` it uses
//     `Curves.easeOut`, which is `t * (2 - t)`.
//   * `heightPx` switches between the two-line and one-line heights on `typed`.
//   * `stripY` rounds the travel with `roundToInt` — ties toward +Infinity, which
//     `Math.round` also does.
//   * `hitRect` returns null unless the toast is a track toast and has begun to
//     appear, so a non-track toast is never tappable.
//   * `look` returns null when either the position or the fade is non-positive, so
//     a toast that has faded out draws nothing even if it has not finished sliding.
//   * `wakeAt` returns the earlier of the hold's end and the press's next due
//     time, so the frame pump wakes for whichever comes first.
//   * A top toast rests on `topPx`, the status inset the host hands to `frame`
//     beside the bottom's `surfacePx`. The original hides the system status bar
//     (`Platform.kt:47`) and draws its own status line at `Tok.statusTop`, so its
//     top toast rests on window y=0 and covers that line. HarmonyOS keeps the
//     system bar visible over the full-screen window, so a toast resting on y=0
//     is painted under the system clock; the port rests it on the inset instead
//     and the rise travel moves with it. `stripY`, `rect` and `hitRect` read the
//     one field, and `frame`'s default of 0 is the original geometry.
//   * `ToastInk` carries the three measured words; the port keeps the class so the
//     painter has the same shape to fill.
//   * The drawing (`DrawScope.toast`), the composable (`ToastStrip`) and
//     `toastLineFits` (which needs the pen) are not ported here.
//   * `Edges.around` at the bottom of the file is the composable's hit-splitting
//     helper; it belongs to the touch layer, not the state machine.

import { Edges } from './Edges';
import { Scale, px } from './Fonts';
import { Tok } from '../gen/Tok';
import { Curves } from './motion/Curves';
import { OverKind, Press } from './motion/Motion';
import { Glow } from './Glow';
import { navBand } from './Ground';
import { Word } from './text/Words';

/** `BISECT`: bisection steps in `expOut6Inverse`. */
const BISECT = 17;
/** `HALF`: the divisor in the bisection midpoint. */
const HALF = 2;

/** `f`: round to float32, so Float arithmetic matches Kotlin's step by step. */
function f(v: number): number {
  return Math.fround(v);
}

/** `ToastPlace`: which edge the toast is anchored to. */
export enum ToastPlace {
  Top = 0,
  Bottom = 1,
}

/** `Phase`: the toast's position in its own life cycle. */
enum Phase {
  Hidden = 0,
  In = 1,
  Hold = 2,
  Out = 3,
}

/**
 * `toastPlace(over, closing, nowPlaying, holdUp)`: which edge a toast belongs on.
 *
 * A sheet, a keyboard or a held dialog pushes the toast up; so does the Now
 * Playing screen, which has no room at the foot. A closing overlay does not.
 */
export function toastPlace(over: OverKind | null, closing: boolean, nowPlaying: boolean,
  holdUp: boolean = false): ToastPlace {
  const up = (over === OverKind.Sheet || over === OverKind.Keyboard ||
    (over === OverKind.Dlg && holdUp)) && !closing;
  return up || nowPlaying ? ToastPlace.Top : ToastPlace.Bottom;
}

/**
 * `toastOver(over, holdUp)`: whether a toast draws above the given overlay.
 *
 * A sheet, the adjust HUD and the keyboard sit under the toast; a held dialog sits
 * under it too. Jump and volume overlays sit above it, so the toast goes behind.
 */
export function toastOver(over: OverKind | null, holdUp: boolean = false): boolean {
  if (over === null || over === OverKind.Sheet || over === OverKind.Adjust ||
    over === OverKind.Keyboard) {
    return true;
  }
  if (over === OverKind.Dlg) {
    return holdUp;
  }
  // OverKind.Jump, OverKind.Volume
  return false;
}

/**
 * `toastSurface(s, navHere)`: the pixel height a bottom toast rests on.
 *
 * With the navigation band showing, a bottom toast sits on top of it; otherwise it
 * sits on the window's bottom edge.
 */
export function toastSurface(s: Scale, navHere: boolean): number {
  return navHere ? navBand(s).y0 : s.heightPx;
}

/**
 * `expOut6Inverse(e)`: the input that makes `expOut6` return `e`.
 *
 * Seventeen bisections of [0, 1], keeping the upper bound, so the result is the
 * smallest sample whose curve value reaches `e`. Used to start an exit animation
 * from the position the enter animation had reached.
 */
export function expOut6Inverse(e: number): number {
  let lo = 0;
  let hi = 1;
  for (let i = 0; i < BISECT; i++) {
    const mid = f(f(lo + hi) / HALF);
    if (Curves.expOut6.at(mid) < e) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return hi;
}

/** `ToastLook`: one frame's worth of toast geometry, ready to draw. */
export class ToastLook {
  readonly y: number;
  readonly h: number;
  readonly stripBottom: number;
  readonly scrim: number;
  readonly clip: Edges;
  readonly alpha: number;
  readonly lit: number;

  constructor(y: number, h: number, stripBottom: number, scrim: number, clip: Edges,
    alpha: number, lit: number) {
    this.y = y;
    this.h = h;
    this.stripBottom = stripBottom;
    this.scrim = scrim;
    this.clip = clip;
    this.alpha = alpha;
    this.lit = lit;
  }
}

/** `Toast`: the state machine behind the toast band. */
export class Toast {
  private phase0: Phase = Phase.Hidden;
  private inAt: number = 0;
  private inFrom: number = 0;
  private fadeFrom: number = 0;
  private holdAt: number = 0;
  /** `artist`: the measured artist string, as the last `show` set it. */
  artist: string = '';
  /** `title`: the measured title string, as the last `show` set it. */
  title: string = '';
  /** `typed`: whether the toast is showing a typed line (one-line height). */
  typed: boolean = false;
  private track: boolean = false;
  private target: boolean = false;
  /** `placed`: whether `frame` has told the toast which surface it is on. */
  placed: boolean = false;
  /** `place`: the edge the toast is anchored to. */
  place: ToastPlace = ToastPlace.Top;
  private drawnE: number = -1;
  private drawnF: number = -1;
  /** `shows`: how many times a toast has been raised, for the key. */
  shows: number = 0;
  private bottomPx: number = 0;
  /** `topPx`: the pixel height a top toast rests under (the status inset). */
  private topPx: number = 0;
  /** `press`: the press animation for a tapped toast. */
  readonly press: Press = new Press();
  /** `glow`: the glow behind a tapped toast. */
  readonly glow: Glow = new Glow();

  /** `bottom`: whether the toast is anchored to the bottom edge. */
  get bottom(): boolean {
    return this.placed && this.place === ToastPlace.Bottom;
  }

  /** `isTrack`: whether the current toast opens the queue when tapped. */
  get isTrack(): boolean {
    return this.track;
  }

  /** `inMs()`: how long the enter animation lasts. */
  private inMs(): number {
    return Tok.motion_toastRise;
  }

  /** `outMs()`: how long the exit lasts, from the later of its two animations. */
  private outMs(): number {
    return Math.max(Tok.motion_toastOutAt + Tok.motion_toastOut,
      Tok.motion_toastOutMoveAt + Tok.motion_toastOutMove);
  }

  /** `progress(e, d)`: `e / d` clamped to 0..1, or 1 when `d` is non-positive. */
  private progress(e: number, d: number): number {
    if (d <= 0) {
      return 1;
    }
    return Math.min(1, Math.max(0, f(e / d)));
  }

  /**
   * `show(now, artist, title, track, typed)`: raise a toast, or retarget one.
   *
   * A toast already rising or holding only swaps its text — the timer keeps
   * running. A toast that is leaving, or gone, restarts from its current position
   * and opacity.
   */
  show(now: number, artist: string, title: string, track: boolean = false,
    typed: boolean = false): void {
    this.shows++;
    const p = this.phase(now);
    this.typed = typed;
    if (p === Phase.In || p === Phase.Hold) {
      this.artist = artist;
      this.title = title;
      this.track = track;
      if (!track) {
        this.press.drop();
        this.target = false;
      }
      if (p === Phase.Hold) {
        this.holdAt = now;
      }
      return;
    }
    this.fadeFrom = p === Phase.Out ? this.fade(now) : 0;
    this.inFrom = p === Phase.Out ? this.pos(now) : 0;
    this.inAt = now;
    this.placed = p === Phase.Out;
    this.holdAt = now + Math.trunc(this.inMs() * f(1 - this.inFrom));
    this.artist = artist;
    this.title = title;
    this.track = track;
    this.reset();
    this.phase0 = Phase.In;
  }

  /** `frame(p, surfacePx, now)`: adopt a surface and sample the current position. */
  frame(p: ToastPlace, surfacePx: number, now: number, topPx: number = 0): void {
    this.bottomPx = surfacePx;
    this.topPx = topPx;
    if (!this.placed && this.phase(now) !== Phase.Hidden) {
      this.place = p;
      this.placed = true;
      this.inAt = now;
      this.holdAt = now + Math.trunc(this.inMs() * f(1 - this.inFrom));
    }
    this.drawnE = this.pos(now);
    this.drawnF = this.fade(now);
  }

  /** `opened(over, nowPlaying, now, holdUp)`: react to an overlay opening. */
  opened(over: OverKind, nowPlaying: boolean, now: number, holdUp: boolean = false): void {
    if (toastPlace(over, false, nowPlaying, holdUp) === ToastPlace.Top) {
      this.toTop(now);
    }
  }

  /** `toTop(now)`: move a bottom toast to the top, continuing its rise. */
  toTop(now: number): void {
    if (!this.bottom) {
      return;
    }
    if (this.phase(now) === Phase.In) {
      this.fadeFrom = this.fade(now);
      this.inFrom = Math.min(1, f(this.inFrom + this.progress(now - this.inAt, this.inMs())));
      this.inAt = now;
      this.place = ToastPlace.Top;
      this.holdAt = now + Math.trunc(this.inMs() * f(1 - this.inFrom));
      return;
    }
    this.place = ToastPlace.Top;
  }

  /** `hide()`: drop the toast immediately. */
  hide(): void {
    if (this.phase0 === Phase.Hidden) {
      return;
    }
    this.phase0 = Phase.Hidden;
    this.reset();
    this.shows++;
  }

  /** `hideTrack()`: hide only if the current toast is a track toast. */
  hideTrack(): void {
    if (this.track) {
      this.hide();
    }
  }

  /** `visible(now)`: whether the toast exists at all. */
  visible(now: number): boolean {
    return this.phase(now) !== Phase.Hidden;
  }

  /** `showing(now)`: whether the toast is rising or holding. */
  showing(now: number): boolean {
    const p = this.phase(now);
    return p === Phase.In || p === Phase.Hold;
  }

  /** `holdEnd()`: when the hold ends and the exit begins. */
  holdEnd(): number {
    return this.holdAt + Tok.motion_toastHold;
  }

  /** `moving(now)`: whether the toast still needs another frame. */
  moving(now: number): boolean {
    const p = this.phase(now);
    if (p === Phase.In || p === Phase.Out) {
      return true;
    }
    return p !== Phase.Hidden &&
      (this.press.stale(f(now)) || this.pos(now) !== this.drawnE || this.fade(now) !== this.drawnF);
  }

  /** `wakeAt(now)`: the next moment the toast needs a frame, or null. */
  wakeAt(now: number): number | null {
    const w = this.phase(now) === Phase.Hold ? this.holdAt + Tok.motion_toastHold : null;
    const d = this.press.due(f(now));
    const dCeil = d === null ? null : Math.ceil(d);
    if (w === null) {
      return dCeil;
    }
    if (dCeil === null) {
      return w;
    }
    return Math.min(w, dCeil);
  }

  /** `down(now)`: a finger went down on the toast. */
  down(now: number): void {
    this.press.down(f(now));
    this.target = true;
  }

  /** `tap(now)`: the finger came up; true if it landed on a track toast. */
  tap(now: number): boolean {
    this.press.tap(f(now));
    const t = this.target;
    this.target = false;
    return t;
  }

  /** `cancel(now)`: the gesture was cancelled. */
  cancel(now: number): void {
    this.press.cancel(f(now));
    this.target = false;
  }

  /** `reset()`: drop the press animation and the tap target. */
  reset(): void {
    this.press.reset();
    this.target = false;
  }

  /** `phase(now)`: where the toast is in its life cycle. */
  private phase(now: number): Phase {
    if (this.phase0 === Phase.Hidden) {
      return Phase.Hidden;
    }
    const hold = Tok.motion_toastHold;
    const out = this.outMs();
    if (!this.placed) {
      return now < this.inAt + this.inMs() + hold + out ? Phase.In : Phase.Hidden;
    }
    const end = this.holdAt + hold;
    if (now < this.holdAt) {
      return Phase.In;
    }
    if (now < end) {
      return Phase.Hold;
    }
    if (now < end + out) {
      return Phase.Out;
    }
    return Phase.Hidden;
  }

  /** `pos(now)`: how far the toast has travelled, 0..1. */
  pos(now: number): number {
    const p = this.phase(now);
    if (p === Phase.In) {
      return this.placed ? Math.min(1, f(this.inFrom + this.progress(now - this.inAt, this.inMs()))) : 0;
    }
    if (p === Phase.Hold) {
      return 1;
    }
    if (p === Phase.Out) {
      return f(1 - this.progress(
        now - this.holdAt - Tok.motion_toastHold - Tok.motion_toastOutMoveAt,
        Tok.motion_toastOutMove));
    }
    return 0;
  }

  /** `fade(now)`: the toast's opacity, 0..1. */
  fade(now: number): number {
    const p = this.phase(now);
    if (p === Phase.In) {
      if (this.inFrom >= 1) {
        return 1;
      }
      return f(this.fadeFrom +
        f(f(f(1 - this.fadeFrom) * f(this.pos(now) - this.inFrom)) / f(1 - this.inFrom)));
    }
    if (p !== Phase.Out) {
      return this.pos(now);
    }
    const t = now - this.holdAt - Tok.motion_toastHold - Tok.motion_toastOutAt;
    return f(1 - Curves.easeOut.at(this.progress(t, Tok.motion_toastOut)));
  }

  /** `heightPx(s)`: the toast band's height. */
  heightPx(s: Scale): number {
    return px(this.typed ? Tok.toastLineHeight : Tok.toastHeight, s.ppu);
  }

  /** `stripY(s, e)`: the toast band's top edge at travel `e`. */
  stripY(s: Scale, e: number): number {
    if (this.bottom) {
      return this.bottomPx - this.heightPx(s) +
        Math.round(f(f(Tok.motion_toastTravel * f(1 - e)) * f(s.ppu)));
    }
    return this.topPx +
      Math.round(f(f(f(-Tok.motion_toastTravel) * f(1 - e)) * f(s.ppu)));
  }

  /** `rect(s)`: the toast band's resting rectangle. */
  rect(s: Scale): Edges {
    if (this.bottom) {
      return new Edges(0, this.bottomPx - this.heightPx(s), s.widthPx, this.bottomPx);
    }
    return new Edges(0, this.topPx, s.widthPx, this.topPx + this.heightPx(s));
  }

  /** `hitRect(s, now)`: the tappable rectangle, or null when there is none. */
  hitRect(s: Scale, now: number): Edges | null {
    const e = this.pos(now);
    if (e <= 0 || !this.isTrack) {
      return null;
    }
    const h = this.heightPx(s);
    const travel = Math.round(f(f(Tok.motion_toastTravel * f(1 - e)) * f(s.ppu)));
    if (this.bottom) {
      return new Edges(0, this.bottomPx - h + travel, s.widthPx, this.bottomPx);
    }
    return new Edges(0, this.topPx - travel, s.widthPx, this.topPx + h - travel);
  }

  /** `look(s, now)`: everything the painter needs, or null when invisible. */
  look(s: Scale, now: number): ToastLook | null {
    const e = this.pos(now);
    const fade = this.fade(now);
    if (e <= 0 || fade <= 0) {
      return null;
    }
    const y = this.stripY(s, e);
    const h = this.heightPx(s);
    const bottomEdge = this.bottom ? Math.min(y + h, this.bottomPx) : y + h;
    let clip: Edges;
    if (this.typed) {
      clip = new Edges(px(s.board.toastLineX, s.ppu), y,
        px(s.w - Tok.toastLineEnd, s.ppu), bottomEdge);
    } else {
      clip = new Edges(px(Tok.edge, s.ppu), y, px(s.w - Tok.edge, s.ppu), bottomEdge);
    }
    return new ToastLook(y, h, bottomEdge, fade, clip, fade, this.press.look(f(now)));
  }
}

/** `ToastInk`: the three measured words a toast draws. */
export class ToastInk {
  readonly artist: Word;
  readonly title: Word;
  readonly line: Word;

  constructor(artist: Word, title: Word, line: Word = Word.none) {
    this.artist = artist;
    this.title = title;
    this.line = line;
  }
}
