// Ported 1:1 from kit/kit/.../kit/art/ArtCache.kt and Art.kt
// (GPL-3.0-or-later).
//
// `sampleOf`, `picOf`, `budget` and the LruCache the art cache is built on are
// the platform-independent half and are ported exactly. `decodeArt` /
// `squareArt` / `largeArt` / `configFor` are the Android side; on HarmonyOS the
// decoder is `image.createImageSource` and the bitmap is an `image.PixelMap`, so
// those are re-expressed against the ArkGraphics image API while keeping the
// original's decisions — the sample size, the centre square crop, and the final
// scale to `px` — byte for byte.
//
// Fidelity notes.
//   * `sampleOf` is `while (min / (sample << 1) >= px) sample <<= 1`, integer
//     division, so `Math.trunc` on the quotient.
//   * `picOf` packs each row into a LITTLE_ENDIAN IntBuffer and CRCs the raw
//     bytes, then builds `crc << 32 | w << 16 | h` as a Long. JS bitwise ops are
//     32-bit, so the Long is assembled from the two halves without shifting past
//     31 bits.
//   * `budget` is `memoryClassMb * MB / (lowRam ? 32 : 16)`, integer division.
//   * The LruCache is `LinkedHashMap(16, 0.75f, true)` with `size` in bytes and
//     eviction from the eldest entry while `size > maxSize`. JS `Map` preserves
//     insertion order and `delete`+`set` re-inserts at the young end, which is
//     what access-order mode does.

import { image } from '@kit.ImageKit';

const PIX_BYTES = 4;
const CRC_SHIFT = 32;
const SIDE_SHIFT = 16;
const MB = 1048576;
const SHARE = 16;
const LOW_RAM_SHARE = 32;

// ------------------------------------------------------------------ crc32

/** The CRC-32 table, as `java.util.zip.CRC32` builds it. */
const CRC_TABLE: number[] = (() => {
  const t: number[] = [];
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) {
      c = (c & 1) !== 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
    }
    t.push(c >>> 0);
  }
  return t;
})();

/** `java.util.zip.CRC32` over a byte range, as an unsigned 32-bit value. */
class Crc32 {
  private value: number = 0xFFFFFFFF;

  update(bytes: Uint8Array, from: number, to: number): void {
    let c = this.value;
    for (let i = from; i < to; i++) {
      c = CRC_TABLE[(c ^ bytes[i]) & 0xFF] ^ (c >>> 8);
    }
    this.value = c;
  }

  get crc(): number {
    return (this.value ^ 0xFFFFFFFF) >>> 0;
  }
}

// ------------------------------------------------------------- ArtCache.kt

/** `sampleOf`: the power-of-two subsample that keeps the short side >= `px`. */
export function sampleOf(w: number, h: number, px: number): number {
  const m = Math.min(w, h);
  let sample = 1;
  while (Math.trunc(m / (sample << 1)) >= px) {
    sample = sample << 1;
  }
  return sample;
}

/**
 * `picOf`: a bitmap's fingerprint — CRC of every row's little-endian bytes,
 * shifted up 32, or'd with width and height.
 *
 * The original returns a signed Long. JS has no 64-bit integer, so the value is
 * kept as its two halves: `hi` is the CRC and `lo` the packed `w << 16 | h`.
 * Nothing in the player reads the number itself — it is only a change signal —
 * so the halves are all that has to survive, and they are exact.
 */
export class Pic {
  readonly hi: number;
  readonly lo: number;

  constructor(hi: number, lo: number) {
    this.hi = hi;
    this.lo = lo;
  }

  /** Kotlin Long equality, over the two halves. */
  equals(o: Pic | null): boolean {
    return o !== null && this.hi === o.hi && this.lo === o.lo;
  }
}

