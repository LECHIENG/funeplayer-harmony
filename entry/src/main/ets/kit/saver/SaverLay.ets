// Ported from kit/kit/.../kit/saver/SaverLay.kt + kit/screens/.../saver/SaverSlotRead.kt
// (GPL-3.0-or-later) and the tile cache half of SaverPaint.kt (`SaverTiles`):
// the cover-tile slot pipeline — square slot pixels decoded once per track/art,
// tile rasters reused across scenes, late swap when the slot changes, and
// `retain` pruning so a reused tile is never decoded twice.

import { image } from '@kit.ImageKit';
import { PixelArt, squarePixelArt } from '../art/Art';

let SLOT_ID: number = 0;
let ART_ID: number = 0;
const PIX_BYTES: number = 4;
const OPAQUE: number = 0xFF000000;

/** SaverSlot: the square pixel array of the cover art, at `side`×`side`. */
export class SaverSlot {
  pixels: Int32Array | null;
  readonly side: number;
  readonly id: number;

  constructor(pixels: Int32Array, side: number) {
    this.pixels = pixels;
    this.side = side;
    this.id = ++SLOT_ID;
  }

  /** SlotPixels.same: same side and identical pixels. */
  same(o: SaverSlot | null): boolean {
    if (o === null || o === this || o.side !== this.side) {
      return false;
    }
    const a = this.pixels;
    const b = o.pixels;
    if (a === null || b === null || a.length !== b.length) {
      return false;
    }
    for (let i = 0; i < a.length; i++) {
      if (a[i] !== b[i]) {
        return false;
      }
    }
    return true;
  }
}

/** SaverTile: what one Src.Art lane asks to draw — a slot or a raw art bitmap. */
export class SaverTile {
  readonly art: image.PixelMap | null;
  readonly slot: SaverSlot | null;
  readonly w: number;
  readonly h: number;
  readonly angle: number;
  readonly dx: number;
  readonly dy: number;
  readonly artId: number;

  constructor(art: image.PixelMap | null, w: number, h: number, angle: number,
    dx: number = 0, dy: number = 0, slot: SaverSlot | null = null) {
    this.art = art;
    this.slot = slot;
    this.w = w;
    this.h = h;
    this.angle = angle;
    this.dx = dx;
    this.dy = dy;
    this.artId = art === null ? 0 : ++ART_ID;
  }

  /** Cache key: slot/art identity plus the tile geometry. */
  key(): string {
    const owner = this.slot !== null ? `s${this.slot.id}` : `a${this.artId}`;
    return `${owner}|${this.w}x${this.h}@${this.angle}/${this.dx},${this.dy}`;
  }
}

/** SaverRaster: a ready-to-draw bitmap and its pixel offset from the pen. */
export class TileRaster {
  readonly pm: image.PixelMap | null;
  readonly art: image.PixelMap | null;
  readonly w: number;
  readonly h: number;
  readonly x: number;
  readonly y: number;

  constructor(pm: image.PixelMap | null, art: image.PixelMap | null,
    w: number, h: number, x: number, y: number) {
    this.pm = pm;
    this.art = art;
    this.w = w;
    this.h = h;
    this.x = x;
    this.y = y;
  }
}

/** slotArt: square centre art at `min(side, m)` with opaque alpha. */
export function slotArt(map: image.PixelMap, side: number): SaverSlot | null {
  if (side <= 0) {
    return null;
  }
  const info = map.getImageInfoSync();
  const m = Math.min(info.size.width, info.size.height);
  if (m <= 0) {
    return null;
  }
  const s = Math.min(side, m);
  const art: PixelArt | null = squarePixelArt(map, s);
  if (art === null) {
    return null;
  }
  const argb = art.pixels();
  const px = new Int32Array(s * s);
  for (let i = 0; i < px.length; i++) {
    px[i] = argb[i] | OPAQUE;
  }
  return new SaverSlot(px, s);
}

/**
 * Sample the slot's square into a `w`×`h` tile bitmap with a box filter
 * (SaverCut.kt's area sampling, reduced to the full-cover case the slot tile
 * takes when the slot square is the source).
 */
