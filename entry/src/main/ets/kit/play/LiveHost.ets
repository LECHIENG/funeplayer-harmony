// The live host for the Now Playing input path: `NpHost` answered by the real
// player, so `NpInput` (the ported `MusicHost` input semantics) can run on the
// device with nothing faked.
//
// Upstream `MusicHost` answers these from the page stack and the overlays. This
// build has one page and no overlays yet, so:
//
//   * `npLive` is always true — the page is the top of the stack and at rest.
//   * `back` stops playback, which is the only "leave" this build has.
//   * `queue`, `info`, `controls`, `lyricsSheet` are not ported, so they report
//     themselves through `onMissing` instead of pretending to work.
//   * `seekTo` drives the real machine, `queued` is always true (the shipped
//     library is inside the HAP), and `toast` collects a line the page shows.
//
// Every one of those is a seam, not an invention: when the sheet is ported its
// method here is replaced by the real one and nothing else changes.

import { common } from '@kit.AbilityKit';
import { NowPlayingModel } from '../np/NowPlayingModel';
import { NpHost, NpInput } from '../np/NpInput';
import { NpOnAct } from '../np/NpLayer';
import { LivePlayer } from './Live';

/** The line the last toast asked for, and how many have been asked for. */
export class ToastLine {
  text: string = '';
  title: string = '';
  count: number = 0;

  set(line: string, title: string): void {
    this.text = line;
    this.title = title;
    this.count++;
  }
}

/**
 * `NpHost` over `LivePlayer`.
 *
 * `onMissing` is called with the name of the page or overlay a gesture asked
 * for but this build does not have; the page prints it, so a missing sheet is
 * visible instead of silent.
 */
export class LiveHost implements NpHost {
  private readonly live: LivePlayer;
  private readonly toastLine: ToastLine;
  readonly onMissing: (name: string) => void;

  constructor(live: LivePlayer, toastLine: ToastLine, onMissing: (name: string) => void) {
    this.live = live;
    this.toastLine = toastLine;
    this.onMissing = onMissing;
  }

  npLive(): boolean {
    return true;
  }

  back(): void {
    this.live.player.stop();
  }

  queue(): void {
    this.onMissing('queue');
  }

  info(): void {
    this.onMissing('info');
  }

  controls(): void {
    this.onMissing('volume');
  }

  lyricsSheet(): void {
    this.onMissing('lyrics offset');
  }

  lyricsView(): boolean {
    return true;
  }

  artHold(): boolean {
    return false;
  }

  queued(): boolean {
    return true;
  }

  seekTo(ms: number): void {
    this.live.seekTo(ms);
  }

  poke(): void {
    // The idle timer is not ported (it belongs to the saver), so there is
    // nothing to restart yet.
  }

  toast(now: number, line1: string, line2: string): void {
    this.toastLine.set(line1, line2);
  }

  mvOffered(): boolean {
    return false;
  }

  lyricsModeChanged(on: boolean): void {
    this.toastLine.set(on ? 'lyrics mode on' : 'lyrics mode off', '');
  }

  phoneLyricsSetMode(on: boolean): void {
    // No external session in this build, so the echo has nothing to write to.
  }

  phoneLyricsMode(): boolean {
    return false;
  }
}

/** `NpOnSeek` over the live machine. */
export class LiveSeek {
  private readonly live: LivePlayer;

  constructor(live: LivePlayer) {
    this.live = live;
  }

  seek(ms: number): void {
    this.live.seekTo(ms);
  }
}

/** `NpOnAct` over `NpInput`: the `act` the touch layer reports is `npTap`. */
export class LiveAct implements NpOnAct {
  private readonly input: NpInput;

  constructor(input: NpInput) {
    this.input = input;
  }

  act(a: number): void {
    this.input.tap(a);
  }
}

/** Unused import guard: `common` keeps this file's ability-context shape. */
export type HostContext = common.UIAbilityContext;

/** The model the host reads, so a caller does not need two handles. */
export type HostModel = NowPlayingModel;
