import { Glyph, Glyphs } from '../gen/Glyphs';
import { Tok } from '../gen/Tok';

/**
 * Icon drawing, ported from kit/Glyph.kt.
 *
 * The icon paths are SVG-like strings drawn into a 32x32 box. Two details must
 * match the original exactly or the icons shift by a pixel:
 *
 *  - Arcs are flattened by hand, 24 steps per full turn, using the endpoint-to-
 *    centre conversion below. Path2D's own SVG parser would use its own arc
 *    algorithm and segment count.
 *  - The icon is placed on a pixel grid through `corner`, so its box always
 *    covers whole pixels.
 */

const HALF = 2.0;
const ARC_STEP = 24.0;
const MIN_STEPS = 2;
const MITER = 4;

/**
 * Rounds to the nearest IEEE-754 single-precision value.
 *
 * Glyph.kt builds its outline from `Offset`, whose coordinates are Kotlin
 * `Float`. The points must carry the same rounding or the flattened arcs land a
 * hair off, which shows up as a shifted pixel once the icon is rasterised.
 */
function fround(v: number): number {
  return Math.fround(v);
}

/** A flattened outline: one point list per subpath, plus whether each is closed. */
export class Outline {
  readonly subs: number[][];
  readonly closed: boolean[];

  constructor(subs: number[][], closed: boolean[]) {
    this.subs = subs;
    this.closed = closed;
  }
}

/**
 * Appends the points of an arc to `p`, as Glyph.kt's `arc` does.
 *
 * Points are flat [x0, y0, x1, y1, ...] pairs. The radius grows when the
 * endpoints are further apart than the diameter, and the arc is split into
 * `ceil(|dt| / (PI / 24))` segments, at least 2.
 */
function arc(p: number[], x1: number, y1: number, r0: number, large: boolean, sweep: boolean, x2: number, y2: number): void {
  let r = r0;
  const dx = (x1 - x2) / HALF;
  const dy = (y1 - y2) / HALF;
  const l = (dx * dx + dy * dy) / (r * r);
  if (l > 1) {
    r *= Math.sqrt(l);
  }
  const num = r * r * r * r - r * r * dy * dy - r * r * dx * dx;
  const den = r * r * dy * dy + r * r * dx * dx;
  let co = den > 0 && num > 0 ? Math.sqrt(num / den) : 0.0;
  if (large === sweep) {
    co = -co;
  }
  const cxp = co * dy;
  const cyp = -co * dx;
  const cx = cxp + (x1 + x2) / HALF;
  const cy = cyp + (y1 + y2) / HALF;
  const t1 = Math.atan2((dy - cyp) / r, (dx - cxp) / r);
  let dt = Math.atan2((-dy - cyp) / r, (-dx - cxp) / r) - t1;
  if (!sweep && dt > 0) {
    dt -= HALF * Math.PI;
  }
  if (sweep && dt < 0) {
    dt += HALF * Math.PI;
  }
  const n = Math.max(MIN_STEPS, Math.ceil(Math.abs(dt) / (Math.PI / ARC_STEP)));
  for (let i = 1; i <= n; i++) {
    const t = t1 + dt * i / n;
    // Glyph.kt stores these in an Offset, whose coordinates are Float.
    p.push(fround(cx + r * Math.cos(t)), fround(cy + r * Math.sin(t)));
  }
}

/**
 * Flattens a path string into an outline, as Glyph.kt's `outline` does.
 *
 * Supports the commands the icon set uses: M, L, H, V, A and Z. A path that
 * does not start with M opens an implicit subpath at the origin.
 */
