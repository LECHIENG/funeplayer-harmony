// M18: the single cover-pixel MV engine shared by the screensaver and the
// artist page. One SaverMv instance owns the fitted camera (MvPose), exposure
// (MvExpo) and film treatment (MvFx); hosts borrow it and only one owner drives
// a frame at a time (the saver wins while it is visible).

import { SaverWords } from '../SaverWords';
import { SaverMv } from './SaverMv';

export class MvStage {
  readonly mv: SaverMv = new SaverMv();
  owner: string = '';
  private posFn: (() => number) | null = null;

  /** Borrow the shared engine for `owner`; switching owner restarts the clock. */
  activate(owner: string, now: number, pos: () => number, words: SaverWords | null): SaverMv {
    const mv = this.mv;
    mv.pos = pos;
    this.posFn = pos;
    if (words !== null) {
      mv.setWords(words);
    }
    if (this.owner !== owner) {
      this.owner = owner;
      mv.begin(now);
      if (words !== null) {
        mv.setWords(words);
      }
      mv.track(now);
    }
    return mv;
  }

  /** Whether `owner` is the one currently driving the shared engine. */
  holds(owner: string): boolean {
    return this.owner === owner && this.mv.on;
  }

  leave(owner: string): void {
    if (this.owner === owner) {
      this.mv.drop();
      this.owner = '';
    }
  }

  position(): number {
    return this.posFn === null ? -1 : this.posFn();
  }
}

/** The one shared MV stage of the app. */
export const MV_STAGE: MvStage = new MvStage();