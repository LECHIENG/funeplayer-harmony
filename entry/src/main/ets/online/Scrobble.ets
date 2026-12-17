import { fileIo } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { http } from '@kit.NetworkKit';
import { ScrobbleService, ScrobbleView } from '../kit/api/Library';
import { OnlineHttp } from './Http';

interface SavedAccounts {
  listenBrainz: boolean;
  token: string;
  user: string;
  queue: ListenRecord[];
}

interface ListenRecord {
  trackId: number;
  title: string;
  artist: string;
  album: string;
  durationMs: number;
  listenedAt: number;
}

/** ListenBrainz token management and threshold-based play scrobbling. */
export class OnlineScrobbler {
  private static readonly LB: string = 'https://api.listenbrainz.org';
  private readonly path: string;
  private readonly temp: string;
  private readonly http: OnlineHttp;
  private data: SavedAccounts = { listenBrainz: false, token: '', user: '', queue: [] };
  private activeTrack: number = -1;
  private startS: number = 0;
  private playedMs: number = 0;
  private lastPosition: number = 0;
  private sent: boolean = false;
  private lastFlushAt: number = 0;

  constructor(ctx: common.Context, http: OnlineHttp) {
    this.path = `${ctx.filesDir}/scrobble.json`;
    this.temp = `${ctx.filesDir}/scrobble.json.tmp`;
    this.http = http;
    this.read();
  }

  view(): ScrobbleView {
    return new ScrobbleView(false, '', this.data.listenBrainz, this.data.user, this.data.queue.length,
      'app key unavailable', '', false, false);
  }

  async listenBrainzToken(token: string): Promise<boolean> {
    const clean = token.trim();
    if (clean.length < 8) {
      return false;
    }
    const headers = new Map<string, string>();
    headers.set('Authorization', `Token ${clean}`);
    const r = await this.http.get(`${OnlineScrobbler.LB}/1/validate-token`, headers);
    if (r.code !== 200) {
      throw new Error(`ListenBrainz token check HTTP ${r.code}`);
    }
    const j = JSON.parse(r.text) as Record<string, Object>;
    if (j['valid'] !== true) {
      return false;
    }
    this.data.token = clean;
    this.data.user = String(j['user_name'] ?? '');
    this.save();
    void this.flush();
    return true;
  }

  enable(service: ScrobbleService, on: boolean): void {
    if (service === ScrobbleService.ListenBrainz) {
      this.data.listenBrainz = on;
      this.save();
      if (on) {
        void this.flush();
      }
    }
  }

  signOut(service: ScrobbleService): void {
    if (service === ScrobbleService.ListenBrainz) {
      this.data.listenBrainz = false;
      this.data.token = '';
      this.data.user = '';
      this.data.queue = [];
      this.save();
    }
  }

  observe(trackId: number | null, title: string, artist: string, album: string,
    durationMs: number, positionMs: number, playing: boolean): void {
    if (trackId === null || title.length === 0 || artist.length === 0) {
      this.activeTrack = -1;
      return;
    }
    if (trackId !== this.activeTrack) {
      this.activeTrack = trackId;
      this.startS = Math.floor(Date.now() / 1000);
      this.playedMs = 0;
      this.lastPosition = Math.max(0, positionMs);
      this.sent = false;
      if (playing) {
        void this.submitNowPlaying(title, artist, album, durationMs).catch((e: Error): void => {
          // A now-playing request is best-effort; it must never interrupt playback.
        });
      }
      return;
    }
    if (playing) {
      const delta = positionMs - this.lastPosition;
      if (delta > 0 && delta <= 1500) {
        this.playedMs += delta;
      }
      const required = durationMs > 0 ? Math.min(durationMs / 2, 240000) : 240000;
      if (!this.sent && this.playedMs >= required) {
        this.sent = true;
        const listen: ListenRecord = { trackId, title, artist, album, durationMs,
          listenedAt: this.startS };
        this.data.queue.push(listen);
        this.save();
        void this.flush();
      }
    }
    this.lastPosition = Math.max(0, positionMs);
  }

  private async submitNowPlaying(title: string, artist: string, album: string,
    durationMs: number): Promise<void> {
    if (!this.data.listenBrainz || this.data.token.length === 0) {
      return;
    }
    const body = `{"listen_type":"playing_now","payload":[${this.payload(title, artist, album, durationMs, 0, false)}]}`;
    const code = await this.send(body);
    if (code !== 200) {
      // Playing-now is advisory; a finished listen remains eligible for submit.
    }
  }

  private async flush(): Promise<void> {
    if (!this.data.listenBrainz || this.data.token.length === 0 || this.data.queue.length === 0
      || Date.now() - this.lastFlushAt < 3000) {
      return;
    }
    this.lastFlushAt = Date.now();
    while (this.data.queue.length > 0) {
      const item = this.data.queue[0];
      const body = `{"listen_type":"single","payload":[${this.payload(item.title, item.artist,
        item.album, item.durationMs, item.listenedAt, true)}]}`;
      try {
        const code = await this.send(body);
        if (code === 200) {
          this.data.queue.shift();
          this.save();
          continue;
        }
        if (code === 401 || (code >= 400 && code < 500)) {
          break;
        }
      } catch (e) {
        break;
      }
      break;
    }
  }

  private async send(body: string): Promise<number> {
    const headers = new Map<string, string>();
    headers.set('Authorization', `Token ${this.data.token}`);
    headers.set('Content-Type', 'application/json');
    const r = await this.http.request(`${OnlineScrobbler.LB}/1/submit-listens`,
      // `request` accepts a string body verbatim as UTF-8.
      http.RequestMethod.POST, headers, body);
    return r.code;
  }

  private payload(title: string, artist: string, album: string, durationMs: number,
    listenedAt: number, includeTime: boolean): string {
    const time = includeTime ? `"listened_at":${listenedAt},` : '';
    const release = album.length > 0 ? `,"release_name":${JSON.stringify(album)}` : '';
    const duration = durationMs > 0 ? `,"duration_ms":${Math.floor(durationMs)}` : '';
    return `{${time}"track_metadata":{"artist_name":${JSON.stringify(artist)},`
      + `"track_name":${JSON.stringify(title)}${release},"additional_info":{"media_player":"FunePlayer HarmonyOS",`
      + `"submission_client":"FunePlayer","submission_client_version":"1.0"${duration}}}}`;
  }

  private read(): void {
    try {
      if (fileIo.accessSync(this.path)) {
        const loaded = JSON.parse(fileIo.readTextSync(this.path)) as SavedAccounts;
        this.data = { listenBrainz: loaded.listenBrainz === true,
          token: loaded.token ?? '', user: loaded.user ?? '', queue: loaded.queue ?? [] };
      }
    } catch (e) {
      this.data = { listenBrainz: false, token: '', user: '', queue: [] };
    }
  }

  private save(): void {
    try {
      const f = fileIo.openSync(this.temp, fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, JSON.stringify(this.data));
        fileIo.fsyncSync(f.fd);
      } finally {
        fileIo.closeSync(f);
      }
      fileIo.renameSync(this.temp, this.path);
    } catch (e) {
      // Keep the in-memory settings usable if storage is unavailable.
    }
  }
}
