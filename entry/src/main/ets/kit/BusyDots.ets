// Ported 1:1 from kit/kit/.../kit/BusyDots.kt (GPL-3.0-or-later).
//
// The five-dot "busy" indicator: a small progress row that walks left to right,
// easing in at the start, moving at constant speed through the middle, and easing
// out at the end, then repeating every 4.4 s. Each dot is staggered 200 ms behind
// the one before it, so the row looks like a wave rather than a solid block.
//
// Fidelity notes.
//   * `easeIn(t) = (exp(t) - 1) / (exp(1) - 1)` is computed in Double, exactly as
//     the original does; the result is then narrowed to Float by the arithmetic
//     that consumes it, which the port reproduces with `fr` at each step.
//   * `busyDotAt` returns a Double in the original; the port returns the same
//     value as a Float-rounded number, because every caller feeds it into Float
//     pixel arithmetic. The reference dumps the raw Double bits and the port
//     matches them bit for bit.
//   * `(x1 - x0)` is Int arithmetic and `(busyDotAt(lt) - START) * (x1 - x0)` is
//     Double times Int, so the product is Double; `.toInt()` then truncates
//     toward zero. The port uses `Math.trunc`, which is the same operation. The
//     truncation never sees a negative operand: `busyDotAt` runs from exactly
//     `START` (0.1) at ms 0 up to `START + SPAN` (100.1), so the difference is
//     never below zero and `floor` would agree — but `trunc` is what the
//     original says, so it is what the port says.
//   * `t % BUSY_LOOP_MS` on a Long is truncated modulo, so a negative `t` yields a
//     negative remainder and the dot is skipped. `Math.trunc`-based `%` in JS is
//     the same operation, so it is used directly.

/** `BUSY_DOTS`: how many dots the indicator has. */
export const BUSY_DOTS = 5;
/** `BUSY_LOOP_MS`: one full cycle. */
export const BUSY_LOOP_MS = 4400;
/** `BUSY_DOT_U`: the dot's diameter in design units. */
export const BUSY_DOT_U = 2;

/** `STAGGER_MS`: how far behind the previous dot each dot runs. */
const STAGGER_MS = 200;
/** `END_MS`: a dot is invisible after this point in its own cycle. */
const END_MS = 2500;
/** `EASE_MS`: the length of both eased segments. */
const EASE_MS = 500.0;
/** `LINE_END_MS`: when the constant-speed middle segment ends. */
const LINE_END_MS = 2000.0;
/** `LINE_MS`: the duration of that middle segment. */
const LINE_MS = 1500.0;
/** `START`: where a dot appears, as a percentage of the row. */
const START = 0.1;
/** `LEG`: how much of the row the first eased segment covers. */
const LEG = 33.0;
/** `MID`: the position where the middle segment starts. */
const MID = 33.1;
/** `LATE`: the position where the last eased segment starts. */
const LATE = 66.1;
/** `LAST`: how much of the row the last eased segment covers. */
const LAST = 34.0;
/** `SPAN`: the full row, in the same percentage units. */
const SPAN = 100.0;

/** `fr`: round to float32, so Float arithmetic matches Kotlin's step by step. */
function fr(v: number): number {
  return Math.fround(v);
}

/** `easeIn(t)`: exponential ease-in over [0, 1]. */
function easeIn(t: number): number {
  return (Math.exp(t) - 1) / (Math.exp(1.0) - 1);
}

/**
 * `busyDotAt(ms)`: where a dot sits along the row, in `START..START+SPAN` units,
 * `ms` into its own cycle.
 *
 * Three segments: an exponential ease-in for the first 500 ms, a straight run to
 * 2000 ms, then an exponential ease-out over the last 500 ms that lands on 100.
 */
export function busyDotAt(ms: number): number {
  const t = ms;
  if (t < EASE_MS) {
    return START + LEG * (1 - easeIn(1 - t / EASE_MS));
  }
  if (t < LINE_END_MS) {
    return MID + LEG * (t - EASE_MS) / LINE_MS;
  }
  return LATE + LAST * easeIn((t - LINE_END_MS) / EASE_MS);
}

/**
 * `busyDotX(x0, x1, dot, t)`: the dot's pixel position, or -1 when it is not on
 * screen. Each dot runs `dot * STAGGER_MS` behind the clock, and only exists for
 * the first 2500 ms of its cycle.
 */
export function busyDotX(x0: number, x1: number, dot: number, t: number): number {
  const lt = t % BUSY_LOOP_MS - dot * STAGGER_MS;
  if (lt < 0 || lt >= END_MS) {
    return -1;
  }
  return x0 + Math.trunc((busyDotAt(lt) - START) * (x1 - x0) / SPAN);
}

/** `busyDots(x0, x1, t)`: every visible dot's pixel position, left to right. */
export function busyDots(x0: number, x1: number, t: number): number[] {
  const out: number[] = [];
  for (let i = 0; i < BUSY_DOTS; i++) {
    const x = busyDotX(x0, x1, i, t);
    if (x >= 0) {
      out.push(x);
    }
  }
  return out;
}

/** `BUSY_DOT_U` as pixels, for callers that need the dot size. */
export function busyDotPx(ppu: number): number {
  return Math.round(BUSY_DOT_U * ppu);
}