/** `picOf` over `w`×`h` rows of ARGB ints, exactly as the original packs them. */
export function picOf(w: number, h: number, rows: Int32Array): Pic {
  const row = new Int32Array(w);
  const buf = new Uint8Array(w * PIX_BYTES);
  const crc = new Crc32();
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      row[x] = rows[y * w + x];
    }
    // IntBuffer.put over a LITTLE_ENDIAN ByteBuffer: each int as 4 LE bytes.
    for (let x = 0; x < w; x++) {
      const v = row[x];
      const o = x * PIX_BYTES;
      buf[o] = v & 0xFF;
      buf[o + 1] = (v >>> 8) & 0xFF;
      buf[o + 2] = (v >>> 16) & 0xFF;
      buf[o + 3] = (v >>> 24) & 0xFF;
    }
    crc.update(buf, 0, buf.length);
  }
  const lo = (w * 65536) + h;
  return new Pic(crc.crc, lo);
}

/** `budget`: how many bytes the art cache may hold. */
export function budget(memoryClassMb: number, lowRam: boolean): number {
  return Math.trunc(memoryClassMb * MB / (lowRam ? LOW_RAM_SHARE : SHARE));
}

/**
 * `android.util.LruCache`, as `Art` uses it: access-ordered, sized in bytes,
 * evicting the eldest entry while over budget.
 */
export class Lru<V> {
  private readonly maxSize: number;
  private readonly sizeOf: (v: V) => number;
  private readonly map = new Map<string, V>();
  private size: number = 0;

  constructor(maxSize: number, sizeOf: (v: V) => number) {
    this.maxSize = maxSize;
    this.sizeOf = sizeOf;
  }

  get(key: string): V | undefined {
    const hit = this.map.get(key);
    if (hit === undefined) {
      return undefined;
    }
    // Access order: touch moves the entry to the young end.
    this.map.delete(key);
    this.map.set(key, hit);
    return hit;
  }

  put(key: string, value: V): void {
    this.size += this.sizeOf(value);
    const previous = this.map.get(key);
    if (previous !== undefined) {
      this.size -= this.sizeOf(previous);
      this.map.delete(key);
    }
    this.map.set(key, value);
    this.trimToSize();
  }

  remove(key: string): V | undefined {
    const previous = this.map.get(key);
    if (previous !== undefined) {
      this.size -= this.sizeOf(previous);
      this.map.delete(key);
    }
    return previous;
  }

  keys(): string[] {
    const out: string[] = [];
    for (const k of this.map.keys()) {
      out.push(k);
    }
    return out;
  }

  clear(): void {
    this.map.clear();
    this.size = 0;
  }

  private trimToSize(): void {
    while (this.size > this.maxSize && this.map.size > 0) {
      const first = this.map.keys().next();
      if (first.done === true) {
        return;
      }
      const key = first.value;
      const value = this.map.get(key);
      this.map.delete(key);
      if (value !== undefined) {
        this.size -= this.sizeOf(value);
      }
    }
  }
}

// ---------------------------------------------------------- the art cache

/** `ArtKey`, as the two cases the cache is keyed by, plus the name fold. */
export class ArtKey {
  static cover(ref: string, px: number): string {
    return `cover|${ref}|${px}`;
  }

  static icon(key: string): string {
    return `icon|${key}`;
  }

  /**
   * `lower(c)` (core/ArtKey.kt:4-11): the code point's lowercase, for the five
   * ranges the original folds — ASCII, Latin-1 letters, Greek, Cyrillic capitals
   * and Cyrillic small. Everything else, surrogate pairs included, is itself.
   */
  private static lower(c: number): number {
    if (c >= 65 && c <= 90) {
      return c + 32;
    }
    if (c >= 0xC0 && c <= 0xDE && c !== 0xD7) {
      return c + 32;
    }
    if (c >= 0x391 && c <= 0x3A9 && c !== 0x3A2) {
      return c + 32;
    }
    if (c >= 0x410 && c <= 0x42F) {
      return c + 32;
    }
    if (c >= 0x400 && c <= 0x40F) {
      return c + 80;
    }
    return c;
  }

