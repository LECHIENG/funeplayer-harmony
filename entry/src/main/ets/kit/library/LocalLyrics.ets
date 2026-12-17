// M21-3: local lyric sources — embedded lyrics (ID3v2 USLT, FLAC
// VORBIS_COMMENT LYRICS, MP4 ©lyr) and a same-name .lrc sidecar.
//
// Priority: a same-name .lrc next to the audio file wins (it is usually the
// synced copy the user curated); otherwise the embedded lyric is decoded.
// Both are read straight from disk with no network, so a track with either
// gets lyrics (and the mic lyric view) even when online lyrics are off.

import { fileIo } from '@kit.CoreFileKit';

const HEAD_BYTES: number = 1024 * 1024;
const MAX_TEXT: number = 64 * 1024;

function decodeUtf8(bytes: Uint8Array, start: number, end: number): string {
  let s = '';
  const stop = Math.min(end, bytes.length);
  for (let i = start; i < stop; i++) {
    const b = bytes[i];
    if (b === 0) {
      break;
    }
    if (b < 0x80) {
      s += String.fromCharCode(b);
    } else if ((b & 0xE0) === 0xC0 && i + 1 < stop) {
      s += String.fromCharCode(((b & 0x1F) << 6) | (bytes[i + 1] & 0x3F));
      i++;
    } else if ((b & 0xF0) === 0xE0 && i + 2 < stop) {
      s += String.fromCharCode(((b & 0x0F) << 12) | ((bytes[i + 1] & 0x3F) << 6) | (bytes[i + 2] & 0x3F));
      i += 2;
    } else if ((b & 0xF8) === 0xF0 && i + 3 < stop) {
      let cp = ((b & 0x07) << 18) | ((bytes[i + 1] & 0x3F) << 12)
        | ((bytes[i + 2] & 0x3F) << 6) | (bytes[i + 3] & 0x3F);
      cp -= 0x10000;
      s += String.fromCharCode(0xD800 + (cp >> 10), 0xDC00 + (cp & 0x3FF));
      i += 3;
    } else {
      s += ' ';
    }
  }
  return s;
}

function decodeUtf16(bytes: Uint8Array, start: number, end: number, bigEndian: boolean): string {
  let s = '';
  const stop = Math.min(end, bytes.length);
  for (let i = start; i + 1 < stop; i += 2) {
    const u = bigEndian ? (bytes[i] << 8) | bytes[i + 1] : bytes[i] | (bytes[i + 1] << 8);
    if (u === 0) {
      break;
    }
    s += String.fromCharCode(u);
  }
  return s;
}

function readHead(path: string, want: number): Uint8Array | null {
  let fd = -1;
  try {
    const f = fileIo.openSync(path, fileIo.OpenMode.READ_ONLY);
    fd = f.fd;
    const size = Math.min(want, fileIo.statSync(fd).size);
    const buf = new ArrayBuffer(size);
    const out = new Uint8Array(buf);
    let at = 0;
    while (at < size) {
      const n = fileIo.readSync(fd, buf, { offset: at, length: size - at });
      if (n <= 0) {
        break;
      }
      at += n;
    }
    return out.subarray(0, at);
  } catch (e) {
    return null;
  } finally {
    if (fd >= 0) {
      try {
        fileIo.closeSync(fd);
      } catch (ignored) {
        // closed
      }
    }
  }
}

function ascii(b: Uint8Array, at: number, n: number): string {
  let s = '';
  for (let i = 0; i < n && at + i < b.length; i++) {
    s += String.fromCharCode(b[at + i]);
  }
  return s;
}

function u32be(b: Uint8Array, at: number): number {
  return ((b[at] << 24) | (b[at + 1] << 16) | (b[at + 2] << 8) | b[at + 3]) >>> 0;
}

function synchsize(b: Uint8Array, at: number): number {
  return (b[at] << 21) | (b[at + 1] << 14) | (b[at + 2] << 7) | b[at + 3];
}

function trimLyric(s: string): string {
  let t = s;
  if (t.length > MAX_TEXT) {
    t = t.substring(0, MAX_TEXT);
  }
  return t.trim();
}

/** `readId3Uslt`: decode the first USLT lyric frame of an ID3v2 tag. */
export function readId3Uslt(b: Uint8Array): string {
  if (b.length < 10 || ascii(b, 0, 3) !== 'ID3') {
    return '';
  }
  const ver = b[3];
  const flags = b[5];
  let pos = 10;
  if ((flags & 0x40) !== 0 && pos + 4 <= b.length) {
    pos += ver === 4 ? synchsize(b, pos) : u32be(b, pos) + 4;
  }
  const tagSize = synchsize(b, 6);
  const end = Math.min(b.length, 10 + tagSize);
  while (pos + 10 <= end) {
    const id = ascii(b, pos, 4);
    if (id.charAt(0) === '\0') {
      break;
    }
    const size = ver === 4 ? synchsize(b, pos + 4) : u32be(b, pos + 4);
    if (size <= 0 || pos + 10 + size > end) {
      break;
    }
    const body = pos + 10;
    if (id === 'USLT' && size > 4) {
      const enc = b[body];
      let textAt = body + 4;
      const textEnd = body + size;
      let decoded = '';
      if (enc === 0 || enc === 3) {
        // descriptor is null-terminated; lyrics follow it
        while (textAt < textEnd && b[textAt] !== 0) {
          textAt++;
        }
        textAt++;
        decoded = decodeUtf8(b, textAt, textEnd);
      } else {
        const big = enc === 2;
        // 2-byte null-terminated descriptor
        while (textAt + 1 < textEnd && !(b[textAt] === 0 && b[textAt + 1] === 0)) {
          textAt += 2;
        }
        textAt += 2;
        decoded = decodeUtf16(b, textAt, textEnd, !big);
      }
      const t = trimLyric(decoded);
      if (t.length > 0) {
        return t;
      }
    }
    pos = body + size;
  }
  return '';
}

