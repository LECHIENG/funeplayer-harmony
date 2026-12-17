// M21-1: Folders — pick a real directory tree and walk it recursively.
//
// The Android original asks SAF for a tree URI (`OpenDocumentTree`) and walks
// it with DocumentFile. On HarmonyOS the equivalent picker is
// `DocumentViewPicker` in FOLDER mode. The URI it returns is a document URI
// (`file://docs/storage/Users/currentUser/...`), which `fileIo.listFile`
// rejects (13900020), so the folder is walked by its storage path after
// stripping the `file://docs` scheme; grants are persisted with the same
// `persistRead` path as picked files. Directories are walked depth-first up to
// MAX_DEPTH so multi-level Music/Artist/Album trees import completely.

import { picker, fileShare, fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneFolder';
const MAX_DEPTH: number = 24;
const MAX_FILES: number = 20000;
const MAX_LOG_ERRORS: number = 8;

const AUDIO_EXT: string[] = ['.mp3', '.m4a', '.aac', '.flac', '.ogg', '.opus', '.wav', '.wma', '.ape'];

export class FolderScanResult {
  uri: string = '';
  name: string = '';
  path: string = '';
  files: string[] = [];
  playlists: string[] = [];
  dirs: number = 0;
  errors: string[] = [];
  cancelled: boolean = false;
}

function isPlaylist(name: string): boolean {
  const low = name.toLowerCase();
  return low.endsWith('.m3u') || low.endsWith('.m3u8');
}

function isAudio(name: string): boolean {
  const low = name.toLowerCase();
  for (let i = 0; i < AUDIO_EXT.length; i++) {
    if (low.endsWith(AUDIO_EXT[i])) {
      return true;
    }
  }
  return false;
}

/** `dirPathOf`: document URI -> storage path the fs API can list. */
export function dirPathOf(uri: string): string {
  let s = uri;
  const cut = s.indexOf('?');
  if (cut >= 0) {
    s = s.substring(0, cut);
  }
  if (s.startsWith('file://docs')) {
    s = s.substring('file://docs'.length);
  } else if (s.startsWith('file://')) {
    s = s.substring('file://'.length);
  }
  // file://docs/storage/Users/currentUser/Music -> /storage/Users/currentUser/Music
  if (s.length > 0 && s.charAt(0) !== '/') {
    s = '/' + s;
  }
  while (s.length > 1 && s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return decodeURIComponent(s);
}

function baseName(path: string): string {
  const parts = path.split('/');
  return parts.length === 0 ? path : parts[parts.length - 1];
}

async function listDir(path: string): Promise<string[]> {
  return await fs.listFile(path);
}

/** `walk`: depth-first audio collection. Symlink-ish errors are logged, not fatal. */
async function walk(dir: string, depth: number, out: FolderScanResult): Promise<void> {
  if (depth > MAX_DEPTH || out.files.length >= MAX_FILES) {
    return;
  }
  let names: string[];
  try {
    names = await listDir(dir);
  } catch (e) {
    if (out.errors.length < MAX_LOG_ERRORS) {
      out.errors.push(`${dir}:${JSON.stringify(e)}`);
    }
    return;
  }
  names.sort();
  for (let i = 0; i < names.length; i++) {
    const name = names[i];
    if (name.length === 0 || name.startsWith('.')) {
      continue;
    }
    if (out.files.length >= MAX_FILES) {
      return;
    }
    const full = dir.endsWith('/') ? dir + name : dir + '/' + name;
    if (isAudio(name)) {
      out.files.push(full);
      continue;
    }
    if (isPlaylist(name)) {
      out.playlists.push(full);
      continue;
    }
    let isDir = false;
    try {
      isDir = (await fs.stat(full)).isDirectory();
    } catch (e) {
      continue;
    }
    if (isDir) {
      out.dirs++;
      await walk(full, depth + 1, out);
    }
  }
}

/** `pickFolderUri`: the system folder picker; [] on cancel or unsupported. */
export async function pickFolderUri(ctx: common.UIAbilityContext): Promise<string[]> {
  const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
  opts.maxSelectNumber = 1;
  opts.selectMode = picker.DocumentSelectMode.FOLDER;
  opts.authMode = true;
  const p: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
  try {
    return await p.select(opts);
  } catch (e) {
    hilog.info(DOMAIN, TAG, 'folder pick cancelled or failed: %{public}s', JSON.stringify(e));
    return [];
  }
}

/** `scanPicked`: walk one picked directory URI and return its audio files. */
export async function scanPickedDirectory(uri: string): Promise<FolderScanResult> {
  const out = new FolderScanResult();
  out.uri = uri;
  const path = dirPathOf(uri);
  out.path = path;
  out.name = baseName(path);
  await walk(path, 0, out);
  if (out.files.length === 0 && out.errors.length > 0) {
    // Fall back to the untouched URI: some providers accept the document URI
    // directly on newer builds.
    const alt = new FolderScanResult();
    alt.uri = uri;
    alt.path = uri;
    alt.name = baseName(path);
    await walk(uri, 0, alt);
    if (alt.files.length > 0 || alt.errors.length === 0) {
      return alt;
    }
  }
  return out;
}

/** `persistTree`: keep the folder grant so the indexed files survive restart. */
export async function persistTree(uri: string): Promise<void> {
  const policy: fileShare.PolicyInfo = {
    uri: uri,
    operationMode: fileShare.OperationMode.READ_MODE,
  };
  try {
    await fileShare.persistPermission([policy]);
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'persist folder failed: %{public}s', JSON.stringify(e));
  }
}

/**
 * `folderScanSelfCheck`: build a three-level tree under the app's files dir
 * (a/b/c with two audio files and one note) and verify the same recursive walk
 * used by the picker finds exactly the two audio files. Logged on startup.
 */
export async function folderScanSelfCheck(filesDir: string): Promise<string> {
  const root = filesDir + '/folder_probe/a/b/c';
  try {
    const parts = ['folder_probe', 'folder_probe/a', 'folder_probe/a/b', 'folder_probe/a/b/c'];
    for (let i = 0; i < parts.length; i++) {
      const d = filesDir + '/' + parts[i];
      if (!(await fs.access(d))) {
        await fs.mkdir(d);
      }
    }
    const files: string[] = [root + '/track1.mp3', root + '/track2.flac', root + '/note.txt'];
    for (let i = 0; i < files.length; i++) {
      const fd = await fs.open(files[i], fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      fs.closeSync(fd);
    }
    const plPath = filesDir + '/folder_probe/list.m3u8';
    const plFd = await fs.open(plPath, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    await fs.write(plFd.fd, '#EXTM3U\n#PLAYLIST:Probe\na/b/c/track1.mp3\na/b/c/track2.flac\n');
    fs.closeSync(plFd);
  } catch (e) {
    return `SETUP_FAIL ${JSON.stringify(e)}`;
  }
  const res = await scanPickedDirectory(filesDir + '/folder_probe');
  const ok = res.files.length === 2 && res.dirs >= 3 && res.playlists.length === 1
    && res.files.some((f: string): boolean => f.endsWith('track1.mp3'))
    && res.files.some((f: string): boolean => f.endsWith('track2.flac'));
  return `${ok ? 'PASS' : 'FAIL'} audio=${res.files.length} dirs=${res.dirs} playlists=${res.playlists.length} errors=${res.errors.length}`;
}

/** `scanFolder`: pick + walk + persist, logging how many files/dirs were found. */
export async function scanFolder(ctx: common.UIAbilityContext): Promise<FolderScanResult> {
  const picked = await pickFolderUri(ctx);
  if (picked.length === 0) {
    const none = new FolderScanResult();
    none.cancelled = true;
    return none;
  }
  const res = await scanPickedDirectory(picked[0]);
  await persistTree(picked[0]);
  hilog.info(DOMAIN, TAG, 'folder scan: name=%{public}s dirs=%{public}d audio=%{public}d errors=%{public}d',
    res.name, res.dirs, res.files.length, res.errors.length);
  for (let i = 0; i < res.errors.length; i++) {
    hilog.warn(DOMAIN, TAG, 'folder scan error: %{public}s', res.errors[i]);
  }
  return res;
}