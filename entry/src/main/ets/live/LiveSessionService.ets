/**
 * live 模块实现：AVSession 媒体会话 + AUDIO_PLAYBACK 音频长时任务。
 *
 * 链路（M4 才接真实播放器，当前用假数据驱动）：
 *   1. createAVSession(context, tag, 'audio') 建会话；
 *   2. 注册 play/pause/stop/next/prev/seek/setLoopMode 命令回调；
 *   3. activate() 激活会话，系统媒体岛/锁屏/控制中心据此渲染；
 *   4. setAVMetadata / setAVPlaybackState 推曲目与状态；
 *   5. 播放时申请 audioPlayback 长时任务（module.json5 该 Ability 已声明
 *      backgroundModes），与同进程已激活的 AVSession 绑定；暂停/销毁时停止长时任务。
 *
 * 所有会抛 BusinessError 的 API 一律 try/catch，失败只记 hilog，绝不让自测链路崩掉。
 */

import { avSession } from '@kit.AVSessionKit';
import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { common, wantAgent, WantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  LiveLoopMode,
  LiveTrackInfo,
  LivePlayState,
  LiveCommandSink,
  LiveSessionController
} from './LiveTypes';

const DOMAIN: number = 0x0F0D;
const TAG: string = 'LiveSession';
const SESSION_TAG: string = 'fune-live';

function toLoopMode(mode: LiveLoopMode): avSession.LoopMode {
  switch (mode) {
    case 'single':
      return avSession.LoopMode.LOOP_MODE_SINGLE;
    case 'list':
      return avSession.LoopMode.LOOP_MODE_LIST;
    case 'shuffle':
      return avSession.LoopMode.LOOP_MODE_SHUFFLE;
    default:
      return avSession.LoopMode.LOOP_MODE_SEQUENCE;
  }
}

function toLiveLoop(mode: avSession.LoopMode): LiveLoopMode {
  switch (mode) {
    case avSession.LoopMode.LOOP_MODE_SINGLE:
      return 'single';
    case avSession.LoopMode.LOOP_MODE_LIST:
      return 'list';
    case avSession.LoopMode.LOOP_MODE_SHUFFLE:
      return 'shuffle';
    default:
      return 'sequence';
  }
}

class LiveSessionControllerImpl implements LiveSessionController {
  private readonly context: common.UIAbilityContext;
  private readonly sink: LiveCommandSink | null;
  private readonly targetAbility: string;
  private session: avSession.AVSession | null = null;
  private readonly ready: Promise<void>;
  private backgroundStarted: boolean = false;
  private destroyed: boolean = false;
  /** 最近一次推上去的进度，毫秒；供 play/pause 回填位置。 */
  private lastPositionMs: number = 0;

  constructor(context: common.UIAbilityContext, sink: LiveCommandSink | null, targetAbility: string) {
    this.context = context;
    this.sink = sink;
    this.targetAbility = targetAbility;
    this.ready = this.openSession();
  }