/** `readFlacLyrics`: FLAC VORBIS_COMMENT LYRICS/UNSYNCEDLYRICS field. */
export function readFlacLyrics(b: Uint8Array): string {
  if (b.length < 8 || ascii(b, 0, 4) !== 'fLaC') {
    return '';
  }
  let pos = 4;
  while (pos + 4 <= b.length) {
    const head = b[pos];
    const last = (head & 0x80) !== 0;
    const type = head & 0x7F;
    const len = (b[pos + 1] << 16) | (b[pos + 2] << 8) | b[pos + 3];
    pos += 4;
    if (pos + len > b.length) {
      break;
    }
    if (type === 4) {
      let p = pos;
      const vlen = b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24);
      p += 4 + vlen;
      if (p + 4 <= pos + len) {
        const count = b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24);
        p += 4;
        for (let i = 0; i < count && p + 4 <= pos + len; i++) {
          const clen = b[p] | (b[p + 1] << 8) | (b[p + 2] << 16) | (b[p + 3] << 24);
          p += 4;
          if (clen < 0 || p + clen > pos + len) {
            break;
          }
          const comment = decodeUtf8(b, p, p + clen);
          const eq = comment.indexOf('=');
          if (eq > 0) {
            const key = comment.substring(0, eq).toUpperCase();
            if (key === 'LYRICS' || key === 'UNSYNCEDLYRICS') {
              const t = trimLyric(comment.substring(eq + 1));
              if (t.length > 0) {
                return t;
              }
            }
          }
          p += clen;
        }
      }
    }
    pos += len;
    if (last) {
      break;
    }
  }
  return '';
}

/** `readMp4Lyrics`: the UTF-8 text of a `©lyr` data atom. */
export function readMp4Lyrics(b: Uint8Array): string {
  for (let i = 0; i + 12 < b.length; i++) {
    if (b[i] === 0xA9 && b[i + 1] === 0x6C && b[i + 2] === 0x79 && b[i + 3] === 0x72) {
      // ©lyr atom header is 8 bytes (size + type); its child is `data`.
      for (let j = i + 8; j + 8 <= Math.min(b.length, i + 64); j += 4) {
        if (ascii(b, j + 4, 4) === 'data') {
          const dsize = u32be(b, j);
          const textAt = j + 16;
          const textEnd = Math.min(b.length, j + dsize);
          if (textEnd > textAt) {
            const t = trimLyric(decodeUtf8(b, textAt, textEnd));
            if (t.length > 0) {
              return t;
            }
          }
        }
      }
    }
  }
  return '';
}

/** `embeddedLyrics`: detect the container by magic and decode its lyric tag. */
export function embeddedLyrics(path: string): string | null {
  const b = readHead(path, HEAD_BYTES);
  if (b === null || b.length === 0) {
    return null;
  }
  let t = '';
  const magic = ascii(b, 0, 4);
  if (magic === 'fLaC') {
    t = readFlacLyrics(b);
  } else if (magic.startsWith('ID3')) {
    t = readId3Uslt(b);
  } else if (b.length > 8 && ascii(b, 4, 4) === 'ftyp') {
    t = readMp4Lyrics(b);
  } else {
    t = readId3Uslt(b);
  }
  return t.length === 0 ? null : t;
}

/** `sidecarLrc`: the same-name .lrc next to the audio file, if present. */
export function sidecarLrc(songPath: string): string | null {
  const dot = songPath.lastIndexOf('.');
  const slash = songPath.lastIndexOf('/');
  if (dot <= slash) {
    return null;
  }
  const lrc = songPath.substring(0, dot) + '.lrc';
  try {
    if (!fileIo.accessSync(lrc)) {
      return null;
    }
    const text = trimLyric(fileIo.readTextSync(lrc));
    return text.length === 0 ? null : text;
  } catch (e) {
    return null;
  }
}

export class LocalLyricsHit {
  text: string = '';
  source: string = '';
}

/** `localLyrics`: .lrc sidecar first, then embedded lyrics; null if neither. */
export function localLyrics(songPath: string): LocalLyricsHit | null {
  const lrc = sidecarLrc(songPath);
  if (lrc !== null) {
    const hit = new LocalLyricsHit();
    hit.text = lrc;
    hit.source = 'lrc';
    return hit;
  }
  const emb = embeddedLyrics(songPath);
  if (emb !== null) {
    const hit = new LocalLyricsHit();
    hit.text = emb;
    hit.source = 'embedded';
    return hit;
  }
  return null;
}

