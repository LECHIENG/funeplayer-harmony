// Picker: let the user choose audio files, and keep access to them afterwards.
//
// HarmonyOS gives a third-party app no way to enumerate the media library:
// `READ_AUDIO` is `system_basic` and unavailable, and `mediaLibrary` is absent
// from API 26. The picker is the only door: `DocumentViewPicker` browses the
// real file tree (Music, Download, Documents, an SD card), so the user can add
// the music that is actually on the device — from any folder, up to the
// picker's own ceiling of 500 files at a time.
//
// `AudioViewPicker` would be the other door, but it lists the media library
// only, and a phone whose music was copied in by a file manager (or whose media
// scan has not indexed it) shows an empty list there, which is why this build
// opens the document picker instead.
//
// The folder mode of the document picker (`DocumentSelectMode.FOLDER`, gated
// behind the FolderSelection system capability) was tried and rejected on
// device: the picker does return a granted directory URI
// (`file://docs/storage/Users/currentUser/...`), but `fileIo.listFile` refuses
// it with 13900020 (invalid argument) — the fs API lists sandbox paths, not
// document URIs — so a picked folder cannot be walked and would only be a row
// that imports nothing.
//
// A picked URI is only readable for the life of the grant. To survive a
// restart, the app persists it with `fileShare.persistPermission`, which needs
// `ohos.permission.FILE_ACCESS_PERSIST` (a `system_grant` at `normal` level,
// so it is granted silently — no dialogue). Without it the call fails with 201.

import { picker, fileShare } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FunePicker';

/** The picker's own ceiling: `maxSelectNumber` must be 1–500. */
export const MAX_SELECT: number = 500;

/** The audio extensions the library indexes, in the document picker's syntax. */
const AUDIO_FILTER: string =
  'Audio or M3U (.mp3, .m4a, .aac, .flac, .ogg, .opus, .wav, .wma, .ape, .m3u, .m3u8)|.mp3,.m4a,.aac,.flac,.ogg,.opus,.wav,.wma,.ape,.m3u,.m3u8';

/**
 * `pickFiles`: the multi-file door — the device's own file browser, filtered to
 * audio, up to `max` files.
 *
 * A cancelled picker rejects; that is the normal way to say "nothing", so it is
 * flattened to an empty array and the caller does not have to distinguish a
 * cancel from a real failure.
 */
export async function pickFiles(ctx: common.UIAbilityContext, max: number): Promise<Array<string>> {
  const opts: picker.DocumentSelectOptions = new picker.DocumentSelectOptions();
  opts.maxSelectNumber = max > MAX_SELECT ? MAX_SELECT : max;
  opts.fileSuffixFilters = [AUDIO_FILTER];
  opts.selectMode = picker.DocumentSelectMode.FILE;
  const p: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
  try {
    return await p.select(opts);
  } catch (e) {
    hilog.info(DOMAIN, TAG, 'file pick cancelled or failed: %{public}s', JSON.stringify(e));
    return [];
  }
}

/**
 * `persistRead`: turn the picked URIs into a permission that outlives the
 * process, so the library is still playable after a restart.
 *
 * Only read access is asked for; the player never writes to the user's files.
 */
export async function persistRead(uris: Array<string>): Promise<void> {
  if (uris.length === 0) {
    return;
  }
  const policies: Array<fileShare.PolicyInfo> = [];
  for (let i = 0; i < uris.length; i++) {
    const pi: fileShare.PolicyInfo = {
      uri: uris[i],
      operationMode: fileShare.OperationMode.READ_MODE,
    };
    policies.push(pi);
  }
  try {
    await fileShare.persistPermission(policies);
  } catch (e) {
    // 201 means FILE_ACCESS_PERSIST was not granted; the files stay readable
    // for this run but not the next, so this is degraded, not fatal.
    hilog.warn(DOMAIN, TAG, 'persistPermission failed: %{public}s', JSON.stringify(e));
  }
}

/**
 * `activateRead`: re-enable grants that were persisted in an earlier run.
 *
 * `persistPermission` writes the grant down, but a new process starts with it
 * *stored*, not *active* — the SDK's own words are "enable the URI that have been
 * permanently authorized". Without this call every indexed file answers
 * 13900001 (operation not permitted) after a restart, which is what made a
 * rescan drop the whole library on device.
 */
export async function activateRead(uris: Array<string>): Promise<void> {
  if (uris.length === 0) {
    return;
  }
  const policies: Array<fileShare.PolicyInfo> = [];
  for (let i = 0; i < uris.length; i++) {
    const pi: fileShare.PolicyInfo = {
      uri: uris[i],
      operationMode: fileShare.OperationMode.READ_MODE,
    };
    policies.push(pi);
  }
  try {
    await fileShare.activatePermission(policies);
    hilog.info(DOMAIN, TAG, 'activated %{public}d persisted grants', policies.length);
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'activatePermission failed: %{public}s', JSON.stringify(e));
  }
}

/** `dropRead`: give a persisted grant back when a URI leaves the library. */export async function dropRead(uris: Array<string>): Promise<void> {
  if (uris.length === 0) {
    return;
  }
  const policies: Array<fileShare.PolicyInfo> = [];
  for (let i = 0; i < uris.length; i++) {
    const pi: fileShare.PolicyInfo = {
      uri: uris[i],
      operationMode: fileShare.OperationMode.READ_MODE,
    };
    policies.push(pi);
  }
  try {
    await fileShare.deactivatePermission(policies);
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'deactivate failed: %{public}s', JSON.stringify(e));
  }
}