  private async openSession(): Promise<void> {
    try {
      const session: avSession.AVSession =
        await avSession.createAVSession(this.context, SESSION_TAG, 'audio');
      if (this.destroyed) {
        await session.destroy().catch(() => undefined);
        return;
      }
      this.bind(session);
      this.session = session;
      await session.activate();
      // audio 会话默认就是后台播放，这里显式声明一次，避免版本差异。
      await session.setBackgroundPlayMode(avSession.BackgroundPlayMode.ENABLE_BACKGROUND_PLAY)
        .catch(() => undefined);
      hilog.info(DOMAIN, TAG, 'session activated, id=%{public}s', session.sessionId);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'open session failed: %{public}d %{public}s', err.code, err.message);
    }
  }

  private bind(session: avSession.AVSession): void {
    try {
      session.on('play', () => {
        if (this.sink !== null) {
          this.sink.play();
        }
      });
      session.on('pause', () => {
        if (this.sink !== null) {
          this.sink.pause();
        }
      });
      session.on('stop', () => {
        if (this.sink !== null) {
          this.sink.stop();
        }
      });
      session.on('playNext', () => {
        if (this.sink !== null) {
          this.sink.next();
        }
      });
      session.on('playPrevious', () => {
        if (this.sink !== null) {
          this.sink.previous();
        }
      });
      session.on('seek', (time: number) => {
        if (this.sink !== null) {
          this.sink.seekTo(time);
        }
      });
      session.on('setLoopMode', (mode: avSession.LoopMode) => {
        if (this.sink !== null) {
          this.sink.setLoopMode(toLiveLoop(mode));
        }
      });
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'bind handlers failed: %{public}d', err.code);
    }
  }

  private async requireSession(): Promise<avSession.AVSession | null> {
    await this.ready;
    return this.session;
  }

  async updateTrack(track: LiveTrackInfo): Promise<void> {
    const session = await this.requireSession();
    if (session === null) {
      return;
    }
    const meta: avSession.AVMetadata = {
      assetId: 'live-track-1',
      title: track.title,
      artist: track.artist,
      album: track.album,
      duration: track.durationMs,
    };
    try {
      await session.setAVMetadata(meta);
      hilog.info(DOMAIN, TAG, 'metadata pushed: %{public}s - %{public}s', track.artist, track.title);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'setAVMetadata failed: %{public}d %{public}s', err.code, err.message);
    }
  }

  async updatePlayState(state: LivePlayState): Promise<void> {
    this.lastPositionMs = state.positionMs;
    const session = await this.requireSession();
    if (session === null) {
      return;
    }
    const loop: avSession.LoopMode = state.loopMode !== undefined
      ? toLoopMode(state.loopMode)
      : avSession.LoopMode.LOOP_MODE_SEQUENCE;
    const play: avSession.AVPlaybackState = {
      state: state.playing
        ? avSession.PlaybackState.PLAYBACK_STATE_PLAY
        : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
      speed: 1,
      position: { elapsedTime: state.positionMs, updateTime: Date.now() },
      loopMode: loop,
    };
    try {
      await session.setAVPlaybackState(play);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'setAVPlaybackState failed: %{public}d %{public}s', err.code, err.message);
    }
  }

  async play(): Promise<void> {
    await this.ready;
    await this.startBackground();
    const session = this.session;
    if (session === null) {
      return;
    }
    const play: avSession.AVPlaybackState = {
      state: avSession.PlaybackState.PLAYBACK_STATE_PLAY,
      speed: 1,
      position: { elapsedTime: this.lastPositionMs, updateTime: Date.now() },
    };
    try {
      await session.setAVPlaybackState(play);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'play state push failed: %{public}d', err.code);
    }
  }

  async pause(): Promise<void> {
    const session = this.session;
    if (session !== null) {
      const play: avSession.AVPlaybackState = {
        state: avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
        speed: 1,
        position: { elapsedTime: this.lastPositionMs, updateTime: Date.now() },
      };
      try {
        await session.setAVPlaybackState(play);
      } catch (e) {
        const err = e as BusinessError;
        hilog.warn(DOMAIN, TAG, 'pause state push failed: %{public}d', err.code);
      }
    }
    await this.stopBackground();
  }

  async destroy(): Promise<void> {
    this.destroyed = true;
    await this.ready;
    await this.stopBackground();
    const session = this.session;
    this.session = null;
    if (session === null) {
      return;
    }
    try {
      await session.deactivate();
      await session.destroy();
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'session destroy failed: %{public}d', err.code);
    }
  }

  /** 生成长时任务通知点击跳转的 WantAgent。 */
  private async buildWantAgent(): Promise<WantAgent> {
    const bundle: string = this.context.abilityInfo.bundleName;
    try {
      return await wantAgent.getWantAgent({
        wants: [{ bundleName: bundle, abilityName: this.targetAbility }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 1,
      });
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'build wantAgent failed: %{public}d %{public}s', err.code, err.message);
      // ArkTS only lets a `throw` carry an Error instance (arkts-limited-throw), so the
      // original BusinessError cannot be rethrown as-is; its code and message are logged
      // above and repeated here, and the caller's own catch still handles it.
      throw new Error(`buildWantAgent failed: ${err.code} ${err.message}`);
    }
  }

  /**
   * 申请 audioPlayback 长时任务（字符串数组重载）。'audioPlayback' 与 module.json5
   * 该 Ability 声明的 backgroundModes 对应；AVSession 绑定由同进程内已激活的会话
   * 承担，未接 AVSession 的 audioPlayback 会被系统取消。
   */
  private async startBackground(): Promise<void> {
    if (this.backgroundStarted) {
      return;
    }
    let agent: WantAgent;
    try {
      agent = await this.buildWantAgent();
      hilog.info(DOMAIN, TAG, 'wantAgent ok, target=%{public}s', this.targetAbility);
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'wantAgent build failed: %{public}d %{public}s', err.code, err.message);
      return;
    }
    try {
      // 字符串数组重载：'audioPlayback' 与 module.json5 里该 Ability 声明的
      // backgroundModes 对应，系统据此匹配主/子模式；AVSession 绑定由同进程内
      // 已激活的会话承担（未接 AVSession 的 audioPlayback 才会被系统取消）。
      await backgroundTaskManager.startBackgroundRunning(
        this.context, ['audioPlayback'], agent);
      this.backgroundStarted = true;
      hilog.info(DOMAIN, TAG, 'background audioPlayback started (avsession-bound)');
    } catch (e2) {
      const err2 = e2 as BusinessError;
      hilog.error(DOMAIN, TAG, 'background start failed: %{public}d %{public}s',
        err2.code, err2.message);
    }
  }

  private async stopBackground(): Promise<void> {
    if (!this.backgroundStarted) {
      return;
    }
    try {
      await backgroundTaskManager.stopBackgroundRunning(this.context);
      this.backgroundStarted = false;
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(DOMAIN, TAG, 'stop background failed: %{public}d', err.code);
    }
  }
}

/**
 * 创建一个 live 媒体会话控制器。
 *
 * @param context UIAbility 上下文（M4 由真实播放器所在 Ability 传入）。
 * @param sink 命令回调槽，可空（自测阶段不接播放器）。
 * @param targetAbility 通知点击跳转的 Ability 名，缺省为本自测 Ability。
 */
export function createLiveSession(
  context: common.UIAbilityContext,
  sink: LiveCommandSink | null = null,
  targetAbility: string = 'LiveSelfTestAbility'
): LiveSessionController {
  return new LiveSessionControllerImpl(context, sink, targetAbility);
}
