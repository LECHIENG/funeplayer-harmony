// Ported from app/.../WindowBars.kt + kit/kit/.../Platform.kt `systemBars`:
// the status bar is always hidden (BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE), and
// the navigation bar shows only while `row && !scene` — `scene` is the saver
// being up (MusicHost.saverShown). On HarmonyOS `setWindowSystemBarEnable`
// takes the list of bars to show: `['navigation']` hides the status bar,
// `[]` hides both for the saver's full-screen scene.

import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneWindow';

export class WindowBars {
  private static win: window.Window | null = null;
  private static last: string = '';

  static attach(w: window.Window): void {
    WindowBars.win = w;
  }

  /** `apply(row, scene)`: row = look.navBar, scene = saver shown. */
  static apply(row: boolean, scene: boolean): void {
    const shown = row && !scene;
    const key = shown ? 'nav' : 'none';
    if (key === WindowBars.last) {
      return;
    }
    const w = WindowBars.win;
    if (w === null) {
      return;
    }
    try {
      w.setWindowSystemBarEnable(shown ? ['navigation'] : []);
      WindowBars.last = key;
      hilog.info(DOMAIN, TAG, 'system bars: nav=%{public}s', String(shown));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'setWindowSystemBarEnable failed: %{public}s', JSON.stringify(e));
    }
  }

  /** Re-apply after a window is recreated. */
  static reset(): void {
    WindowBars.last = '';
  }
}