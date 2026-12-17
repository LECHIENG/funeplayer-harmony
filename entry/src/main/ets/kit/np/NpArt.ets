// Ported 1:1 from kit/screens/.../nowplaying/NowPlaying.kt's `NpWarm`, and from
// the art `LaunchedEffect` in .../host/NowPlayingFeed.kt (GPL-3.0-or-later).
//
// `NpWarm` is a cover decoded ahead of the page — the quickplay tile warms it so
// the now-playing screen opens with the image already in hand. `npArtEffect` is
// the effect itself: it decides which image the page draws, writes the model
// fields that record what was decided, and is the only place `artPic` / `artId`
// / `artPhone` / `artFor` are written.
//
// Fidelity notes.
//   * `np.artKey == key` is Kotlin's `List.equals`, so the port compares the
//     five elements by value: the track, the art ref, the side, the phone art
//     and the variant flag.
//   * `largeArt`'s `pic` callback fires only when a bitmap came back, and `pic`
//     starts at 0, so a failed decode leaves `artPic` alone at 0.
//   * The `when` chain is a three-way decision, not two: the first arm is a
//     no-op (same picture, already shown), the second keeps the existing
//     `artId`, and only the third mints a new one. That is what stops the fade
//     from restarting on every identical decode.
//   * `artWalk` retries the whole decode when the library's art revision moves,
//     which is how a cover that arrived after the first attempt is picked up.
//   * `bare == track` means the row was drawn with no cover at all, so the image
//     arriving now has to fade in.

import type { ArtImage } from '../art/Art';
import { Pic, configFor, decodeRaw } from '../art/Art';
import { ArtRef, NpShown } from './Track';
import { NowPlayingModel } from './NowPlayingModel';

/** `NpWarm` from NowPlaying.kt: a cover decoded before it is needed. */
export class NpWarm {
  readonly track: number;
  readonly ref: ArtRef;
  readonly side: number;
  readonly image: ArtImage;
  private pic_: Pic | null;

  constructor(track: number, ref: ArtRef, side: number, image: ArtImage, pic: Pic | null) {
    this.track = track;
    this.ref = ref;
    this.side = side;
    this.image = image;
    this.pic_ = pic;
  }

  /** 指纹（整图 CRC）按需计算：预热路径不再在 UI 线程扫 78 万像素。 */
  get pic(): Pic {
    const cached: Pic | null = this.pic_;
    if (cached !== null) {
      return cached;
    }
    const p: Pic = this.image.pic();
    this.pic_ = p;
    return p;
  }
}

/**
 * The bytes a cover ref resolves to, and the art revision the caller retries on.
 *
 * `art()` is the original's `source.viewed { it.art(ref, side) }`: the media
 * store read, which may fail. `revision()` is `library.artRevision`, which
 * `artWalk` watches.
 */
export interface ArtSource {
  art(ref: ArtRef, side: number): Uint8Array | null;
  revision(): number;
}

/** What `artWalk` waits on: the revision after a failed attempt. */
export interface ArtWalk {
  /** The current art revision. */
  revision(): number;
  /** Blocks until the revision differs from `at`; false if that cannot happen. */
  await(at: number): boolean;
}

/**
 * How the effect turns bytes into a drawable image.
 *
 * The original's `largeArt` decodes on the calling coroutine; a device cannot,
 * because `image.createPixelMap` is asynchronous. So the decode is a parameter:
 * the differential test passes the synchronous byte-format decoder (the one the
 * Kotlin reference's stand-in `BitmapFactory` also uses), and the device passes
 * one that returns an already-decoded cover and, on a miss, starts the async
 * decode and returns null so `artWalk` retries once it lands.
 *
 * `config` is what `configFor` picked; `pic` must be called only when an image
 * came back, exactly as `largeArt` does.
 */
export interface ArtDecoder {
  decode(bytes: Uint8Array, px: number, config: number, pic: (p: Pic) => void): ArtImage | null;
}

/** The synchronous decoder: `largeArt` over the byte format. */
export class RawDecoder implements ArtDecoder {
  decode(bytes: Uint8Array, px: number, config: number, pic: (p: Pic) => void): ArtImage | null {
    const b = decodeRaw(bytes, px);
    if (b === null) {
      return null;
    }
    pic(b.pic());
    return b.withConfig(config);
  }
}

