// Ported 1:1 from kit/screens/.../settings/SettingsModel.kt (GPL-3.0-or-later).
//
// What this file is. `SettingsModel.kt` is the data half of a settings page: the
// row type, the sheet a row opens, the focus and scroll helpers, the pivot and
// pane types every rows page shares, and the model whose four overrides mark it
// as a rows page. Its class extends `RowsPage<SettingRow>` (`RowsPage.ets`),
// which carries the pivot machinery (switching / side / canSwitch /
// motionActive / haltList / switchTo / drag / release / dragX / land), the panes,
// focus, aim, lift, editing and the per-row look the settings painter reads —
// until 2026-12-12 that base was ported a second time inside this file. The
// pivot and pane types and the focus helpers moved into `RowsPage.ets` on the
// same day (ArkTS modules must not import each other) and are re-exported below.
//
// What is still missing, and why. `RowsPage` owns its list through
// `lists: List<ListTouch>` — a Compose `LazyListState` the layer scrolls and the
// model aims at. The port has no such list for a settings page yet, so
// `haltList` / `landAim` / `reset`'s dragging test are no-ops, `state()` /
// `restoreState()` are not ported (the stack never restores a settings page),
// and the aim animation's driver (`LaunchedEffect(m.aimAt)` dispatching raw
// deltas) has nowhere to dispatch to. The state machine around it — `aimTo` /
// `aimEnded` / `stopAim` / `settle` / `lift` / `drop` — is ported whole, because
// `fit` and `scale` read it.
//
// Fidelity notes.
//   * `Color` becomes an ARGB `number`, the way every other ported type in this
//     project carries one (`Menu.swatchColors`).
//   * `typealias SettingPivot = RowPivot<SettingRow>` becomes the generic class
//     itself: ArkTS has no type alias for a generic class.
//   * `SettingsModel(entry, page: SettingsId)` takes the port's `MusicPage`, the
//     id the stack keys on, and builds its `SettingsId` from `SETTINGS`.
//   * `kind` (RowsPage.kt:142) is the `kindOf()` method of the port's PageModel.
//   * `by mutableIntStateOf` / `mutableStateOf` become plain fields; the port
//     redraws from one frame callback, so there is no snapshot to notify.
//   * `lists` is empty, so every `lists.firstOrNull()` is null.

import { MenuForm } from '../../../Menu';
import { MusicPage } from '../MusicPage';
import { RowsPage } from './RowsPage';

/**
 * The types every rows page and this file both read live in `RowsPage.ets`; they
 * are re-exported here for the modules that already import them from this file
 * (`RowsLayer` / `SettingsPaint` / the EQ files / `pages/Index.ets`).
 */
export {
  AimKind, RowPivot, RowsPane, SettingLook, clampFocusToView, ensureVisible, pivotNames,
  settingRowAt, settingsLift,
} from './RowsPage';

/** `SETTINGS`: the header word a settings page prints. */
export const SETTINGS: string = 'settings';

/** `SettingsId`: the settings page's own id. */
export class SettingsId {
  readonly header: string;

  constructor(header: string) {
    this.header = header;
  }
}

/** `HeaderLook`: which pen and alpha the title of a settings-like page uses. */
export enum HeaderLook {
  Settings,
  Page,
  Default,
}

/** `SettingKind`: what a row does when it is opened. */
export enum SettingKind {
  Choice,
  Steps,
  Range,
  Toggle,
  Action,
  Draft,
  Info,
}

/** `SettingFlag`: what a row is not allowed to do. */
export enum SettingFlag {
  ReadOnly,
  Restart,
  BoardOnly,
  Confirm,
}

/** `SettingRow`: one line of a settings pivot. */
export class SettingRow {
  readonly key: string;
  readonly title: string;
  readonly value: string;
  readonly kind: SettingKind;
  readonly sub: string | null;
  readonly values: string[];
  readonly words: string[];
  readonly shows: string[];
  readonly at: number;
  readonly focus: number;
  readonly wrap: boolean;
  readonly min: number;
  readonly max: number;
  readonly step: number;
  readonly level: number;
  readonly flags: Set<SettingFlag>;
  readonly live: string | null;
  readonly swatch: number | null;
  readonly swatches: number[];
  readonly pressLook: boolean;
  readonly tall: boolean;
  readonly instant: boolean;

  constructor(key: string, title: string, value: string, kind: SettingKind = SettingKind.Info,
    sub: string | null = null, values: string[] = [], words: string[] = [], shows: string[] = [],
    at: number = -1, focus: number = 0, wrap: boolean = true, min: number = 0, max: number = 0,
    step: number = 0, level: number = 0, flags: Set<SettingFlag> = new Set<SettingFlag>(),
    live: string | null = null, swatch: number | null = null, swatches: number[] = [],
    pressLook: boolean = true, tall: boolean = false, instant: boolean = false) {
    this.key = key;
    this.title = title;
    this.value = value;
    this.kind = kind;
    this.sub = sub;
    this.values = values;
    this.words = words;
    this.shows = shows;
    this.at = at;
    this.focus = focus;
    this.wrap = wrap;
    this.min = min;
    this.max = max;
    this.step = step;
    this.level = level;
    this.flags = flags;
    this.live = live;
    this.swatch = swatch;
    this.swatches = swatches;
    this.pressLook = pressLook;
    this.tall = tall;
    this.instant = instant;
  }

