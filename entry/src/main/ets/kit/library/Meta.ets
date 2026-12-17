// Meta: read the tags of an audio file the user picked.
//
// The picker returns a URI and nothing else — no title, no artist, no duration.
// HarmonyOS has no MediaStore for third-party apps, so every tag has to be read
// by the app itself through `AVMetadataExtractor`.
//
// Two constraints from the SDK decide the shape of this file:
//   * the extractor is fed by `fdSrc`, and once the descriptor is handed over
//     the fd must not be used for anything else — so the descriptor is built
//     from `statSync(fd).size`, the tags are read, and only then is the fd
//     closed;
//   * an extractor instance must not be shared between two fetches, so each
//     call creates its own and releases it in `finally`.
//
// `AVMetadata` fields are all `string` (duration included), so numbers are
// parsed here and an unparseable value becomes 0 rather than NaN.

import { fileIo } from '@kit.CoreFileKit';
import { media } from '@kit.MediaKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneMeta';

/** The tags an audio file exposes. Absent values are empty strings / 0. */
export interface TagInfo {
  title: string;
  artist: string;
  album: string;
  albumArtist: string;
  durationMs: number;
  genre: string;
}

/** `parseMs`: `AVMetadata.duration` is a string of milliseconds. */
function parseMs(v: string | undefined): number {
  if (v === undefined) {
    return 0;
  }
  const n: number = Number.parseInt(v, 10);
  if (Number.isNaN(n) || n < 0) {
    return 0;
  }
  return n;
}

/** `text`: an `AVMetadata` string field, or empty. */
function text(v: string | undefined): string {
  return v === undefined ? '' : v;
}

/** `toTag`: `AVMetadata` -> `TagInfo`. */
function toTag(md: media.AVMetadata): TagInfo {
  const tag: TagInfo = {
    title: text(md.title),
    artist: text(md.artist),
    album: text(md.album),
    albumArtist: text(md.albumArtist),
    durationMs: parseMs(md.duration),
    genre: text(md.genre),
  };
  return tag;
}

/**
 * `readTags`: open the URI, read its metadata, close it.
 *
 * Returns null on any failure — a single unreadable file must not abort the
 * whole import batch, so the caller counts failures instead of catching.
 */
export async function readTags(uri: string): Promise<TagInfo | null> {
  let f: fileIo.File | null = null;
  let ex: media.AVMetadataExtractor | null = null;
  try {
    f = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    const size: number = fileIo.statSync(f.fd).size;
    ex = await media.createAVMetadataExtractor();
    const desc: media.AVFileDescriptor = { fd: f.fd, offset: 0, length: size };
    ex.fdSrc = desc;
    const md: media.AVMetadata = await ex.fetchMetadata();
    return toTag(md);
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'readTags failed: %{public}s', JSON.stringify(e));
    return null;
  } finally {
    if (ex !== null) {
      try {
        await ex.release();
      } catch (ignored) {
        // Already gone; nothing to release.
      }
    }
    if (f !== null) {
      try {
        fileIo.closeSync(f);
      } catch (ignored) {
        // Already closed.
      }
    }
  }
}

/**
 * `readCover`: the embedded album art, as a PixelMap.
 *
 * `AVMetadata` has no artwork field, so the cover comes from a separate call.
 * Most tracks have none, and `fetchAlbumCover` rejects in that case; null here
 * means "draw the tile placeholder", not "failed".
 */
export async function readCover(uri: string): Promise<image.PixelMap | null> {
  let f: fileIo.File | null = null;
  let ex: media.AVMetadataExtractor | null = null;
  try {
    f = fileIo.openSync(uri, fileIo.OpenMode.READ_ONLY);
    const size: number = fileIo.statSync(f.fd).size;
    ex = await media.createAVMetadataExtractor();
    const desc: media.AVFileDescriptor = { fd: f.fd, offset: 0, length: size };
    ex.fdSrc = desc;
    try {
      return await ex.fetchAlbumCover();
    } catch (e) {
      // No cover is the common case, so this stays at info rather than warn.
      hilog.info(DOMAIN, TAG, 'no cover: %{public}s', JSON.stringify(e));
      return null;
    }
  } finally {
    if (ex !== null) {
      try {
        await ex.release();
      } catch (ignored) {
        // Already gone.
      }
    }
    if (f !== null) {
      try {
        fileIo.closeSync(f);
      } catch (ignored) {
        // Already closed.
      }
    }
  }
}
