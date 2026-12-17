// The hub rows' raster cache — the M13 scroll slice.
//
// One hub list row costs a measure plus six clip groups plus two word paths,
// and a scroll frame draws ~15 of them: the `page split rest` probe measured
// 37–45 ms on the emulator (31 words a frame). This cache renders a row's
// static pixels once into an offscreen PixelMap and blits them back while
// nothing the row bakes has changed.
//
// The cache is content-addressed (see `rowRasterKey` in HubPagePaint.ets):
// the key folds every input `listRow` bakes, so a change — the accent row
// moving with the track, a focus cross-fade frame, a resize — misses and
// redraws instead of serving stale pixels. Dynamic layers (press glow, ring
// halo, cover art) never enter the cache; the caller draws them on top of or
// instead of the blit.
//
// The PixelMap options deliberately mirror HomeDraw.packAlpha
// (HomeDraw.ets:374-378): a map created with an explicit `alphaType` /
// `srcPixelFormat` reads back fine but `Canvas.drawImage` paints nothing on a
// real device (HomeDraw.ets:349-353, seen 2026-12-10).

import { image } from '@kit.ImageKit';

/** How many rasters a frame may build; every other miss draws vector. */
const RASTER_BUDGET: number = 2;
/** How many rasters the cache keeps; the least recently used are released. */
const RASTER_CAP: number = 48;
/** Refuse absurd targets: 4M pixels is 16 MB of RGBA and never a row band. */
const RASTER_MAX_PIXELS: number = 4194304;

/** One cached row: its pixels, its band height, and what follows the blit. */
export class RowRasterEntry {
  readonly pm: image.PixelMap;
  readonly h: number;
  /** Whether the row's cover strip (`drawThumbs`) draws after the blit. */
  readonly thumbs: boolean;
  /** The frame the entry was last blitted on; drives LRU eviction. */
  lastUse: number;

  constructor(pm: image.PixelMap, h: number, thumbs: boolean, lastUse: number) {
    this.pm = pm;
    this.h = h;
    this.thumbs = thumbs;
    this.lastUse = lastUse;
  }
}

/** The content-addressed row raster cache. */
export class RowRasterCache {
  private readonly entries: Map<string, RowRasterEntry> = new Map<string, RowRasterEntry>();
  private readonly cap: number;
  private readonly budget: number;
  private frame: number = 0;
  private spent: number = 0;

  constructor(cap: number = RASTER_CAP, budget: number = RASTER_BUDGET) {
    this.cap = cap;
    this.budget = budget;
  }

  /** Start a frame: re-arm the raster budget. Call once per paint pass. */
  beginFrame(): void {
    this.frame = this.frame + 1;
    this.spent = 0;
  }

  /** The raster built for `key`, or null. Touches the entry for LRU. */
  get(key: string): RowRasterEntry | null {
    const e = this.entries.get(key);
    if (e === undefined) {
      return null;
    }
    e.lastUse = this.frame;
    return e;
  }

  /** Whether the frame may still build a raster; claims one when it can. */
  claim(): boolean {
    if (this.spent >= this.budget) {
      return false;
    }
    this.spent = this.spent + 1;
    return true;
  }

  /**
   * A transparent offscreen target for one row band, or null. The options are
   * `packAlpha`'s — see the header note — and the zeroed buffer makes the
   * target transparent before `listRow` draws over it.
   */
  target(w: number, h: number): image.PixelMap | null {
    if (w <= 0 || h <= 0 || w * h > RASTER_MAX_PIXELS) {
      return null;
    }
    const buf = new ArrayBuffer(w * h * 4);
    const opts: image.InitializationOptions = {
      size: { width: w, height: h },
      pixelFormat: image.PixelMapFormat.RGBA_8888,
      editable: true,
    };
    return image.createPixelMapSync(buf, opts);
  }

  /** Keep the raster built for `key`, evicting (and releasing) past the cap. */
  put(key: string, pm: image.PixelMap, h: number, thumbs: boolean): RowRasterEntry {
    const old = this.entries.get(key);
    if (old !== undefined) {
      this.entries.delete(key);
      old.pm.release();
    }
    const e = new RowRasterEntry(pm, h, thumbs, this.frame);
    this.entries.set(key, e);
    while (this.entries.size > this.cap) {
      let oldestKey: string = '';
      let oldestUse: number = this.frame;
      let found: boolean = false;
      this.entries.forEach((v: RowRasterEntry, k: string): void => {
        if (v.lastUse < oldestUse) {
          oldestUse = v.lastUse;
          oldestKey = k;
          found = true;
        }
      });
      if (!found) {
        break;
      }
      const evicted = this.entries.get(oldestKey);
      this.entries.delete(oldestKey);
      if (evicted !== undefined) {
        evicted.pm.release();
      }
    }
    return e;
  }

  /** How many rasters the cache holds. */
  size(): number {
    return this.entries.size;
  }

  /** Drop and release every raster. */
  clear(): void {
    this.entries.forEach((v: RowRasterEntry): void => {
      v.pm.release();
    });
    this.entries.clear();
  }
}
