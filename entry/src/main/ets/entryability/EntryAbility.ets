import { AbilityConstant, UIAbility, Want, appRecovery } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { WindowBars } from '../kit/WindowBars';

// 入口 Ability：只负责窗口（全屏沉浸 + 安全区）与加载入口页。
// 页面层的路由、页面栈、帧泵都在 pages/Index 里，不在这里。
//
// 全屏口径（2026-12-09 真机首次验证后补上）：
//   - 之前窗口没有做沉浸式，真机上状态栏与底部导航条是白边（见 HANDOFF 第 11 节）。
//   - 现在内容延伸到系统栏之下，系统栏透明，窗口底色纯黑，避免白边与白闪。
//   - 安全区（状态栏/灵动岛/底部手势条）与窗口尺寸以 px 写进 AppStorage，
//     供页面层喂给 kit 的 Scale —— 布局不再写死 1080×2160 参考机。
//
// 窗口 API 全部会抛 BusinessError：任何一步失败都只记日志、不让启动崩掉
// （第一版没兜，真机上启动即退，进程消失）。
const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneWindow';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // 状态保存通道（appRecovery）：`want.parameters` 是恢复重启时回灌的存下状态，
    // 页面层在 `buildStack` 里读 `savedStack` 这个键；普通冷启动没有这个键，置空。
    const params = want.parameters;
    const saved = params === undefined ? undefined : params['savedStack'];
    const openNp = params === undefined ? undefined : params['openNp'];
    if (openNp !== undefined) {
      const n: number = AppStorage.get<number>('openNpAsk') ?? 0;
      AppStorage.setOrCreate<number>('openNpAsk', n + 1);
      hilog.info(DOMAIN, TAG, 'open np ask: count=%{public}d', n + 1);
    }
    AppStorage.setOrCreate<string>('savedStack', typeof saved === 'string' ? saved : '');
    try {
      appRecovery.enableAppRecovery(appRecovery.RestartFlag.RESTART_WHEN_JS_CRASH,
        appRecovery.SaveOccasionFlag.SAVE_WHEN_ERROR, appRecovery.SaveModeFlag.SAVE_WITH_FILE);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'enableAppRecovery failed: %{public}s', JSON.stringify(e));
    }
    hilog.info(DOMAIN, TAG, 'state channel: reason=%{public}d saved=%{public}s',
      launchParam.launchReason, typeof saved === 'string' ? saved : 'none');
  }

  /**
   * `onSaveState(reason, wantParam)`：页面层 `saveStack` 调 `appRecovery.saveAppState()` 时
   * 触发（崩溃时由 SAVE_WHEN_ERROR 触发），把页面刚写进 AppStorage 的 `stackCodec`
   * 放进 `wantParam`，恢复重启时由 `onCreate` 读回。
   */
  onSaveState(reason: AbilityConstant.StateType,
    wantParam: Record<string, Object>): AbilityConstant.OnSaveResult {
    const codec = AppStorage.get<string>('stackCodec');
    if (codec !== undefined && codec.length > 0) {
      wantParam['savedStack'] = codec;
    }
    hilog.info(DOMAIN, TAG, 'state saved: reason=%{public}d codec=%{public}s', reason,
      codec === undefined ? 'none' : codec);
    return AbilityConstant.OnSaveResult.ALL_AGREE;
  }

  /**
   * `onNewWant(want, launchParam)`：应用已经在跑时又来一次启动请求。
   *
   * 原版对应物是 MainActivity.kt:159-173 的 `onNewIntent`：`home(intent)`（MainActivity.kt:251，
   * ACTION_MAIN + CATEGORY_HOME）成立就 `homes++`；Launcher.kt:598-607 的 `WarmHome` 监这个计数的
   * 变化，`homes > 0` 时 `leaveEntry { onHome(); stack.home(kind) }`。本应用的 module.json5 已声明
   * `action.system.home` + `entity.system.home`（对应安卓的 HOME intent-filter），这里把计数写进
   * AppStorage 的 `homes`，页面层的帧泵每帧读一次。
   *
   * 冷启动不走这里：原版的 `homes` 只在 `onNewIntent` 里自增（MainActivity.kt:97 的 `homeTask` 是
   * 另一回事），所以应用没在跑时来的 home 意图不会触发回首页。
   *
   * 原版同一个函数里的 `idle.stamp` / `coreExtra` / `CoverLaunch` 三支端口都没有对应物（端口没有
   * idle 时钟，也没有 CoverActivity），这里只接 home 这一支。
   */
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const openNp = want.parameters === undefined ? undefined : want.parameters['openNp'];
    if (openNp !== undefined) {
      const n: number = AppStorage.get<number>('openNpAsk') ?? 0;
      AppStorage.setOrCreate<number>('openNpAsk', n + 1);
      hilog.info(DOMAIN, TAG, 'open np ask: count=%{public}d', n + 1);
    }
    const action: string = want.action === undefined ? '' : want.action;
    const entities: string[] = want.entities === undefined ? [] : want.entities;
    const home: boolean = action === 'action.system.home'
      && entities.indexOf('entity.system.home') >= 0;
    hilog.info(DOMAIN, TAG, 'new want: action=%{public}s entities=%{public}s home=%{public}s '
      + 'reason=%{public}d', action.length > 0 ? action : 'none', JSON.stringify(entities),
      String(home), launchParam.launchReason);
    if (!home) {
      return;
    }
    const homes: number = AppStorage.get<number>('homes') ?? 0;
    AppStorage.setOrCreate<number>('homes', homes + 1);
    hilog.info(DOMAIN, TAG, 'home ask: homes=%{public}d', homes + 1);
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    let win: window.Window | null = null;
    try {
      win = windowStage.getMainWindowSync();
    } catch (e) {
      hilog.error(DOMAIN, TAG, 'getMainWindowSync failed: %{public}s', JSON.stringify(e));
    }
    if (win !== null) {
      this.applyFullScreen(win);
      this.publishGeometry(win);
      // Platform.systemBars: status bar hidden from the start, nav bar shown.
      WindowBars.attach(win);
      WindowBars.reset();
      WindowBars.apply(true, false);
      try {
        // 窗口尺寸变化（旋转、分屏、折叠态）时刷新安全区与尺寸。
        win.on('windowSizeChange', () => {
          if (win !== null) {
            this.publishGeometry(win);
          }
        });
      } catch (e) {
        hilog.warn(DOMAIN, TAG, 'windowSizeChange subscribe failed: %{public}s', JSON.stringify(e));
      }
    }
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'loadContent failed: %{public}s', JSON.stringify(err));
        return;
      }
      // 窗口在 loadContent 之后才算就绪：这里再补一次底色，
      // 否则 onWindowStageCreate 里的那次会抛 1300002（真机已复现）。
      if (win !== null) {
        try {
          win.setWindowBackgroundColor('#FF000000');
        } catch (e) {
          hilog.warn(DOMAIN, TAG, 'setWindowBackgroundColor retry failed: %{public}s', JSON.stringify(e));
        }
      }
    });
  }

  private applyFullScreen(win: window.Window): void {
    try {
      win.setWindowBackgroundColor('#FF000000');
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'setWindowBackgroundColor failed: %{public}s', JSON.stringify(e));
    }
    try {
      win.setWindowLayoutFullScreen(true);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'setWindowLayoutFullScreen failed: %{public}s', JSON.stringify(e));
    }
    try {
      win.setWindowSystemBarProperties({
        statusBarColor: '#00000000',
        navigationBarColor: '#00000000',
        statusBarContentColor: '#FFFFFFFF',
        navigationBarContentColor: '#FFFFFFFF',
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'setWindowSystemBarProperties failed: %{public}s', JSON.stringify(e));
    }
  }

  // 安全区与窗口尺寸（px）写进 AppStorage，页面层消费：
  //   safeTop    状态栏 / 灵动岛 / 挖孔的上边距
  //   safeBottom 底部手势条的下边距
  //   winW/winH  窗口像素尺寸
  private publishGeometry(win: window.Window): void {
    let safeTop = 0;
    let safeBottom = 0;
    let width = 0;
    let height = 0;
    try {
      const sys = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const nav = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      safeTop = Math.max(sys.topRect.height, cutout.topRect.height);
      safeBottom = Math.max(nav.bottomRect.height, sys.bottomRect.height);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'getWindowAvoidArea failed: %{public}s', JSON.stringify(e));
    }
    try {
      const rect = win.getWindowProperties().windowRect;
      width = rect.width;
      height = rect.height;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'getWindowProperties failed: %{public}s', JSON.stringify(e));
    }
    AppStorage.setOrCreate<number>('safeTop', safeTop);
    AppStorage.setOrCreate<number>('safeBottom', safeBottom);
    AppStorage.setOrCreate<number>('winW', width);
    AppStorage.setOrCreate<number>('winH', height);
    hilog.info(DOMAIN, TAG, 'geometry top=%{public}d bottom=%{public}d w=%{public}d h=%{public}d',
      safeTop, safeBottom, width, height);
  }
}