/** `Any()`: a value whose identity is the only thing that matters. */
class ArtId {
}

/** `quietly`: swallow everything except cancellation. */
function quietly<T>(block: () => T): T | null {
  try {
    return block();
  } catch (e) {
    return null;
  }
}

/** The five elements of `listOf(track, ref, artSide, phoneArt, np.variant)`. */
class ArtKey5 {
  readonly track: number | null;
  readonly ref: ArtRef | null;
  readonly side: number;
  readonly phone: ArtImage | null;
  readonly variant: boolean;

  constructor(track: number | null, ref: ArtRef | null, side: number, phone: ArtImage | null,
    variant: boolean) {
    this.track = track;
    this.ref = ref;
    this.side = side;
    this.phone = phone;
    this.variant = variant;
  }

  equals(o: object | null): boolean {
    if (!(o instanceof ArtKey5)) {
      return false;
    }
    if (this.track !== o.track || this.side !== o.side || this.variant !== o.variant) {
      return false;
    }
    if (this.phone !== o.phone) {
      return false;
    }
    return this.ref === o.ref || (this.ref !== null && this.ref.equals(o.ref));
  }
}

/**
 * `npArtEffect`: the art `LaunchedEffect`, run once.
 *
 * `phoneArt` is the variant's cover (`phone?.track?.art`); `ref` is
 * `np.shown.art`. `walk` is the `artWalk` the original runs on the source's
 * revision flow; the caller supplies it so the device build can wait on a real
 * revision and the differential test can decline to.
 */
export function npArtEffect(np: NowPlayingModel, src: ArtSource | null, track: number | null,
  ref: ArtRef | null, artSide: number, phoneArt: ArtImage | null, walk: ArtWalk | null,
  decoder: ArtDecoder = new RawDecoder()): void {
  np.artSide = artSide;
  const key = new ArtKey5(track, ref, artSide, phoneArt, np.variant);
  if (np.artKey !== null && (np.artKey as ArtKey5).equals(key)) {
    return;
  }
  let pic: Pic = new Pic(0, 0);
  const warm = np.warm !== null && np.warm.track === track && np.warm.ref === ref
    && np.warm.side === artSide ? np.warm : null;
  let img: ArtImage | null = null;
  if (np.variant) {
    img = phoneArt;
  } else if (ref === null || src === null) {
    img = null;
  } else if (warm !== null) {
    np.warm = null;
    pic = warm.pic;
    img = warm.image;
  } else {
    const config = configFor(28, true);
    let got: ArtImage | null = null;
    // `artWalk`: read the revision, run the walk, and if it failed wait for the
    // revision to move before running it again.
    while (true) {
      const at = walk === null ? 0 : walk.revision();
      got = quietly<ArtImage | null>((): ArtImage | null => {
        const bytes = src.art(ref, artSide);
        if (bytes === null) {
          return null;
        }
        return decoder.decode(bytes, artSide, config, (p: Pic): void => {
          pic = p;
        });
      });
      if (got === null) {
        np.art = null;
        np.artKey = null;
        np.artFor = track;
      }
      if (got !== null || walk === null) {
        break;
      }
      if (!walk.await(at)) {
        break;
      }
    }
    img = got;
  }
  if (np.variant) {
    np.artPhone = true;
    np.art = img;
    np.artKey = key;
    np.artRef = null;
    np.artFor = track;
    return;
  }
  if (img !== null && pic.equals(np.artPic) && np.art !== null && !np.artPhone) {
    // Same picture, already on screen: nothing to write.
  } else if (img !== null && ref !== null && np.artRef !== null && ref.equals(np.artRef)) {
    np.art = img;
    np.artPic = pic;
  } else {
    np.art = img;
    np.artPic = pic;
    // `Any()` is a fresh identity: the page compares it to tell a new cover
    // from the same one drawn again.
    np.artId = new ArtId();
  }
  if (img !== null && np.bare === track) {
    np.lateArt(track);
  }
  np.artPhone = false;
  np.artKey = key;
  np.artRef = ref;
  np.artFor = track;
}