  /** `trim(s)` (core/ArtKey.kt:13-19): drop the code units `<= ' '` at both ends. */
  private static trim(s: string): string {
    let a: number = 0;
    let b: number = s.length;
    while (a < b && s.charCodeAt(a) <= 32) {
      a++;
    }
    while (b > a && s.charCodeAt(b - 1) <= 32) {
      b--;
    }
    return s.substring(a, b);
  }

  /**
   * `fold(name)` (core/ArtKey.kt:23): trim, then lowercase code point by code
   * point. The library's search compares two folded titles with `contains`, so
   * this is what makes a query match regardless of case.
   */
  static fold(name: string): string {
    const t: string = ArtKey.trim(name);
    let out: string = '';
    for (let i = 0; i < t.length; i++) {
      const c: number = t.charCodeAt(i);
      if (c >= 0xD800 && c <= 0xDBFF && i + 1 < t.length) {
        const d: number = t.charCodeAt(i + 1);
        if (d >= 0xDC00 && d <= 0xDFFF) {
          // A surrogate pair is one code point, and `lower` has no rule for it.
          out += t.charAt(i) + t.charAt(i + 1);
          i++;
          continue;
        }
      }
      out += String.fromCharCode(ArtKey.lower(c));
    }
    return out;
  }
}

/** `Art`: the decoded-cover cache. */
export class Art {
  private readonly cache: Lru<ArtImage>;

  constructor(maxBytes: number) {
    this.cache = new Lru<ArtImage>(maxBytes, (b: ArtImage): number => b.byteCount());
  }

  get(key: string): ArtImage | undefined {
    return this.cache.get(key);
  }

  put(key: string, b: ArtImage): void {
    this.cache.put(key, b);
  }

  remove(key: string): void {
    this.cache.remove(key);
  }

  keys(): string[] {
    return this.cache.keys();
  }

  /** `Art.budget(memoryClassMb, lowRam)`. */
  static budget(memoryClassMb: number, lowRam: boolean): number {
    return budget(memoryClassMb, lowRam);
  }

  /**
   * `Art.cover(ref, px) { bytes() }`: the cache hit, else decode and store.
   *
   * The original's `bytes` is a `suspend () -> ByteArray?` that fetches from the
   * media store. Here it is the same shape, and the decode is the same
   * decision chain — the `ArtKey.Cover(ref, px)` key included, so a second call
   * for the same ref and side never decodes again.
   */
  async cover(ref: string, px: number, bytes: () => Uint8Array | null): Promise<ArtImage | null> {
    const key = ArtKey.cover(ref, px);
    const hit = this.get(key);
    if (hit !== undefined) {
      return hit;
    }
    const raw = bytes();
    if (raw === null) {
      return null;
    }
    const out = decodeRaw(raw, px);
    if (out !== null) {
      this.put(key, out);
    }
    return out;
  }
}

// ------------------------------------------------------------- decoding

/** `Bitmap.Config`, as the two values `configFor` picks between. */
export class Config {
  static readonly ARGB_8888: number = 0;
  static readonly HARDWARE: number = 1;

  static nameOf(v: number): string {
    return v === Config.HARDWARE ? 'HARDWARE' : 'ARGB_8888';
  }
}

/**
 * `configFor`: `HARDWARE` for a large decode on API 28+, else `ARGB_8888`.
 *
 * The original asks the platform for a hardware bitmap so a full-screen cover
 * costs no copy. ArkGraphics has no such config on a `PixelMap`, so the value
 * is carried and compared (which is all `largeArt` does with it) rather than
 * handed to the decoder.
 */
export function configFor(sdk: number, large: boolean): number {
  return large && sdk >= 28 ? Config.HARDWARE : Config.ARGB_8888;
}

/** `squareArt`'s crop rect: the centre `min(w, h)` square, truncating. */
export class Crop {
  readonly x: number;
  readonly y: number;
  readonly c: number;

  constructor(x: number, y: number, c: number) {
    this.x = x;
    this.y = y;
    this.c = c;
  }
}