export function outline(d: string): Outline {
  const subs: number[][] = [];
  const closed: boolean[] = [];
  const tokens = d.trim().split(/\s+/);
  let i = 0;
  let x = 0.0;
  let y = 0.0;
  // Glyph.kt's `at()`: the pen stays Double, each emitted point is Float.
  const at = (): number[] => [fround(x), fround(y)];
  while (i < tokens.length) {
    const c = tokens[i++];
    if (c !== 'M' && subs.length === 0) {
      subs.push(at());
      closed.push(false);
    }
    switch (c) {
      case 'M':
        x = parseFloat(tokens[i++]);
        y = parseFloat(tokens[i++]);
        subs.push(at());
        closed.push(false);
        break;
      case 'L':
        x = parseFloat(tokens[i++]);
        y = parseFloat(tokens[i++]);
        subs[subs.length - 1].push(...at());
        break;
      case 'H':
        x = parseFloat(tokens[i++]);
        subs[subs.length - 1].push(...at());
        break;
      case 'V':
        y = parseFloat(tokens[i++]);
        subs[subs.length - 1].push(...at());
        break;
      case 'A': {
        const r = parseFloat(tokens[i++]);
        i++; // x-axis rotation, unused: the icon set only has circular arcs
        i++;
        const large = parseFloat(tokens[i++]) !== 0.0;
        const sweep = parseFloat(tokens[i++]) !== 0.0;
        const nx = parseFloat(tokens[i++]);
        const ny = parseFloat(tokens[i++]);
        arc(subs[subs.length - 1], x, y, r, large, sweep, nx, ny);
        x = nx;
        y = ny;
        break;
      }
      case 'Z':
        closed[closed.length - 1] = true;
        break;
      default:
        break;
    }
  }
  return new Outline(subs, closed);
}

/**
 * The paths an icon draws, cached per icon and per pixel size.
 *
 * Compose caches a `Path` built for one slot size; the same is done here so a
 * scrolling list does not rebuild identical paths every frame.
 */
export class GlyphCache {
  private static readonly outlines = new Map<Glyph, Outline>();
  private static readonly sized = new Map<string, CachedPath>();
  static builds: number = 0;

  /** The path for `g` at `slotPx`, in a box of `slotPx` pixels. */
  static path(g: Glyph, slotPx: number): Path2D {
    const key = `${g.name}|${slotPx}`;
    const hit = GlyphCache.sized.get(key);
    if (hit !== undefined) {
      return hit.path;
    }
    let o = GlyphCache.outlines.get(g);
    if (o === undefined) {
      o = outline(g.path);
      GlyphCache.outlines.set(g, o);
    }
    const px = Math.trunc(slotPx);
    // Glyph.kt's path() does this arithmetic in Float throughout: `mid`,
    // `half` and `k` are Float and so is each outline coordinate.
    const k = fround(slotPx / Glyphs.box);
    const mid = fround(px / HALF);
    const half = fround(Glyphs.box / HALF);
    const p = new Path2D();
    for (let s = 0; s < o.subs.length; s++) {
      const pts = o.subs[s];
      p.moveTo(fround(mid + fround(fround(pts[0] - half) * k)), fround(mid + fround(fround(pts[1] - half) * k)));
      for (let q = 2; q < pts.length; q += 2) {
        p.lineTo(fround(mid + fround(fround(pts[q] - half) * k)), fround(mid + fround(fround(pts[q + 1] - half) * k)));
      }
      if (o.closed[s]) {
        p.closePath();
      }
    }
    GlyphCache.sized.set(key, new CachedPath(p));
    GlyphCache.builds++;
    return p;
  }

  /** How far an icon's stroke extends, in pixels, as GlyphCache.glyph computes it. */
  static strokeWidth(g: Glyph, slotPx: number): number {
    return fround(Glyphs.stroke * fround(slotPx / Glyphs.box));
  }

  static fill(g: Glyph): boolean {
    return g.fill;
  }
}

class CachedPath {
  readonly path: Path2D;

  constructor(path: Path2D) {
    this.path = path;
  }
}

/** Glyph.kt's `corner`: the top-left pixel of the icon box centred on `c`. */
function corner(c: number, px: number): number {
  return Math.floor(c) - (px >> 1);
}

/** Glyph.kt's `boxCenter`: the centre of a box snapped onto the pixel grid. */
function boxCenter(c: number, px: number): number {
  return corner(c, px) + px / HALF;
}

/** Glyph.kt's `boxCenter(c: Offset, px)`. */
export function boxCenterAt(x: number, y: number, px: number): number[] {
  const p = Math.trunc(px);
  return [boxCenter(x, p), boxCenter(y, p)];
}