  /**
   * `copy(sub = …)` (SettingsModel.kt:634): the same row with another sub-line.
   * Kotlin's generated `copy` has a default for every field; the marking is the
   * only caller, so only that one is ported.
   */
  withSub(sub: string | null): SettingRow {
    return new SettingRow(this.key, this.title, this.value, this.kind, sub, this.values,
      this.words, this.shows, this.at, this.focus, this.wrap, this.min, this.max, this.step,
      this.level, this.flags, this.live, this.swatch, this.swatches, this.pressLook, this.tall,
      this.instant);
  }

  /** `editable`: can this row be changed at all? */
  get editable(): boolean {
    if (this.flags.has(SettingFlag.ReadOnly)) {
      return false;
    }
    switch (this.kind) {
      case SettingKind.Choice:
      case SettingKind.Steps:
      case SettingKind.Toggle:
      case SettingKind.Range:
        return true;
      case SettingKind.Draft:
        return this.values.length > 0;
      default:
        return false;
    }
  }
}

/** `SettingSheet`: the menu a row opens. */
export class SettingSheet {
  readonly form: MenuForm;
  readonly title: string;
  readonly items: string[];
  readonly values: string[];
  readonly mixed: boolean[];
  readonly lead: number;
  readonly readOnly: boolean;
  readonly mixedRow: number;
  readonly focus: number;
  readonly mark: number;
  readonly wrap: boolean;
  readonly lift: boolean;
  readonly confirm: boolean;
  readonly edit: string | null;
  readonly swatches: number[];
  readonly wrapLead: boolean;
  readonly mixedTitle: boolean;

  constructor(form: MenuForm, title: string, items: string[], values: string[] = [],
    mixed: boolean[] = [], lead: number = 0, readOnly: boolean = false, mixedRow: number = -1,
    focus: number = -1, mark: number = -1, wrap: boolean = false, lift: boolean = false,
    confirm: boolean = false, edit: string | null = null, swatches: number[] = [],
    wrapLead: boolean = false, mixedTitle: boolean = false) {
    this.form = form;
    this.title = title;
    this.items = items;
    this.values = values;
    this.mixed = mixed;
    this.lead = lead;
    this.readOnly = readOnly;
    this.mixedRow = mixedRow;
    this.focus = focus;
    this.mark = mark;
    this.wrap = wrap;
    this.lift = lift;
    this.confirm = confirm;
    this.edit = edit;
    this.swatches = swatches;
    this.wrapLead = wrapLead;
    this.mixedTitle = mixedTitle;
  }
}

/** `valueSheet`: the sheet that edits a row's value; steps count backwards. */
export function valueSheet(row: SettingRow): SettingSheet {
  const steps = row.kind === SettingKind.Steps;
  const n = row.words.length;
  const at = (i: number): number => {
    return steps && i >= 0 ? n - 1 - i : i;
  };
  return new SettingSheet(MenuForm.Sheet, row.title.toLowerCase(),
    steps ? row.words.slice().reverse() : row.words, [], [], 0, false, -1, at(row.focus), at(row.at),
    row.wrap, true, false, row.key, steps ? row.swatches.slice().reverse() : row.swatches);
}

/**
 * `SettingsModel`: a settings page. `SettingsModel.kt:132-142` is the model over
 * `RowsPage<SettingRow>`; the base it stands on is `RowsPage.ets`, ported once
 * for every rows page. What is left here is what the original's `SettingsModel`
 * itself declares: the page's own id, its key, the `slack` of 1, and which rows
 * light on press and which may be edited.
 *
 * Fidelity note. The shared types (`RowPivot` / `RowsPane` / `AimKind` /
 * `SettingLook` / the focus helpers) are declared in `RowsPage.ets` and
 * re-exported above, so the import runs one way: this file imports the base and
 * its types, and nothing imports this file back. Until 2026-12-12 they lived
 * here and the two modules imported each other, which only worked while this
 * file was the one the graph entered first.
 */
export class SettingsModel extends RowsPage<SettingRow> {
  /** `id`: the settings page's own id. */
  readonly id: SettingsId;
  /** 列表超滚位移（px），设置页按 -over 平移行实现回弹。 */
  over: number = 0;

  constructor(entry: number, page: MusicPage) {
    super(entry, page);
    this.id = new SettingsId(SETTINGS);
  }

  /** `keyOf` (SettingsModel.kt:137). */
  keyOf(r: SettingRow): string {
    return r.key;
  }

  /** `slack` (SettingsModel.kt:135): the base answers 0, a settings page 1. */
  slack(): number {
    return 1;
  }

  /** `pressLook` (SettingsModel.kt:139). */
  pressLook(r: SettingRow): boolean {
    return r.pressLook;
  }

  /** `writable` (SettingsModel.kt:141). */
  writable(r: SettingRow): boolean {
    return !r.flags.has(SettingFlag.ReadOnly);
  }
}