export function cropOf(w: number, h: number): Crop {
  const c = Math.min(w, h);
  return new Crop(Math.trunc((w - c) / 2), Math.trunc((h - c) / 2), c);
}

/**
 * A decoded cover, as the pipeline's arithmetic sees it.
 *
 * `decodeArt` / `squareArt` / `largeArt` are written against this instead of
 * `image.PixelMap` so the whole decision chain — the bounds check, `sampleOf`,
 * the crop, the scale, `picOf` — is the same code the differential test drives.
 * `PixelArt` is the device binding; `RawArt` is the byte-format one the test
 * uses, and both take the same path through those functions.
 */
export interface ArtImage {
  readonly width: number;
  readonly height: number;
  /** `Bitmap.byteCount`: `w * h * 4`. */
  byteCount(): number;
  /** Every pixel, row-major ARGB. */
  pixels(): Int32Array;
  /** A copy with a different `Config`; the original may return `this`. */
  withConfig(config: number): ArtImage;
  /** The `PixelMap` to draw, or null when this image has no drawing handle. */
  pixelMap(): image.PixelMap | null;
  /** 整图像素指纹（CRC），按需计算。 */
  pic(): Pic;
}

/** An image held as ARGB ints: the platform-independent form. */
export class RawArt implements ArtImage {
  readonly width: number;
  readonly height: number;
  private readonly argb: Int32Array;
  readonly config: number;

  constructor(width: number, height: number, argb: Int32Array, config: number = Config.ARGB_8888) {
    this.width = width;
    this.height = height;
    this.argb = argb;
    this.config = config;
  }

  byteCount(): number {
    return this.width * this.height * PIX_BYTES;
  }

  pixels(): Int32Array {
    return this.argb;
  }

  withConfig(config: number): ArtImage {
    return config === this.config ? this : new RawArt(this.width, this.height, this.argb, config);
  }

  pixelMap(): image.PixelMap | null {
    return null;
  }

  /** `picOf` over this image. */
  pic(): Pic {
    return picOf(this.width, this.height, this.argb);
  }
}

/**
 * The image format the differential test uses, on both sides: a big-endian
 * `int w`, `int h`, then `w*h` ARGB ints.
 *
 * `decodeRaw` is `decodeArt`'s decisions applied to those bytes: the bounds
 * check, `sampleOf`, then the same crop-and-scale. The Kotlin reference has the
 * same two functions over the same bytes, so a mismatch is a decision that
 * differs, not a decoder that differs.
 */
export function decodeRaw(bytes: Uint8Array, px: number): RawArt | null {
  if (bytes.length < 8) {
    return null;
  }
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const w = view.getInt32(0, false);
  const h = view.getInt32(4, false);
  if (Math.min(w, h) <= 0 || px <= 0) {
    return null;
  }
  const sample = sampleOf(w, h, px);
  const sw = Math.max(1, Math.trunc(w / sample));
  const sh = Math.max(1, Math.trunc(h / sample));
  const out = new Int32Array(sw * sh);
  for (let row = 0; row < sh; row++) {
    for (let col = 0; col < sw; col++) {
      out[row * sw + col] = view.getInt32(8 + ((row * sample) * w + col * sample) * PIX_BYTES, false);
    }
  }
  return squareRaw(new RawArt(sw, sh, out), px);
}

/** `squareArt` over an `ArtImage`: centre crop, then scale to `px`. */
export function squareRaw(src: ArtImage, px: number): RawArt {
  const crop = cropOf(src.width, src.height);
  const from = src.pixels();
  const cropped = new Int32Array(crop.c * crop.c);
  for (let row = 0; row < crop.c; row++) {
    for (let col = 0; col < crop.c; col++) {
      cropped[row * crop.c + col] = from[(crop.y + row) * src.width + (crop.x + col)];
    }
  }
  if (crop.c === px) {
    return new RawArt(px, px, cropped);
  }
  const out = new Int32Array(px * px);
  for (let row = 0; row < px; row++) {
    const sy = Math.trunc(row * crop.c / px);
    for (let col = 0; col < px; col++) {
      out[row * px + col] = cropped[sy * crop.c + Math.trunc(col * crop.c / px)];
    }
  }
  return new RawArt(px, px, out);
}

