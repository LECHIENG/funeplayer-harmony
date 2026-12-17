// Window geometry for the kit's Scale: the HarmonyOS window's pixel rect and
// its five avoid areas, mapped onto the kit `Window` record `Scale.kt` reads.
//
// Android reads these from `WindowInsets`; HarmonyOS exposes the same five
// groups through `getWindowAvoidArea`. The mapping is:
//
//   statusBars      <- TYPE_SYSTEM top / left / right (the status bar)
//   navigationBars  <- TYPE_NAVIGATION_INDICATOR, plus TYPE_SYSTEM bottom
//                      (a three-button bar lives in TYPE_SYSTEM)
//   systemGestures  <- TYPE_SYSTEM_GESTURE
//   cutout          <- TYPE_CUTOUT
//   ime             <- TYPE_KEYBOARD
//
// `TYPE_SYSTEM_GESTURE` is documented in the SDK as unsupported on current
// devices, so `navMode()` cannot tell a gesture-nav phone from a window with no
// insets at all. `geoNav()` resolves that: a bottom navigation indicator is the
// gesture bar, so it means `Nav.Gesture`. Everything else is `Scale.kt`'s own
// decision and is not re-derived here.

import { window } from '@kit.ArkUI';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { Insets, Nav, Scale, Surface, Window, navMode } from './Fonts';
import { scale } from './Scale';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneGeo';

/** Shared empty insets: `Insets` is immutable, so one instance serves every zero group. */
const ZERO: Insets = new Insets(0, 0, 0, 0);

function side(r: window.Rect): number {
  return r.width;
}

function depth(r: window.Rect): number {
  return r.height;
}

/** One avoid area as insets: its left / top / right / bottom extents. */
export function avoidInsets(a: window.AvoidArea): Insets {
  return new Insets(side(a.leftRect), depth(a.topRect), side(a.rightRect), depth(a.bottomRect));
}

/**
 * `windowOf`: the kit `Window` for a live window. Every window query can throw
 * a BusinessError, so they are all read inside one `try`: a failed query leaves
 * its group at zero, and a failed rect falls back to the published geometry.
 */
export function windowOf(win: window.Window): Window {
  let width = 0;
  let height = 0;
  let status = ZERO;
  let bars = ZERO;
  let gestures = ZERO;
  let cutout = ZERO;
  let ime = ZERO;
  try {
    const rect = win.getWindowProperties().windowRect;
    width = rect.width;
    height = rect.height;
    const sys = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
    const nav = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
    const ges = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM_GESTURE);
    const cut = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
    const key = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_KEYBOARD);
    status = new Insets(side(sys.leftRect), depth(sys.topRect), side(sys.rightRect), 0);
    bars = new Insets(side(nav.leftRect), depth(nav.topRect), side(nav.rightRect),
      Math.max(depth(nav.bottomRect), depth(sys.bottomRect)));
    gestures = avoidInsets(ges);
    cutout = avoidInsets(cut);
    ime = avoidInsets(key);
  } catch (e) {
    hilog.warn(DOMAIN, TAG, 'window query failed: %{public}s', JSON.stringify(e));
  }
  if (width <= 0 || height <= 0) {
    return windowOfAppStorage();
  }
  return new Window(width, height, status, bars, gestures, cutout, ime);
}

/** `windowOfSize`: a window of a known size, for a canvas that is not the window. */
export function windowOfSize(widthPx: number, heightPx: number, top: number = 0,
  bottom: number = 0): Window {
  return new Window(widthPx, heightPx, new Insets(0, top, 0, 0), new Insets(0, 0, 0, bottom),
    ZERO, ZERO, ZERO);
}

/**
 * `windowOfAppStorage`: the fallback window, from the geometry EntryAbility
 * publishes. Used when the shell cannot get a window handle; the side insets,
 * the cutout and the keyboard are unknown there, so they are zero.
 */
export function windowOfAppStorage(): Window {
  let width = 0;
  let height = 0;
  let top = 0;
  let bottom = 0;
  try {
    const w = AppStorage.get<number>('winW');
    const h = AppStorage.get<number>('winH');
    const t = AppStorage.get<number>('safeTop');
    const b = AppStorage.get<number>('safeBottom');
    width = w === undefined ? 0 : w;
    height = h === undefined ? 0 : h;
    top = t === undefined ? 0 : t;
    bottom = b === undefined ? 0 : b;
  } catch (e) {
    // No AppStorage at all: keep the zeros and fall through to the reference size.
  }
  if (width <= 0 || height <= 0) {
    return windowOfSize(1080, 2160);
  }
  return windowOfSize(width, height, top, bottom);
}

/**
 * `geoNav`: `navMode()` with the gesture-bar fallback. `Nav.None` means "no
 * insets at all" upstream; HarmonyOS reports no side-gesture area, so a phone
 * with a gesture bar would land there and get the three-button branch.
 */
export function geoNav(w: Window): Nav {
  const n = navMode(w);
  if (n !== Nav.None) {
    return n;
  }
  return w.navigationBars.bottom > 0 ? Nav.Gesture : Nav.None;
}

/** `geoScale`: the Scale for a surface, with the navigation mode resolved. */
export function geoScale(w: Window, surface: Surface): Scale {
  return scale(w, geoNav(w), surface);
}