function sampleTile(slot: SaverSlot, w: number, h: number): image.PixelMap | null {
  const pixels = slot.pixels;
  const n = slot.side;
  if (pixels === null || n <= 0 || w <= 0 || h <= 0) {
    return null;
  }
  const out = new Uint8Array(w * h * PIX_BYTES);
  const stepX = n / w;
  const stepY = n / h;
  for (let y = 0; y < h; y++) {
    const fy0 = y * stepY;
    const fy1 = (y + 1) * stepY;
    const y0 = Math.floor(fy0);
    let y1 = Math.ceil(fy1);
    if (y1 > n) {
      y1 = n;
    }
    for (let x = 0; x < w; x++) {
      const fx0 = x * stepX;
      const fx1 = (x + 1) * stepX;
      const x0 = Math.floor(fx0);
      let x1 = Math.ceil(fx1);
      if (x1 > n) {
        x1 = n;
      }
      let r = 0;
      let g = 0;
      let b = 0;
      let wt = 0;
      for (let sy = y0; sy < y1; sy++) {
        const cy = Math.min(fy1, sy + 1) - Math.max(fy0, sy);
        if (cy <= 0) {
          continue;
        }
        for (let sx = x0; sx < x1; sx++) {
          const cx = Math.min(fx1, sx + 1) - Math.max(fx0, sx);
          if (cx <= 0) {
            continue;
          }
          const wgt = cx * cy;
          const v = pixels[sy * n + sx];
          r += ((v >> 16) & 0xFF) * wgt;
          g += ((v >> 8) & 0xFF) * wgt;
          b += (v & 0xFF) * wgt;
          wt += wgt;
        }
      }
      const idx = (y * w + x) * PIX_BYTES;
      if (wt > 0) {
        out[idx] = Math.round(r / wt);
        out[idx + 1] = Math.round(g / wt);
        out[idx + 2] = Math.round(b / wt);
        out[idx + 3] = 255;
      }
    }
  }
  const opts: image.InitializationOptions = {
    size: { width: w, height: h },
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    editable: true,
  };
  try {
    return image.createPixelMapSync(out.buffer, opts);
  } catch (e) {
    return null;
  }
}

/** SaverTiles: rasters kept per tile key, asked once, pruned by `retain`. */
class SaverTiles {
  private made: Map<string, TileRaster[]> = new Map();
  private asked: Set<string> = new Set();
  builds: number = 0;

  ask(t: SaverTile): void {
    const k = t.key();
    if (this.made.has(k) || this.asked.has(k)) {
      return;
    }
    this.asked.add(k);
    this.made.set(k, this.build(t));
    this.asked.delete(k);
    this.builds++;
  }

  of(t: SaverTile, j: number): TileRaster | null {
    const r = this.made.get(t.key());
    if (r === undefined || r.length === 0) {
      return null;
    }
    return r[((j % r.length) + r.length) % r.length];
  }

  has(t: SaverTile): boolean {
    return this.made.has(t.key());
  }

  retain(keys: string[]): void {
    const dead: string[] = [];
    this.made.forEach((v: TileRaster[], k: string) => {
      if (keys.indexOf(k) < 0) {
        dead.push(k);
      }
    });
    for (let i = 0; i < dead.length; i++) {
      this.dropKey(dead[i]);
    }
    const deadAsked: string[] = [];
    this.asked.forEach((k: string) => {
      if (keys.indexOf(k) < 0) {
        deadAsked.push(k);
      }
    });
    for (let i = 0; i < deadAsked.length; i++) {
      this.asked.delete(deadAsked[i]);
    }
  }

  release(t: SaverTile, keys: string[]): void {
    const k = t.key();
    if (keys.indexOf(k) >= 0) {
      return;
    }
    this.dropKey(k);
  }

  drop(): void {
    const keys: string[] = [];
    this.made.forEach((v: TileRaster[], k: string) => {
      keys.push(k);
    });
    for (let i = 0; i < keys.length; i++) {
      this.dropKey(keys[i]);
    }
    this.asked.clear();
  }

  private dropKey(k: string): void {
    const r = this.made.get(k);
    if (r !== undefined) {
      for (let i = 0; i < r.length; i++) {
        const pm = r[i].pm;
        if (pm !== null) {
          try {
            pm.release();
          } catch (e) {
            // already released
          }
        }
      }
    }
    this.made.delete(k);
    this.asked.delete(k);
  }