/** `decodeArt`: the bounds, the subsample, then the centre square at `px`. */
export async function decodeArt(bytes: ArrayBuffer, px: number): Promise<image.PixelMap | null> {
  if (px <= 0) {
    return null;
  }
  const src = image.createImageSource(bytes);
  try {
    const info = await src.getImageInfo();
    if (Math.min(info.size.width, info.size.height) <= 0) {
      return null;
    }
    const sample = sampleOf(info.size.width, info.size.height, px);
    // `inSampleSize` is `DecodingOptions.sampleSize` on this platform, so the
    // subsample decision carries over verbatim instead of being re-expressed as
    // a target size.
    const opts: image.DecodingOptions = {
      sampleSize: sample,
      editable: true,
      desiredPixelFormat: image.PixelMapFormat.RGBA_8888,
    };
    const decoded = await src.createPixelMap(opts);
    return squareArt(decoded, px);
  } finally {
    await src.release();
  }
}

/**
 * `squareArt`: the centre `min(w, h)` square, scaled to `px`×`px`.
 *
 * The original crops with `Bitmap.createBitmap` then scales with
 * `createScaledBitmap(..., true)`. On HarmonyOS `crop` and `scale` mutate the
 * pixel map in place, so the source is cloned first — which is also what the
 * original's `if (crop !== src)` guard does: the caller's bitmap is left alone.
 *
 * `PixelMap.scale(x, y)` takes a zoom factor, not a target size, so the call
 * is `px / c` rather than `px`. The result can land one pixel off because the
 * factor is fractional; `squarePixelArt` is the exact-size variant.
 */
export async function squareArt(src: image.PixelMap, px: number): Promise<image.PixelMap> {
  const info = src.getImageInfoSync();
  const c = Math.min(info.size.width, info.size.height);
  const x = Math.trunc((info.size.width - c) / 2);
  const y = Math.trunc((info.size.height - c) / 2);
  const out = await src.clone();
  const region: image.Region = { x: x, y: y, size: { width: c, height: c } };
  await out.crop(region);
  if (c !== px) {
    const zoom = px / c;
    await out.scale(zoom, zoom);
  }
  return out;
}

/**
 * `squarePixelArt`: the centre square of `src`, resampled to exactly `px`.
 *
 * The now-playing painter only draws a cover whose width equals the art slot's
 * side, so a one-pixel rounding from a fractional zoom is not acceptable. This
 * runs the same centre-crop and nearest-neighbour resample as `squareRaw` and
 * builds a fresh `PixelMap` of exactly `px`, keeping the pixels for `picOf`.
 */
export function squarePixelArt(src: image.PixelMap, px: number): PixelArt | null {
  if (px <= 0) {
    return null;
  }
  const raw = squareRaw(pixelArtOf(src), px);
  const w = raw.width;
  const h = raw.height;
  const argb = raw.pixels();
  const buf = new ArrayBuffer(w * h * PIX_BYTES);
  const rgba = new Uint8Array(buf);
  for (let i = 0; i < w * h; i++) {
    const v = argb[i];
    rgba[i * PIX_BYTES] = (v >>> 16) & 0xFF;
    rgba[i * PIX_BYTES + 1] = (v >>> 8) & 0xFF;
    rgba[i * PIX_BYTES + 2] = v & 0xFF;
    rgba[i * PIX_BYTES + 3] = (v >>> 24) & 0xFF;
  }
  const opts: image.InitializationOptions = {
    size: { width: w, height: h },
    pixelFormat: image.PixelMapFormat.RGBA_8888,
    editable: true,
  };
  const map = image.createPixelMapSync(buf, opts);
  return new PixelArt(map, argb);
}

