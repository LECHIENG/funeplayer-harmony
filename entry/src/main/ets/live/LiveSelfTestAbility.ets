/**
 * 自测 Ability（仅供真机验证，M4 可保留也可删除）。
 *
 * 拉起方式（hdc shell）：
 *   aa start -b com.player.zune -a LiveSelfTestAbility
 *
 * 启动后不加载页面：只创建 live 会话、推假曲目、进入播放态并申请音频长时任务，
 * 用于在真机上确认系统媒体岛/灵动岛是否出现。
 */

import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { avSession } from '@kit.AVSessionKit';
import { createLiveSession } from './LiveSessionService';
import { LiveSessionController } from './LiveTypes';

const DOMAIN: number = 0x0F0D;
const TAG: string = 'LiveSelfTest';

export default class LiveSelfTestAbility extends UIAbility {
  private controller: LiveSessionController | null = null;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.runSelfTest();
  }

  private async runSelfTest(): Promise<void> {
    try {
      // 顺带核对桌面歌词口径（API 23+），结果只进日志，不影响媒体岛。
      const lyricSupported: boolean =
        await avSession.isDesktopLyricSupported().catch(() => false);
      hilog.info(DOMAIN, TAG, 'desktop lyric supported=%{public}s', JSON.stringify(lyricSupported));

      const controller = createLiveSession(this.context, null, 'LiveSelfTestAbility');
      this.controller = controller;
      await controller.updateTrack({
        title: 'Zune 自测曲目',
        artist: 'funeplayer',
        album: 'Live Island',
        durationMs: 213000,
      });
      await controller.play();
      await controller.updatePlayState({ playing: true, positionMs: 0, loopMode: 'sequence' });
      hilog.info(DOMAIN, TAG, 'self-test pushed: fake track, playing state');
    } catch (e) {
      const err = e as BusinessError;
      hilog.error(DOMAIN, TAG, 'self-test failed: %{public}d %{public}s', err.code, err.message);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // 自测 Ability 不加载页面：窗口留空，仅用于拉起 AVSession + 长时任务。
  }

  onDestroy(): void {
    if (this.controller !== null) {
      this.controller.destroy();
      this.controller = null;
    }
  }
}
