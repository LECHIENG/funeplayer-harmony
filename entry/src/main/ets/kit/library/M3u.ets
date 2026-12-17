// M21-2: .m3u / .m3u8 playlist import and parsing.
//
// The Android original has no M3U support (0 hits in fpsrc); this is a port
// extension matching the library playlist model: entries are local audio paths
// (relative to the playlist's own folder, absolute, or file:// URIs), with
// optional #EXTINF duration/artist/title and #PLAYLIST name. Network entries
// (http/https/rtsp) are skipped because the local library only indexes files.

export class M3uEntry {
  path: string = '';
  title: string = '';
  artist: string = '';
  durationMs: number = 0;
}

export class M3uList {
  name: string = '';
  entries: M3uEntry[] = [];
}

/** Normalize `a/b/../c` and duplicate slashes without needing Node path. */
export function normalizeFsPath(p: string): string {
  let s = p.replace(/\\/g, '/');
  const out: string[] = [];
  const parts = s.split('/');
  for (let i = 0; i < parts.length; i++) {
    const seg = parts[i];
    if (seg === '' || seg === '.') {
      continue;
    }
    if (seg === '..') {
      if (out.length > 0) {
        out.pop();
      }
      continue;
    }
    out.push(seg);
  }
  return (s.startsWith('/') ? '/' : '') + out.join('/');
}

function dirName(p: string): string {
  const s = p.replace(/\\/g, '/');
  const i = s.lastIndexOf('/');
  return i < 0 ? '' : s.substring(0, i);
}

export function playlistBaseName(path: string): string {
  const s = path.replace(/\\/g, '/');
  const i = s.lastIndexOf('/');
  let name = i < 0 ? s : s.substring(i + 1);
  const dot = name.lastIndexOf('.');
  if (dot > 0) {
    name = name.substring(0, dot);
  }
  return name;
}

function decodePath(raw: string): string {
  let s = raw.trim();
  const q = s.indexOf('?');
  if (q >= 0) {
    s = s.substring(0, q);
  }
  if (s.startsWith('file://docs')) {
    s = s.substring('file://docs'.length);
  } else if (s.startsWith('file://')) {
    s = s.substring('file://'.length);
  }
  try {
    return decodeURIComponent(s);
  } catch (e) {
    return s;
  }
}

function isRemote(entry: string): boolean {
  const low = entry.toLowerCase();
  return low.startsWith('http://') || low.startsWith('https://') || low.startsWith('rtsp://')
    || low.startsWith('rtmp://') || low.startsWith('mms://');
}

/**
 * `parseM3u`: parse a playlist body. `playlistPath` anchors relative entries.
 */
export function parseM3u(text: string, playlistPath: string): M3uList {
  const list = new M3uList();
  let body = text;
  if (body.length > 0 && body.charCodeAt(0) === 0xFEFF) {
    body = body.substring(1);
  }
  const base = dirName(playlistPath);
  list.name = playlistBaseName(playlistPath);
  const lines = body.split(/\r?\n/);
  let pending: M3uEntry | null = null;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i].trim();
    if (line.length === 0) {
      continue;
    }
    if (line.startsWith('#')) {
      if (line.startsWith('#EXTINF:')) {
        const rest = line.substring('#EXTINF:'.length);
        const comma = rest.indexOf(',');
        const dur = comma >= 0 ? rest.substring(0, comma) : rest;
        const label = comma >= 0 ? rest.substring(comma + 1).trim() : '';
        pending = new M3uEntry();
        const secs = parseFloat(dur);
        pending.durationMs = isFinite(secs) && secs > 0 ? Math.round(secs * 1000) : 0;
        const dash = label.indexOf(' - ');
        if (dash > 0) {
          pending.artist = label.substring(0, dash).trim();
          pending.title = label.substring(dash + 3).trim();
        } else {
          pending.title = label;
        }
      } else if (line.startsWith('#PLAYLIST:')) {
        const n = line.substring('#PLAYLIST:'.length).trim();
        if (n.length > 0) {
          list.name = n;
        }
      }
      continue;
    }
    if (isRemote(line)) {
      pending = null;
      continue;
    }
    const entry = pending === null ? new M3uEntry() : pending;
    pending = null;
    let p = decodePath(line);
    if (!p.startsWith('/') && !/^[A-Za-z]:\//.test(p)) {
      p = base.length > 0 ? base + '/' + p : p;
    }
    entry.path = normalizeFsPath(p);
    list.entries.push(entry);
  }
  return list;
}

/** `m3uSelfCheck`: deterministic parser check run at startup. */
export function m3uSelfCheck(): string {
  const sample = '\uFEFF#EXTM3U\n'
    + '#PLAYLIST:Drive Mix\n'
    + '#EXTINF:123,Artist A - Song A\n'
    + '../Music/Album A/01.mp3\n'
    + '#EXTINF:42.5,Song B\n'
    + '/storage/music/b.flac\n'
    + 'https://example.com/stream.mp3\n'
    + 'sub%20dir/c.m4a\n';
  const list = parseM3u(sample, '/storage/music/lists/mix.m3u8');
  const ok = list.name === 'Drive Mix' && list.entries.length === 3
    && list.entries[0].path === '/storage/music/Music/Album A/01.mp3'
    && list.entries[0].artist === 'Artist A' && list.entries[0].title === 'Song A'
    && list.entries[0].durationMs === 123000
    && list.entries[1].path === '/storage/music/b.flac' && list.entries[1].title === 'Song B'
    && list.entries[2].path === '/storage/music/lists/sub dir/c.m4a';
  return `${ok ? 'PASS' : 'FAIL'} name=${list.name} entries=${list.entries.length}`;
}