/**
 * `largeArt(px, config) { pic -> } { bytes() }`: the decode, the fingerprint,
 * then the config the caller asked for.
 *
 * The original's `pic` callback fires only when a bitmap came back, and the
 * config is applied only when it differs — both carried over. The cache is not
 * touched: this is the path the now-playing cover takes, so the full-screen
 * image never competes with the list thumbnails for the same budget.
 */
export function largeArt(px: number, config: number, pic: (p: Pic) => void,
  bytes: () => Uint8Array | null): ArtImage | null {
  const raw = bytes();
  if (raw === null) {
    return null;
  }
  const b = decodeRaw(raw, px);
  if (b === null) {
    return null;
  }
  pic(b.pic());
  return b.withConfig(config);
}

/**
 * An `ArtImage` backed by a real `PixelMap`: the device form.
 *
 * The pixels are read back once, at construction, because `picOf` needs them —
 * the original computes the fingerprint over the decoded bitmap, and the
 * fingerprint is what tells the page whether the cover actually changed.
 *
 * `bytes` is the image in the same header-plus-ARGB format `decodeRaw` reads,
 * so a decoded cover can go through `largeArt`/`squareRaw` unchanged; the
 * `PixelMap` is the drawing handle that path keeps alongside.
 */
export class PixelArt implements ArtImage {
  readonly width: number;
  readonly height: number;
  private argb: Int32Array | null;
  private readonly map: image.PixelMap;
  readonly config: number;

  constructor(map: image.PixelMap, argb: Int32Array | null, config: number = Config.ARGB_8888) {
    const size = map.getImageInfoSync().size;
    this.map = map;
    this.width = size.width;
    this.height = size.height;
    this.argb = argb;
    this.config = config;
  }

  byteCount(): number {
    return this.width * this.height * PIX_BYTES;
  }

  pixels(): Int32Array {
    // 鸿蒙专属优化：PixelMap 已经能直接画了，除非有人真要逐像素指纹，
    // 否则不在主线程做 RGBA→ARGB 的整图循环（883² 图约 78 万像素）。
    if (this.argb === null) {
      this.argb = argbOfPixelMap(this.map, this.width, this.height);
    }
    return this.argb;
  }

  /** 原生读回 RGBA 字节（画封面缓存/写盘用），避免 JS 逐像素转换。 */
  rgbaBytes(): ArrayBuffer {
    const buf = new ArrayBuffer(this.width * this.height * PIX_BYTES);
    this.map.readPixelsToBufferSync(buf);
    return buf;
  }

  withConfig(config: number): ArtImage {
    return config === this.config ? this : new PixelArt(this.map, this.argb, config);
  }

  /** The drawing handle; `RawArt` has none. */
  pixelMap(): image.PixelMap {
    return this.map;
  }

  /** `picOf` over the read-back pixels. */
  pic(): Pic {
    return picOf(this.width, this.height, this.pixels());
  }
}

function argbOfPixelMap(map: image.PixelMap, w: number, h: number): Int32Array {
  const buf = new ArrayBuffer(w * h * 4);
  map.readPixelsToBufferSync(buf);
  const rgba = new Uint8Array(buf);
  const argb = new Int32Array(w * h);
  for (let i = 0; i < w * h; i++) {
    const r = rgba[i * 4];
    const g = rgba[i * 4 + 1];
    const b = rgba[i * 4 + 2];
    const a = rgba[i * 4 + 3];
    argb[i] = ((a << 24) | (r << 16) | (g << 8) | b) | 0;
  }
  return argb;
}

/**
 * Wraps a decoded `PixelMap` as an `ArtImage`. The ARGB word array is produced
 * lazily on first `pixels()`/`pic()` access, so loading a cover for drawing
 * touches only native APIs on the UI thread.
 */
export function pixelArtOf(map: image.PixelMap): PixelArt {
  return new PixelArt(map, null);
}

/** `decodeArt`, wrapped as an `ArtImage` the page can draw. */
export async function decodePixelArt(bytes: ArrayBuffer, px: number): Promise<PixelArt | null> {
  const map = await decodeArt(bytes, px);
  return map === null ? null : pixelArtOf(map);
}
