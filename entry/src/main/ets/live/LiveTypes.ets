/**
 * live 模块对外公开类型（M4 真实播放器按此接入）。
 *
 * 边界：本目录只负责「AVSession 媒体会话 + 音频长时任务」，驱动系统媒体岛/灵动岛；
 * 不接真实播放器，不依赖 kit/** 下任何代码。
 */

/** 循环模式（对外口径，与 AVSession LoopMode 解耦）。 */
export type LiveLoopMode = 'sequence' | 'single' | 'list' | 'shuffle';

/** 当前曲目信息。M4 由真实播放器喂给会话。 */
export interface LiveTrackInfo {
  /** 曲目标题。 */
  title: string;
  /** 艺术家。 */
  artist: string;
  /** 专辑名。 */
  album: string;
  /** 曲目总时长，毫秒。 */
  durationMs: number;
}

/** 播放状态快照。 */
export interface LivePlayState {
  /** true = 播放态，false = 暂停态。 */
  playing: boolean;
  /** 当前播放位置，毫秒。 */
  positionMs: number;
  /** 可选循环模式，缺省按顺序播放。 */
  loopMode?: LiveLoopMode;
}

/** 系统媒体岛/锁屏/线控命令回调槽。M4 真实播放器接入时回填。 */
export interface LiveCommandSink {
  /** 系统发来播放命令。 */
  play(): void;
  /** 系统发来暂停命令。 */
  pause(): void;
  /** 系统发来停止命令。 */
  stop(): void;
  /** 切下一首。 */
  next(): void;
  /** 切上一首。 */
  previous(): void;
  /** 跳转到指定位置（毫秒）。 */
  seekTo(ms: number): void;
  /** 系统切换循环模式。 */
  setLoopMode(mode: LiveLoopMode): void;
}

/** 模块对外控制器句柄。 */
export interface LiveSessionController {
  /** 推送 / 更新曲目元数据（标题、艺术家、专辑、时长）。 */
  updateTrack(track: LiveTrackInfo): Promise<void>;

  /** 推送播放状态（播放/暂停、进度、循环模式）。 */
  updatePlayState(state: LivePlayState): Promise<void>;

  /** 进入播放态：申请 AUDIO_PLAYBACK 长时任务（绑定 AVSession），状态置 PLAY。 */
  play(): Promise<void>;

  /** 进入暂停态：停止长时任务，状态置 PAUSE。 */
  pause(): Promise<void>;

  /** 注销会话、释放长时任务，清理系统侧会话资源。 */
  destroy(): Promise<void>;
}