/** `localLyricsSelfCheck`: build synthetic ID3/FLAC/sidecar fixtures and read back. */
export function localLyricsSelfCheck(filesDir: string): string {
  try {
    const dir = filesDir + '/lyric_probe';
    try {
      fileIo.mkdirSync(dir);
    } catch (ignored) {
      // exists
    }
    const lrcPath = dir + '/song.lrc';
    const lw = fileIo.openSync(lrcPath, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    fileIo.writeSync(lw.fd, '[00:01.00]sidecar line');
    fileIo.closeSync(lw);
    const side = sidecarLrc(dir + '/song.mp3');
    // ID3v2.3 USLT (encoding 3 = UTF-8): frame payload = enc + lang + '' + text.
    const text = '[00:02.00]embedded line';
    const payload = 1 + 3 + 1 + text.length;
    const tag = 10 + 10 + payload;
    const id3 = dir + '/embed.mp3';
    const fw = fileIo.openSync(id3, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    const hdr = new Uint8Array(tag);
    const put = (s: string, at: number): void => {
      for (let i = 0; i < s.length; i++) {
        hdr[at + i] = s.charCodeAt(i);
      }
    };
    put('ID3', 0);
    hdr[3] = 3;
    hdr[6] = (tag - 10) >> 7;
    hdr[7] = (tag - 10) & 0x7F;
    put('USLT', 10);
    const body = payload;
    hdr[14] = (body >> 24) & 0xFF;
    hdr[15] = (body >> 16) & 0xFF;
    hdr[16] = (body >> 8) & 0xFF;
    hdr[17] = body & 0xFF;
    hdr[20] = 3;
    put('eng', 21);
    put(text, 25);
    fileIo.writeSync(fw.fd, hdr.buffer);
    fileIo.closeSync(fw);
    const emb = embeddedLyrics(id3);
    // FLAC: fLaC + last VORBIS_COMMENT block with LYRICS=flac line.
    const flacText = 'LYRICS=[00:03.00]flac line';
    const vendor = 'probe';
    const blockLen = 4 + vendor.length + 4 + 4 + flacText.length;
    const flac = new Uint8Array(4 + 4 + blockLen);
    const putF = (s: string, at: number): void => {
      for (let i = 0; i < s.length; i++) {
        flac[at + i] = s.charCodeAt(i);
      }
    };
    putF('fLaC', 0);
    flac[4] = 0x84;
    flac[5] = (blockLen >> 16) & 0xFF;
    flac[6] = (blockLen >> 8) & 0xFF;
    flac[7] = blockLen & 0xFF;
    flac[8] = vendor.length;
    putF(vendor, 12);
    flac[17] = 1;
    flac[21] = flacText.length;
    putF(flacText, 25);
    const fflac = dir + '/embed.flac';
    const fw2 = fileIo.openSync(fflac, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    fileIo.writeSync(fw2.fd, flac.buffer);
    fileIo.closeSync(fw2);
    const fl = embeddedLyrics(fflac);
    // MP4: ©lyr -> data atom (8-byte header + 8-byte type/locale) + text.
    const mpText = 'mp4 line';
    const mp = new Uint8Array(12 + 8 + 16 + mpText.length);
    mp[4] = 0x66; mp[5] = 0x74; mp[6] = 0x79; mp[7] = 0x70; // ftyp
    mp[12] = 0xA9; mp[13] = 0x6C; mp[14] = 0x79; mp[15] = 0x72;
    mp[24] = 0x64; mp[25] = 0x61; mp[26] = 0x74; mp[27] = 0x61; // data
    mp[28] = 0; mp[29] = 0; mp[30] = 0; mp[31] = 0;
    mp[32] = 0; mp[33] = 0; mp[34] = 0; mp[35] = 0;
    const dsize = 16 + mpText.length;
    mp[20] = (dsize >> 24) & 0xFF; mp[21] = (dsize >> 16) & 0xFF; mp[22] = (dsize >> 8) & 0xFF; mp[23] = dsize & 0xFF;
    for (let i = 0; i < mpText.length; i++) {
      mp[36 + i] = mpText.charCodeAt(i);
    }
    const mp4 = dir + '/embed.m4a';
    const fw3 = fileIo.openSync(mp4, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
    fileIo.writeSync(fw3.fd, mp.buffer);
    fileIo.closeSync(fw3);
    const mpOut = embeddedLyrics(mp4);
    const ok = side === '[00:01.00]sidecar line' && emb === text && fl === '[00:03.00]flac line'
      && mpOut === mpText;
    return `${ok ? 'PASS' : 'FAIL'} lrc=${side === null ? 0 : 1} id3=${emb === text ? 1 : 0} `
      + `flac=${fl === '[00:03.00]flac line' ? 1 : 0} mp4=${mpOut === mpText ? 1 : 0}`;
  } catch (e) {
    return `SETUP_FAIL ${JSON.stringify(e)}`;
  }
}