  private build(t: SaverTile): TileRaster[] {
    const out: TileRaster[] = [];
    if (t.slot !== null) {
      const pm = sampleTile(t.slot, t.w, t.h);
      out.push(new TileRaster(pm, null, t.w, t.h, 0, -t.h));
    } else if (t.art !== null) {
      out.push(new TileRaster(null, t.art, t.w, t.h, 0, -t.h));
    }
    return out;
  }
}

/**
 * SaverLay: the saver's tile/slot side — the raster cache used while painting
 * Src.Art lanes. `ask` is idempotent per tile (no repeat decode), `retain`
 * prunes what neither the live lanes nor their pending swaps still point at,
 * and `release` drops one tile as soon as no lane holds it.
 */
export class SaverLay {
  private readonly set: SaverTiles = new SaverTiles();
  takes: number = 0;
  swaps: number = 0;

  ask(t: SaverTile): void {
    this.set.ask(t);
  }

  of(t: SaverTile, j: number): TileRaster | null {
    return this.set.of(t, j);
  }

  has(t: SaverTile): boolean {
    return this.set.has(t);
  }

  retain(keys: string[]): void {
    this.set.retain(keys);
  }

  release(t: SaverTile, keys: string[]): void {
    this.set.release(t, keys);
  }

  drop(): void {
    this.set.drop();
  }

  get builds(): number {
    return this.set.builds;
  }
}

/**
 * SaverSlotFeed: reads the cover's square slot pixels once per (want, track,
 * art, generation); an unchanged key reuses the held pixels without decoding.
 */
export class SaverSlotFeed {
  private have: boolean = false;
  private want: boolean = false;
  private variant: boolean = false;
  private track: number | null = null;
  private artId: string = '';
  private gen: number = 0;
  private held: SaverSlot | null = null;
  /** The pixel map and side the held slot was cut from (identity cache). */
  private heldArt: image.PixelMap | null = null;
  private heldSide: number = -1;

  feed(want: boolean, track: number | null, variant: boolean, artId: string,
    generation: number, art: image.PixelMap | null, side: number,
    onSlot: (s: SaverSlot | null, failed: boolean) => void): boolean {
    const sameTrackArt = this.have && this.want && want && !this.variant && !variant
      && this.track === track && this.artId === artId;
    const samePhone = this.have && this.want && want && this.variant && variant;
    const sameKey = sameTrackArt || samePhone;
    // Cutting a slot reads the whole cover back into a JS Int32Array; doing it
    // per frame (the original called `slotArt` just to compare `same(old)`)
    // cost ~300 ms every frame on the emulator and made the saver crawl. The
    // PixelMap identity and side fully determine the slot, so skip the cut when
    // both are unchanged.
    if (want && sameKey && this.held !== null && art !== null && art === this.heldArt
      && side === this.heldSide) {
      return false;
    }
    if (want === this.want && variant === this.variant && generation === this.gen && sameKey) {
      if (!want) {
        return false;
      }
      if (art === null) {
        return false;
      }
      const old = this.held;
      const got = slotArt(art, side);
      if (got === null) {
        if (old === null) {
          return false;
        }
        this.held = null;
        this.heldArt = null;
        this.heldSide = -1;
        onSlot(null, true);
        return true;
      }
      if (got.same(old)) {
        return false;
      }
      this.held = got;
      this.heldArt = art;
      this.heldSide = side;
      onSlot(got, false);
      return true;
    }
    this.have = true;
    this.want = want;
    this.variant = variant;
    this.track = track;
    this.artId = artId;
    this.gen = generation;
    if (!sameKey) {
      this.held = null;
      this.heldArt = null;
      this.heldSide = -1;
      onSlot(null, false);
    }
    if (!want) {
      return false;
    }
    if (art === null) {
      return false;
    }
    const old = this.held;
    const got = slotArt(art, side);
    if (got === null) {
      if (old === null) {
        return false;
      }
      this.held = null;
      this.heldArt = null;
      this.heldSide = -1;
      onSlot(null, true);
      return true;
    }
    if (got.same(old)) {
      this.heldArt = art;
      this.heldSide = side;
      return false;
    }
    this.held = got;
    this.heldArt = art;
    this.heldSide = side;
    onSlot(got, false);
    return true;
  }
}