/** A canvas 2D context, narrowed to what the drawing primitives need. */
export interface Painter {
  save(): void;
  restore(): void;
  translate(x: number, y: number): void;
  scale(x: number, y: number): void;
  fillStyle: string | number;
  strokeStyle: string | number;
  lineWidth: number;
  lineJoin: 'bevel' | 'miter' | 'round';
  lineCap: 'butt' | 'round' | 'square';
  miterLimit: number;
  globalAlpha: number;
  fill(path: Path2D): void;
  /** Called with no argument after `beginPath`, as Canvas2D's `stroke()` is. */
  stroke(path?: Path2D): void;
  beginPath(): void;
  arc(x: number, y: number, radius: number, startAngle: number, endAngle: number, counterclockwise?: boolean): void;
  rect(x: number, y: number, w: number, h: number): void;
  fillRect(x: number, y: number, w: number, h: number): void;
  strokeRect(x: number, y: number, w: number, h: number): void;
  clearRect(x: number, y: number, w: number, h: number): void;
  clip(): void;
}

/** Sets the colour and alpha a primitive draws with. */
function inkOn(p: Painter, color: string, alpha: number): void {
  p.fillStyle = color;
  p.strokeStyle = color;
  p.globalAlpha = alpha;
}

/**
 * Draws icon `g` centred on (cx, cy) in a box of `slotPx` pixels, as
 * Glyph.kt's `glyph`.
 *
 * `scale` scales about the box centre, used by the press animation.
 */
export function glyph(p: Painter, g: Glyph, cx: number, cy: number, slotPx: number, color: string, alpha: number, scale: number = 1): void {
  const px = Math.trunc(slotPx);
  const mid = px / HALF;
  const path = GlyphCache.path(g, slotPx);
  p.save();
  p.translate(corner(cx, px), corner(cy, px));
  if (scale !== 1) {
    p.translate(mid, mid);
    p.scale(scale, scale);
    p.translate(-mid, -mid);
  }
  inkOn(p, color, alpha);
  if (g.fill) {
    p.fill(path);
  } else {
    p.lineWidth = GlyphCache.strokeWidth(g, slotPx);
    p.lineJoin = 'miter';
    p.lineCap = 'butt';
    p.miterLimit = MITER;
    p.stroke(path);
  }
  p.restore();
}

/** Glyph.kt's `ring`: a stroked circle centred on (cx, cy). */
export function ring(p: Painter, cx: number, cy: number, diameterPx: number, strokePx: number, color: string, alpha: number, scale: number = 1): void {
  const d = diameterPx * scale;
  const w = strokePx * scale;
  const c = boxCenterAt(cx, cy, diameterPx);
  p.save();
  inkOn(p, color, alpha);
  p.beginPath();
  p.arc(c[0], c[1], (d - w) / HALF, 0, Math.PI * HALF);
  p.lineWidth = w;
  p.stroke();
  p.restore();
}

/** Glyph.kt's `arc`: a stroked arc from `startDeg`, sweeping `sweepDeg`. */
export function arcStroke(p: Painter, cx: number, cy: number, diameterPx: number, strokePx: number,
  startDeg: number, sweepDeg: number, color: string, alpha: number): void {
  const r = (diameterPx - strokePx) / HALF;
  const c = boxCenterAt(cx, cy, diameterPx);
  p.save();
  inkOn(p, color, alpha);
  p.beginPath();
  // Canvas measures angles from the positive x-axis clockwise, as Compose's
  // drawArc does, so the degrees carry over unchanged.
  p.arc(c[0], c[1], r, startDeg * Math.PI / 180, (startDeg + sweepDeg) * Math.PI / 180, sweepDeg < 0);
  p.lineWidth = strokePx;
  p.stroke();
  p.restore();
}

const WIFI_PARTS: Glyph[] = [Glyphs.wifiDot, Glyphs.wifiArc1, Glyphs.wifiArc2];

/**
 * Glyph.kt's `wifi`: the signal icon at `level` bars, dimming the bars above
 * the level. A negative level draws every bar at full alpha.
 */
export function wifi(p: Painter, cx: number, cy: number, slotPx: number, level: number, color: string, alpha: number): void {
  for (let i = 0; i < WIFI_PARTS.length; i++) {
    const a = level < 0 || i < level ? alpha : alpha * Tok.alpha_low;
    glyph(p, WIFI_PARTS[i], cx, cy, slotPx, color, a);
  }
}
