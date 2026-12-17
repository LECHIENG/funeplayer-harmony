// The cover source the page runs the art effect against, on device.
//
// On Android the chain is `MusicSource.viewed { it.art(ref, side) }` — a media
// store read — feeding `largeArt`, which decodes on a coroutine and hands back a
// `Bitmap`. Here the bytes come from the app's own `rawfile` folder and the
// decode is `image.createPixelMap`, which is asynchronous, so the seam is
// different: `art()` returns the bytes (cached after the first read), and the
// decoder returns a hit synchronously or starts the decode and returns null.
//
// `artWalk` is the retry the original gets for free: it loops while the decode
// fails and the art revision moves. A device cannot block a frame on that, so
// `await` reports "cannot wait" and the page simply runs the effect again on its
// next tick — the same retry, one frame at a time, and `np.artKey` is already
// cleared on the failure path so the re-entry is exactly the original's.

import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { ArtImage, PixelArt, Pic, decodePixelArt } from '../art/Art';
import { ArtDecoder, ArtSource, ArtWalk } from '../np/NpArt';
import { ArtRef } from '../np/Track';

/** `ArtRef` as a cache key: the variant tag and its identifying fields. */
export function artKeyOf(ref: ArtRef): string {
  return `${ref.kind}|${ref.track}|${ref.a}|${ref.b}`;
}

/** A decoded cover and the fingerprint it was decoded at. */
class Decoded {
  readonly art: PixelArt;
  readonly pic: Pic;

  constructor(art: PixelArt, pic: Pic) {
    this.art = art;
    this.pic = pic;
  }
}

/**
 * The rawfile-backed cover source.
 *
 * Every shipped track points at the same bundled image; the ref is what makes
 * the cache keys distinct, which is what the effect keys on too.
 */
export class LiveArt implements ArtSource, ArtWalk {
  private readonly context: common.UIAbilityContext;
  private readonly files: Map<string, string>;
  private readonly bytes: Map<string, Uint8Array | null> = new Map<string, Uint8Array | null>();
  private readonly decoded: Map<string, Decoded> = new Map<string, Decoded>();
  private readonly inflight: Set<string> = new Set<string>();
  private readonly log: (line: string) => void;
  private rev: number = 0;
  /** The key the last `art()` call asked for; the decode reads it back. */
  private asked: string = '';
  private askedSide: number = 0;

  constructor(context: common.UIAbilityContext, files: Map<string, string>, log: (line: string) => void) {
    this.context = context;
    this.files = files;
    this.log = log;
  }

  art(ref: ArtRef, side: number): Uint8Array | null {
    const file = this.files.get(artKeyOf(ref));
    this.asked = `${artKeyOf(ref)}|${side}`;
    this.askedSide = side;
    if (file === undefined) {
      return null;
    }
    const hit = this.bytes.get(file);
    if (hit !== undefined) {
      return hit;
    }
    // First read: the file is in the HAP, so this is a synchronous read of a
    // small resource. A miss is cached as null so a broken name is not retried
    // every frame.
    let got: Uint8Array | null = null;
    try {
      got = this.context.resourceManager.getRawFileContentSync(file);
    } catch (e) {
      this.log(`art: cannot read ${file}`);
      got = null;
    }
    this.bytes.set(file, got);
    return got;
  }

  revision(): number {
    return this.rev;
  }

  /** A frame cannot block, so the retry is the next frame's effect run. */
  await(at: number): boolean {
    return false;
  }

  /** The decoder the effect uses: a cache hit, or start the decode and miss. */
  decoder(): ArtDecoder {
    return new LiveDecoder(this);
  }

  /** `decoded(px)`: the hit for the key `art()` last asked for. */
  hit(key: string): Decoded | undefined {
    return this.decoded.get(key);
  }

  /** Starts the asynchronous decode for `key` unless one is already running. */
  begin(key: string, bytes: Uint8Array, px: number): void {
    if (this.inflight.has(key)) {
      return;
    }
    this.inflight.add(key);
    const copy = bytes.slice().buffer as ArrayBuffer;
    decodePixelArt(copy, px).then((art: PixelArt | null) => {
      this.inflight.delete(key);
      if (art === null) {
        this.log(`art: decode failed ${key}`);
        return;
      }
      this.decoded.set(key, new Decoded(art, art.pic()));
      // The revision is what `artWalk` waits on; bumping it is what makes the
      // next effect run find the cover.
      this.rev++;
    }).catch((e: Error) => {
      this.inflight.delete(key);
      this.log(`art: decode threw ${e.message}`);
    });
  }

  /** The key the pending decode belongs to. */
  get pendingKey(): string {
    return this.asked;
  }

  /** The side the pending decode was asked for. */
  get pendingSide(): number {
    return this.askedSide;
  }
}

/**
 * `ArtDecoder` over `LiveArt`: returns the cache hit, or null after starting the
 * decode — which is the miss `artWalk` retries.
 */
class LiveDecoder implements ArtDecoder {
  private readonly art: LiveArt;

  constructor(art: LiveArt) {
    this.art = art;
  }

  decode(bytes: Uint8Array, px: number, config: number, pic: (p: Pic) => void): ArtImage | null {
    const key = this.art.pendingKey;
    const hit = this.art.hit(key);
    if (hit !== undefined) {
      pic(hit.pic);
      return hit.art.withConfig(config);
    }
    this.art.begin(key, bytes, px);
    return null;
  }
}
