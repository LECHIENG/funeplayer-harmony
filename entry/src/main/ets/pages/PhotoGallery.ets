import { display, router } from '@kit.ArkUI';
import { abilityAccessCtrl, common, Permissions, Want } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { dataSharePredicates } from '@kit.ArkData';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { geoScale, windowOfSize } from '../kit/Geo';
import { Surface, textPx } from '../kit/Fonts';
import { Tok } from '../gen/Tok';

const DOMAIN: number = 0x0F0E;
const TAG: string = 'FuneGallery';
const MAX_THUMBS: number = 480;
const THUMB_JOBS: number = 4;

function numOf(a: photoAccessHelper.PhotoAsset, key: string): number {
  try {
    const n: number = parseFloat(String(a.get(key)));
    return Number.isFinite(n) ? n : 0;
  } catch (e) {
    return 0;
  }
}

/** ASPECT_RATIO may be a number or a "w:h" string; parse both. */
function ratioOf(a: photoAccessHelper.PhotoAsset, key: string): number {
  try {
    const s: string = String(a.get(key)).trim();
    const parts: string[] = s.split(':');
    if (parts.length === 2) {
      const p: number = parseFloat(parts[0]);
      const q: number = parseFloat(parts[1]);
      return (p > 0 && q > 0) ? p / q : 0;
    }
    const n: number = parseFloat(s);
    return Number.isFinite(n) && n > 0 ? n : 0;
  } catch (e) {
    return 0;
  }
}

/** Displayed pixel size: media library reports raw WIDTH/HEIGHT, swapped when rotated 90/270. */
function displayDims(a: photoAccessHelper.PhotoAsset): number[] {
  const w: number = numOf(a, photoAccessHelper.PhotoKeys.WIDTH);
  const h: number = numOf(a, photoAccessHelper.PhotoKeys.HEIGHT);
  const o: number = numOf(a, photoAccessHelper.PhotoKeys.ORIENTATION);
  if (w <= 0 || h <= 0) {
    return [0, 0];
  }
  if (Math.floor(Math.abs(o) / 90) % 2 === 1) {
    return [h, w];
  }
  return [w, h];
}

function fmtDuration(ms: number): string {
  let s: number = Math.max(0, Math.floor(ms / 1000));
  const m: number = Math.floor(s / 60);
  s = s % 60;
  return `${m}:${s < 10 ? '0' : ''}${s}`;
}

/** One image or video asset in the gallery. */
@Observed
class MediaItem {
  readonly uri: string;
  readonly name: string;
  readonly isVideo: boolean;
  readonly durationMs: number;
  aspect: number;
  readonly takenMs: number;
  readonly asset: photoAccessHelper.PhotoAsset;
  thumb: image.PixelMap | null = null;
  thumbBusy: boolean = false;
  selected: boolean = false;

  constructor(uri: string, name: string, isVideo: boolean, durationMs: number, aspect: number,
    takenMs: number, asset: photoAccessHelper.PhotoAsset) {
    this.uri = uri;
    this.name = name;
    this.isVideo = isVideo;
    this.durationMs = durationMs;
    this.aspect = aspect;
    this.takenMs = takenMs;
    this.asset = asset;
  }
}

/** A source folder (Camera, Screenshots, WeChat, Download...). */
@Observed
class FolderItem {
  readonly name: string;
  readonly lpath: string;
  readonly photoCount: number;
  readonly videoCount: number;
  readonly count: number;
  readonly coverUri: string;
  readonly album: photoAccessHelper.Album | null;
  items: MediaItem[] = [];
  loaded: boolean = false;
  loading: boolean = false;
  /** 相册封面：按首张照片/视频真实宽高比解码的缩略图（ImageFit.Cover 裁进方框）。 */
  cover: image.PixelMap | null = null;
  coverBusy: boolean = false;

  constructor(name: string, lpath: string, photoCount: number, videoCount: number, count: number,
    coverUri: string, album: photoAccessHelper.Album | null) {
    this.name = name;
    this.lpath = lpath;
    this.photoCount = photoCount;
    this.videoCount = videoCount;
    this.count = count;
    this.coverUri = coverUri;
    this.album = album;
  }
}

class MediaSource implements IDataSource {
  private items: MediaItem[] = [];
  private listeners: DataChangeListener[] = [];

  totalCount(): number {
    return this.items.length;
  }

  getData(index: number): MediaItem {
    return this.items[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const pos = this.listeners.indexOf(listener);
    if (pos >= 0) {
      this.listeners.splice(pos, 1);
    }
  }

  setAll(list: MediaItem[]): void {
    this.items = list;
    for (let i = 0; i < this.listeners.length; i++) {
      this.listeners[i].onDataReloaded();
    }
  }

  at(index: number): MediaItem | null {
    if (index < 0 || index >= this.items.length) {
      return null;
    }
    return this.items[index];
  }
}

// ------------------------------------------------------------------ thumbs
// Small bounded thumbnail queue: visible cells ask for a thumbnail, at most
// THUMB_JOBS decode at once, recent results stay in an LRU-ish cache.
const thumbCache: Map<string, image.PixelMap> = new Map();
const thumbKeys: string[] = [];
const thumbQueue: Array<() => void> = [];
let thumbRunning: number = 0;

function pumpThumbs(): void {
  while (thumbRunning < THUMB_JOBS && thumbQueue.length > 0) {
    const job: (() => void) | undefined = thumbQueue.shift();
    if (job !== undefined) {
      thumbRunning++;
      job();
    }
  }
}

function thumbDone(key: string | null, pm: image.PixelMap | null, resolve: (v: image.PixelMap | null) => void): void {
  if (key !== null && pm !== null) {
    if (thumbCache.size >= MAX_THUMBS) {
      const old: string | undefined = thumbKeys.shift();
      if (old !== undefined) {
        thumbCache.delete(old);
      }
    }
    thumbCache.set(key, pm);
    thumbKeys.push(key);
  }
  thumbRunning = Math.max(0, thumbRunning - 1);
  resolve(pm);
  pumpThumbs();
}

/** 从任意 PhotoAsset（照片或视频）取缩略图；视频也走同一个 getThumbnail。 */
function loadAssetThumb(asset: photoAccessHelper.PhotoAsset, key: string, w: number,
  h: number): Promise<image.PixelMap | null> {
  const hit: image.PixelMap | undefined = thumbCache.get(key);
  if (hit !== undefined) {
    return Promise.resolve(hit);
  }
  return new Promise<image.PixelMap | null>((resolve: (v: image.PixelMap | null) => void): void => {
    const run = (): void => {
      const size: image.Size = { width: Math.max(1, Math.round(w)), height: Math.max(1, Math.round(h)) };
      asset.getThumbnail(size).then((pm: image.PixelMap): void => {
        thumbDone(key, pm, resolve);
      }).catch((e: Error): void => {
        hilog.warn(DOMAIN, TAG, 'thumb failed: %{public}s', e.message);
        thumbDone(null, null, resolve);
      });
    };
    thumbQueue.push(run);
    pumpThumbs();
  });
}

function loadThumb(item: MediaItem, w: number, h: number): Promise<image.PixelMap | null> {
  return loadAssetThumb(item.asset, `${item.uri}@${w}x${h}`, w, h);
}

@Component
struct MediaCell {
  @ObjectLink item: MediaItem;
  cellW: number = 360;
  selecting: boolean = false;
  onTap: () => void = (): void => {};
  onLongPress: () => void = (): void => {};
  private alive: boolean = true;

  aboutToAppear(): void {
    this.alive = true;
    if (this.item.thumb !== null || this.item.thumbBusy) {
      return;
    }
    this.item.thumbBusy = true;
    const tw: number = Math.min(720, Math.max(144, Math.round(this.cellW * 1.25)));
    // aspect = 宽/高（与格子 aspectRatio 同向），缩略图高度 = 宽 / aspect。
    // 这里原来写成 tw * aspect，横竖图都会把请求盒子的宽高比要反，系统按盒子
    // 裁切/缩略后预览就“只显示中间一条、比例被压”。
    const th: number = Math.min(1440, Math.max(144, Math.round(tw / this.item.aspect)));
    loadThumb(this.item, tw, th).then((pm: image.PixelMap | null): void => {
      this.item.thumbBusy = false;
      if (pm !== null && this.alive) {
        // 以系统真正返回的缩略图像素尺寸校正宽高比，元数据缺失/旋转异常时
        // 格子形状仍与画面一致（ImageFit.Contain 保证整图不裁不拉伸）。
        try {
          const info: image.ImageInfo = pm.getImageInfoSync();
          const iw: number = info.size.width;
          const ih: number = info.size.height;
          if (iw > 0 && ih > 0) {
            const real: number = Math.max(0.2, Math.min(5, iw / ih));
            if (Math.abs(real - this.item.aspect) > 0.04) {
              this.item.aspect = real;
            }
          }
        } catch (e) {
          // keep metadata aspect
        }
        this.item.thumb = pm;
      }
    });
  }

  aboutToDisappear(): void {
    this.alive = false;
  }

  build() {
    Stack({ alignContent: Alignment.BottomEnd }) {
      if (this.item.thumb !== null) {
        Image(this.item.thumb)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.Low)
      } else if (!this.item.isVideo) {
        Image(this.item.uri)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.Low)
      } else {
        Column() {
          Text('▶')
            .fontColor('#777777')
            .fontSize(26)
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
      }
      if (this.item.isVideo) {
        Text(fmtDuration(this.item.durationMs))
          .fontColor('#FFFFFF')
          .fontSize(11)
          .fontWeight(FontWeight.Medium)
          .backgroundColor('#99000000')
          .borderRadius(4)
          .padding({ left: 5, right: 5, top: 2, bottom: 2 })
          .margin({ right: 6, bottom: 6 })
      }
      if (this.selecting || this.item.selected) {
        Stack({ alignContent: Alignment.TopEnd }) {
          Stack({ alignContent: Alignment.Center }) {
            if (this.item.selected) {
              Text('✓')
                .fontColor('#000000')
                .fontSize(14)
                .fontWeight(FontWeight.Bold)
            }
          }
          .width(22)
          .height(22)
          .borderRadius(11)
          .backgroundColor(this.item.selected ? '#FFFFFF' : '#55000000')
          .border({ width: 1.5, color: '#FFFFFF' })
          .margin({ right: 6, top: 6 })
        }
        .width('100%')
        .height('100%')
        .hitTestBehavior(HitTestMode.None)
      }
    }
    .width('100%')
    .aspectRatio(this.item.aspect)
    .backgroundColor('#141414')
    .border({ width: this.item.selected ? 2 : 0, color: '#FFFFFF' })
    .clip(true)
    .onClick(() => {
      this.onTap();
    })
    .gesture(LongPressGesture({ repeat: false }).onAction(() => {
      this.onLongPress();
    }))
  }
}

/** 一个相册文件夹格子的封面与文案（封面走 getThumbnail，照片/视频都能出图）。 */
@Component
struct FolderCell {
  @ObjectLink f: FolderItem;
  meta: string = '';
  ensureCover: (f: FolderItem) => void = (): void => {};
  onOpen: () => void = (): void => {};

  aboutToAppear(): void {
    this.ensureCover(this.f);
  }

  build() {
    Column() {
      Stack({ alignContent: Alignment.Center }) {
        if (this.f.cover !== null) {
          // 缩略图按原图宽高比解码，再用 Cover 裁进正方形格子：只显示局部，不拉伸。
          Image(this.f.cover)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .interpolation(ImageInterpolation.Low)
        } else {
          Text(this.f.name.length > 0 ? this.f.name.charAt(0) : '#')
            .fontColor('#666666')
            .fontSize(34)
            .fontWeight(FontWeight.Lighter)
        }
      }
      .width('100%')
      .aspectRatio(1)
      .backgroundColor('#141414')
      .clip(true)

      Text(this.f.name)
        .fontColor('#FFFFFF')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .margin({ top: 7 })
        .width('100%')
      Text(this.meta)
        .fontColor('#888888')
        .fontSize(11)
        .maxLines(1)
        .margin({ top: 2 })
        .width('100%')
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    .onClick(() => {
      this.onOpen();
    })
  }
}

/** 供 Index 转发系统返回键：先关查看器/文件夹，再决定是否退出相册页。 */
export class GalleryPanelCtrl {
  onSystemBack: () => boolean = (): boolean => false;
  /** 应用回到前台时（Index.onPageShow）通知相册重新对账系统图库。 */
  onResume: () => void = (): void => {};
  /** Canvas 顶栏相册标题的点击框（px：[x0,y0,x1,y1]），点它等同返回。 */
  titleRect: () => number[] = (): number[] => [];
  /** 顶栏巨幅标题按下/抬起：Index 用它让 Canvas 上的标题染上选中态白色。 */
  onTitlePress: (down: boolean) => void = (): void => {};
}

@Component
export struct GalleryPanel {
  ctrl: GalleryPanelCtrl = new GalleryPanelCtrl();
  onBack: () => void = (): void => {};
  @State status: string = 'loading';
  @State zh: boolean = false;
  @State folders: FolderItem[] = [];
  @State folderIndex: number = -1;
  @State gridStatus: string = 'folders';
  @State folderCount: number = 0;
  @State viewerIndex: number = -1;
  @State selecting: boolean = false;
  @State selectedCount: number = 0;
  @State infoOpen: boolean = false;
  /** 当前文件夹里的文件数（根页面的相册数量另用 folderCount）。 */
  @State itemCount: number = 0;
  /** 顶栏巨幅「相册」标题的点击框（vp：x/y/w/h），来自 Canvas picturesChrome。 */
  @State titleHit: number[] = [];
  @StorageProp('safeTop') safeTopPx: number = 0;
  @StorageProp('safeBottom') safeBottomPx: number = 0;
  /** 与 App 设置里的手势返回一致：从屏幕左右边缘滑入即返回。 */
  swipeBack: boolean = true;

  private source: MediaSource = new MediaSource();
  private screenW: number = 360;
  private screenH: number = 780;
  private density: number = 3;
  private cellWpx: number = 360;
  private headerFont: number = 225;
  private headerX: number = -33;
  private headerTop: number = -115;
  private headerH: number = 105;
  private subX: number = 33;
  private subY: number = 78;
  private subFontVp: number = 12;
  private gridTopVp: number = 12;
  private edgeSide: number = 0;
  private edgeX: number = 0;
  private edgeY: number = 0;
  private openToken: number = 0;
  private deleting: boolean = false;

  aboutToAppear(): void {
    this.zh = this.readZh();
    try {
      const d = display.getDefaultDisplaySync();
      this.density = Math.max(1, d.densityPixels);
      this.screenW = d.width / this.density;
      this.screenH = d.height / this.density;
      const unit: number = this.screenW / 240;
      this.headerFont = 150 * unit;
      this.headerX = -22 * unit;
      this.headerTop = 52 * unit - this.headerFont * 0.86;
      this.headerH = 70 * unit;
      this.cellWpx = Math.ceil(d.width / 3);
      // 副标题（相册数/文件数）：位置、字号、透明度都取画布列表页同一套 token
      // （listLines 的 hubEdge / page_countBaseline / type_listCount）。
      const ps = geoScale(windowOfSize(d.width, d.height), Surface.Page);
      const fpx: number = textPx(Tok.type_listCount_size, ps.ppu, ps.board.minTextPx);
      this.subFontVp = fpx / this.density;
      this.subX = (Tok.hubEdge * ps.ppu) / this.density;
      this.subY = (ps.board.page_countBaseline * ps.ppu - fpx * 0.99) / this.density;
      // 网格从副标题下方开始，避免封面压住数量行
      this.gridTopVp = Math.max(10, this.subY + this.subFontVp * 1.25 + 10 - this.headerH);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'display info failed: %{public}s', (e as Error).message);
    }
    this.ctrl.onSystemBack = (): boolean => this.handleSystemBack();
    this.ctrl.onResume = (): void => {
      this.refreshFromSystem();
    };
    this.readTitleHit();
    this.init();
  }

  private readTitleHit(): void {
    try {
      const r: number[] = this.ctrl.titleRect();
      if (r.length === 4 && r[2] > r[0] && r[3] > r[1]) {
        const x0: number = Math.max(0, r[0] / this.density);
        const y0: number = Math.max(0, r[1] / this.density);
        const x1: number = Math.min(this.screenW, r[2] / this.density);
        const y1: number = Math.min(this.screenH, r[3] / this.density);
        if (x1 > x0 && y1 > y0) {
          this.titleHit = [x0, y0, x1 - x0, y1 - y0];
          return;
        }
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'title rect failed: %{public}s', (e as Error).message);
    }
  }

  private handleSystemBack(): boolean {
    if (this.infoOpen) {
      this.infoOpen = false;
      return true;
    }
    if (this.viewerIndex >= 0) {
      this.viewerIndex = -1;
      return true;
    }
    if (this.selecting) {
      this.exitSelect();
      return true;
    }
    if (this.folderIndex >= 0) {
      this.folderIndex = -1;
      this.gridStatus = 'folders';
      this.source.setAll([]);
      return true;
    }
    return false;
  }

  private goBack(): void {
    if (this.handleSystemBack()) {
      return;
    }
    this.onBack();
  }

  private safeTopVp(): number {
    return this.safeTopPx / Math.max(1, this.density);
  }

  private safeBottomVp(): number {
    return this.safeBottomPx / Math.max(1, this.density);
  }

  /**
   * 相册内容层由 ArkUI 组件盖在画布上，画布的边缘返回手势收不到触摸，
   * 这里补一套同样的左右边缘滑入返回：查看器→网格→文件夹→主菜单逐级退。
   */
  private onPanelTouch(e: TouchEvent): void {
    if (e.touches.length === 0) {
      return;
    }
    const t: TouchObject = e.touches[0];
    if (e.type === TouchType.Down) {
      this.edgeSide = 0;
      if (!this.swipeBack) {
        return;
      }
      const band: number = 24;
      if (t.x <= band) {
        this.edgeSide = 1;
      } else if (t.x >= this.screenW - band) {
        this.edgeSide = 2;
      }
      this.edgeX = t.x;
      this.edgeY = t.y;
      return;
    }
    if (this.edgeSide === 0) {
      return;
    }
    const dx: number = t.x - this.edgeX;
    const dy: number = t.y - this.edgeY;
    if (e.type === TouchType.Move) {
      if (Math.abs(dy) > Math.abs(dx) * 1.2 + 10) {
        this.edgeSide = 0;
      }
      return;
    }
    const side: number = this.edgeSide;
    this.edgeSide = 0;
    if (e.type !== TouchType.Up) {
      return;
    }
    const along: number = side === 1 ? dx : -dx;
    if (along >= 56 && along > Math.abs(dy) * 1.2) {
      this.goBack();
    }
  }

  private readZh(): boolean {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const path = `${ctx.filesDir}/prefs`;
      if (fileIo.accessSync(path)) {
        const text = fileIo.readTextSync(path);
        return text.indexOf('language=zh') >= 0;
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'read prefs failed: %{public}s', (e as Error).message);
    }
    return false;
  }

  private async init(): Promise<void> {
    // READ_IMAGEVIDEO 是受限 ACL 权限，需签名 Profile 内含该权限并在运行时向用户申请。
    await this.requestPhotoAccess();
    await this.loadFolders();
  }

  private async requestPhotoAccess(): Promise<void> {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const at = abilityAccessCtrl.createAtManager();
      // 读取 + 删除都走系统媒体库受限权限（签名 Profile 的 ACL 需同时包含两项）。
      const perms: Array<Permissions> = ['ohos.permission.READ_IMAGEVIDEO', 'ohos.permission.WRITE_IMAGEVIDEO'];
      const res = await at.requestPermissionsFromUser(ctx, perms);
      hilog.info(DOMAIN, TAG, 'photo permission authResults: %{public}s', JSON.stringify(res.authResults));
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'request photo permission failed: %{public}s', (e as Error).message);
    }
  }

  private fetchOptions(): photoAccessHelper.FetchOptions {
    return {
      fetchColumns: [
        photoAccessHelper.PhotoKeys.URI,
        photoAccessHelper.PhotoKeys.DISPLAY_NAME,
        photoAccessHelper.PhotoKeys.PHOTO_TYPE,
        photoAccessHelper.PhotoKeys.DURATION,
        photoAccessHelper.PhotoKeys.WIDTH,
        photoAccessHelper.PhotoKeys.HEIGHT,
        photoAccessHelper.PhotoKeys.ORIENTATION,
        photoAccessHelper.PhotoKeys.DATE_TAKEN_MS,
        photoAccessHelper.PhotoKeys.ASPECT_RATIO,
      ],
      predicates: new dataSharePredicates.DataSharePredicates(),
    };
  }

  private aspectOf(asset: photoAccessHelper.PhotoAsset): number {
    const dims: number[] = displayDims(asset);
    const dw: number = dims[0];
    const dh: number = dims[1];
    // 鸿蒙媒体库返回的 WIDTH/HEIGHT 是原始像素尺寸，竖拍照片多带 90/270 旋转，
    // 必须先按 ORIENTATION 把宽高换过来（官方 FAQ：不换就会横竖颠倒）。
    let aspect: number = (dw > 0 && dh > 0) ? dw / dh : 0;
    if (aspect <= 0) {
      aspect = ratioOf(asset, photoAccessHelper.PhotoKeys.ASPECT_RATIO);
    }
    if (!Number.isFinite(aspect) || aspect <= 0) {
      aspect = 1;
    }
    return Math.max(0.2, Math.min(5, aspect));
  }

  private makeItem(asset: photoAccessHelper.PhotoAsset): MediaItem {
    const aspect: number = this.aspectOf(asset);
    const isVideo: boolean = asset.photoType === photoAccessHelper.PhotoType.VIDEO;
    return new MediaItem(asset.uri, asset.displayName, isVideo,
      numOf(asset, photoAccessHelper.PhotoKeys.DURATION), aspect,
      numOf(asset, photoAccessHelper.PhotoKeys.DATE_TAKEN_MS), asset);
  }

  /** 懒加载文件夹封面：取该相册第一条资产（照片或视频），按真实宽高比解码缩略图。 */
  private ensureCover(f: FolderItem): void {
    if (f.cover !== null || f.coverBusy) {
      return;
    }
    f.coverBusy = true;
    this.fetchFolderCover(f).then((pm: image.PixelMap | null): void => {
      f.coverBusy = false;
      if (pm !== null) {
        f.cover = pm;
      }
    }).catch((e: Error): void => {
      f.coverBusy = false;
      hilog.warn(DOMAIN, TAG, 'folder cover failed %{public}s: %{public}s', f.name, e.message);
    });
  }

  private async fetchFolderCover(f: FolderItem): Promise<image.PixelMap | null> {
    let res: photoAccessHelper.FetchResult<photoAccessHelper.PhotoAsset> | null = null;
    try {
      const opt: photoAccessHelper.FetchOptions = this.fetchOptions();
      if (f.album !== null) {
        res = await f.album.getAssets(opt);
      } else {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const helper = photoAccessHelper.getPhotoAccessHelper(ctx);
        res = await helper.getAssets(opt);
      }
      const first: photoAccessHelper.PhotoAsset | undefined = await res.getFirstObject();
      if (first === undefined || first === null) {
        return null;
      }
      const aspect: number = this.aspectOf(first);
      // 请求宽度足够 2 列网格（1272px 屏每格约 600px）；高度按真实宽高比算，
      // 不让系统把竖图/横图压成正方缩略图，方形格子交给 ImageFit.Cover 裁局部。
      const tw: number = 640;
      const th: number = Math.max(120, Math.min(1800, Math.round(tw / aspect)));
      return await loadAssetThumb(first, `cover:${first.uri}@${tw}x${th}`, tw, th);
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'fetch cover failed %{public}s: %{public}s', f.name, (e as Error).message);
      return null;
    } finally {
      if (res !== null) {
        res.close();
      }
    }
  }

  private async loadFolders(): Promise<void> {
    let res: photoAccessHelper.FetchResult<photoAccessHelper.Album> | null = null;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const helper = photoAccessHelper.getPhotoAccessHelper(ctx);
      const opt: photoAccessHelper.FetchOptions = {
        fetchColumns: ['album_name', 'lpath', 'change_time'],
        predicates: new dataSharePredicates.DataSharePredicates(),
      };
      res = await helper.getAlbums(photoAccessHelper.AlbumType.SOURCE,
        photoAccessHelper.AlbumSubtype.SOURCE_GENERIC, opt);
      const albums = await res.getAllObjects();
      const out: FolderItem[] = [];
      let total: number = 0;
      for (let i = 0; i < albums.length; i++) {
        const a: photoAccessHelper.Album = albums[i];
        const name: string = a.albumName;
        const count: number = a.count ?? 0;
        if (count <= 0 || name.length === 0 || name.startsWith('.')) {
          continue;
        }
        const pc: number = a.imageCount ?? 0;
        const vc: number = a.videoCount ?? 0;
        out.push(new FolderItem(name, a.lpath ?? '', pc, vc, count, a.coverUri ?? '', a));
        total += count;
      }
      if (out.length > 0) {
        this.folders = out;
        this.folderCount = out.length;
        this.status = 'ready';
        hilog.info(DOMAIN, TAG, 'folders loaded: %{public}d total=%{public}d', out.length, total);
        return;
      }
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'load source albums failed: %{public}s', (e as Error).message);
    } finally {
      if (res !== null) {
        res.close();
      }
    }
    // 系统没有来源相册（或接口不可用）：退化成“全部媒体”单个文件夹。
    const all: FolderItem = new FolderItem(this.zh ? '全部媒体' : 'All media', '', 0, 0, 0, '', null);
    this.folders = [all];
    this.folderCount = 1;
    this.status = 'ready';
  }

  private async loadFolder(f: FolderItem): Promise<MediaItem[]> {
    let res: photoAccessHelper.FetchResult<photoAccessHelper.PhotoAsset> | null = null;
    try {
      const opt: photoAccessHelper.FetchOptions = this.fetchOptions();
      if (f.album !== null) {
        res = await f.album.getAssets(opt);
      } else {
        const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
        const helper = photoAccessHelper.getPhotoAccessHelper(ctx);
        res = await helper.getAssets(opt);
      }
      const assets = await res.getAllObjects();
      const out: MediaItem[] = [];
      for (let i = 0; i < assets.length; i++) {
        out.push(this.makeItem(assets[i]));
      }
      return out;
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'load folder failed: %{public}s', (e as Error).message);
      return [];
    } finally {
      if (res !== null) {
        res.close();
      }
    }
  }

  private openFolder(i: number): void {
    if (i < 0 || i >= this.folders.length) {
      return;
    }
    this.viewerIndex = -1;
    this.infoOpen = false;
    this.selecting = false;
    this.selectedCount = 0;
    this.folderIndex = i;
    const f: FolderItem = this.folders[i];
    // 每次进入文件夹都重新查一遍系统媒体库：系统相册里删掉/新增的照片
    // 不能靠旧缓存，进文件夹就要是对账后的结果。
    this.gridStatus = 'loading';
    this.itemCount = f.count;
    if (f.loading) {
      return;
    }
    f.loading = true;
    const token: number = ++this.openToken;
    this.loadFolder(f).then((items: MediaItem[]): void => {
      f.loading = false;
      f.loaded = true;
      f.items = items;
      if (this.folderIndex === i && this.openToken === token) {
        this.source.setAll(items);
        this.gridStatus = items.length > 0 ? 'ready' : 'empty';
        this.itemCount = items.length;
      }
      hilog.info(DOMAIN, TAG, 'folder %{public}s loaded: %{public}d', f.name, items.length);
    });
  }

  /** 回到前台/相册重新可见时，与系统图库对账：相册列表和当前文件夹都重读。 */
  private async refreshFromSystem(): Promise<void> {
    if (this.deleting) {
      return;
    }
    const fi: number = this.folderIndex;
    const oldFolder: FolderItem | null = (fi >= 0 && fi < this.folders.length) ? this.folders[fi] : null;
    const oldViewer: number = this.viewerIndex;
    const wasSelecting: boolean = this.selecting;
    await this.loadFolders();
    if (oldFolder === null) {
      return;
    }
    let idx: number = -1;
    for (let i = 0; i < this.folders.length; i++) {
      if (this.folders[i].lpath === oldFolder.lpath && this.folders[i].name === oldFolder.name) {
        idx = i;
        break;
      }
    }
    if (idx < 0) {
      this.folderIndex = -1;
      this.gridStatus = 'folders';
      this.source.setAll([]);
      this.itemCount = 0;
      this.viewerIndex = -1;
      this.selecting = false;
      this.selectedCount = 0;
      return;
    }
    const f: FolderItem = this.folders[idx];
    this.folderIndex = idx;
    this.gridStatus = 'loading';
    this.itemCount = f.count;
    const token: number = ++this.openToken;
    const items: MediaItem[] = await this.loadFolder(f);
    f.loading = false;
    f.loaded = true;
    f.items = items;
    if (this.folderIndex !== idx || this.openToken !== token) {
      return;
    }
    this.source.setAll(items);
    this.gridStatus = items.length > 0 ? 'ready' : 'empty';
    this.itemCount = items.length;
    this.selecting = false;
    this.selectedCount = 0;
    if (oldViewer >= 0) {
      this.viewerIndex = items.length > 0 ? Math.min(oldViewer, items.length - 1) : -1;
    } else if (wasSelecting) {
      this.viewerIndex = -1;
    }
    hilog.info(DOMAIN, TAG, 'refresh %{public}s: %{public}d files', f.name, items.length);
  }

  private removeFromSource(doomed: Set<string>, oldViewer: number, oldViewerUri: string): void {
    const total: number = this.source.totalCount();
    const remain: MediaItem[] = [];
    let sameViewer: number = -1;
    let oldViewerGone: boolean = false;
    for (let i = 0; i < total; i++) {
      const it: MediaItem | null = this.source.at(i);
      if (it === null) {
        continue;
      }
      if (doomed.has(it.uri)) {
        if (i === oldViewer) {
          oldViewerGone = true;
        }
        continue;
      }
      if (it.uri === oldViewerUri) {
        sameViewer = remain.length;
      }
      remain.push(it);
    }
    this.source.setAll(remain);
    this.gridStatus = remain.length > 0 ? 'ready' : 'empty';
    this.itemCount = remain.length;
    this.selecting = false;
    this.selectedCount = 0;
    if (oldViewer >= 0) {
      if (oldViewerGone) {
        this.viewerIndex = remain.length > 0 ? Math.min(oldViewer, remain.length - 1) : -1;
      } else {
        this.viewerIndex = sameViewer;
      }
      if (this.viewerIndex >= remain.length) {
        this.viewerIndex = remain.length - 1;
      }
    }
  }

  private async deleteItems(items: MediaItem[]): Promise<void> {
    if (items.length === 0 || this.deleting) {
      return;
    }
    this.deleting = true;
    const uris: string[] = [];
    const doomed: Set<string> = new Set<string>();
    for (let i = 0; i < items.length; i++) {
      uris.push(items[i].uri);
      doomed.add(items[i].uri);
    }
    const oldViewer: number = this.viewerIndex;
    let oldViewerUri: string = '';
    if (oldViewer >= 0) {
      const cur: MediaItem | null = this.source.at(oldViewer);
      if (cur !== null) {
        oldViewerUri = cur.uri;
      }
    }
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      // 系统接口单次最多 300 个；删除后进系统回收站（可在系统相册恢复）。
      for (let s = 0; s < uris.length; s += 300) {
        const chunk: string[] = uris.slice(s, Math.min(uris.length, s + 300));
        await photoAccessHelper.MediaAssetChangeRequest.deleteAssets(ctx, chunk);
      }
      hilog.info(DOMAIN, TAG, 'deleted %{public}d assets', uris.length);
      const oldFolder: FolderItem | null =
        (this.folderIndex >= 0 && this.folderIndex < this.folders.length) ? this.folders[this.folderIndex] : null;
      this.removeFromSource(doomed, oldViewer, oldViewerUri);
      // 相册列表计数随系统刷新；当前文件夹在列表里的下标按 lpath/name 重新定位。
      await this.loadFolders();
      if (oldFolder !== null) {
        let idx: number = -1;
        for (let i = 0; i < this.folders.length; i++) {
          if (this.folders[i].lpath === oldFolder.lpath && this.folders[i].name === oldFolder.name) {
            idx = i;
            break;
          }
        }
        if (idx >= 0 && this.folderIndex >= 0) {
          this.folderIndex = idx;
        } else if (this.folderIndex >= 0) {
          this.folderIndex = -1;
          this.gridStatus = 'folders';
          this.source.setAll([]);
          this.itemCount = 0;
          this.viewerIndex = -1;
        }
      }
      this.deleting = false;
      this.toast(this.zh ? `已删除 ${uris.length} 个文件` : `DELETED ${uris.length}`);
    } catch (e) {
      this.deleting = false;
      hilog.warn(DOMAIN, TAG, 'delete failed: %{public}s', (e as Error).message);
      this.toast(this.zh ? '删除失败（需要图库写入权限）' : 'DELETE FAILED');
    }
  }

  private confirmDelete(items: MediaItem[]): void {
    if (items.length === 0) {
      return;
    }
    const n: number = items.length;
    const msg: string = this.zh
      ? `确定删除这 ${n} 个文件吗？会从系统图库一起删除（先进回收站，可在系统相册恢复）。`
      : `Delete ${n} file(s)? They will also be removed from the system gallery (moved to trash).`;
    try {
      this.getUIContext().showAlertDialog({
        title: this.zh ? '删除' : 'DELETE',
        message: msg,
        autoCancel: true,
        alignment: DialogAlignment.Center,
        primaryButton: {
          value: this.zh ? '取消' : 'CANCEL',
          action: () => {},
        },
        secondaryButton: {
          value: this.zh ? '删除' : 'DELETE',
          fontColor: '#FF4D4F',
          action: () => {
            this.deleteItems(items);
          },
        },
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'delete dialog failed: %{public}s', (e as Error).message);
    }
  }

  private openViewer(at: number): void {
    if (at < 0 || at >= this.source.totalCount()) {
      return;
    }
    this.infoOpen = false;
    this.viewerIndex = at;
  }

  private toast(msg: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: msg, duration: 2200 });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'toast failed: %{public}s', (e as Error).message);
    }
  }

  private clearSelection(): void {
    const n: number = this.source.totalCount();
    for (let i = 0; i < n; i++) {
      const it: MediaItem | null = this.source.at(i);
      if (it !== null) {
        it.selected = false;
      }
    }
    this.selectedCount = 0;
  }

  private exitSelect(): void {
    this.clearSelection();
    this.selecting = false;
  }

  private enterSelect(item: MediaItem): void {
    if (!this.selecting) {
      this.clearSelection();
      this.selecting = true;
      item.selected = true;
      this.selectedCount = 1;
    }
  }

  private toggleSelect(item: MediaItem): void {
    item.selected = !item.selected;
    let n: number = 0;
    const total: number = this.source.totalCount();
    for (let i = 0; i < total; i++) {
      const it: MediaItem | null = this.source.at(i);
      if (it !== null && it.selected) {
        n++;
      }
    }
    this.selectedCount = n;
  }

  private toggleSelectAll(): void {
    const total: number = this.source.totalCount();
    const all: boolean = total > 0 && this.selectedCount === total;
    for (let i = 0; i < total; i++) {
      const it: MediaItem | null = this.source.at(i);
      if (it !== null) {
        it.selected = !all;
      }
    }
    this.selectedCount = all ? 0 : total;
  }

  private selectedItems(): MediaItem[] {
    const out: MediaItem[] = [];
    const total: number = this.source.totalCount();
    for (let i = 0; i < total; i++) {
      const it: MediaItem | null = this.source.at(i);
      if (it !== null && it.selected) {
        out.push(it);
      }
    }
    return out;
  }

  private async shareItems(items: MediaItem[]): Promise<void> {
    if (items.length === 0) {
      return;
    }
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const first: MediaItem = items[0];
      const data = new systemShare.SharedData({
        utd: first.isVideo ? 'general.video' : 'general.image',
        uri: first.uri,
        title: first.name,
      });
      for (let i = 1; i < items.length; i++) {
        data.addRecord({
          utd: items[i].isVideo ? 'general.video' : 'general.image',
          uri: items[i].uri,
          title: items[i].name,
        });
      }
      const ctrl = new systemShare.ShareController(data);
      await ctrl.show(ctx, {
        previewMode: systemShare.SharePreviewMode.DEFAULT,
        selectionMode: items.length > 1 ? systemShare.SelectionMode.BATCH : systemShare.SelectionMode.SINGLE,
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'share failed: %{public}s', (e as Error).message);
      this.toast(this.zh ? '分享失败' : 'SHARE FAILED');
    }
  }

  private openInSystemGallery(item: MediaItem): void {
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const want: Want = {
        action: 'ohos.want.action.viewData',
        uri: item.uri,
        type: item.isVideo ? 'video/*' : 'image/*',
      };
      ctx.startAbility(want).catch((e: Error): void => {
        hilog.warn(DOMAIN, TAG, 'open gallery failed: %{public}s', e.message);
        this.toast(this.zh ? '无法打开系统相册' : 'CANNOT OPEN GALLERY');
      });
    } catch (e) {
      hilog.warn(DOMAIN, TAG, 'open gallery failed: %{public}s', (e as Error).message);
    }
  }

  private fmtDate(ms: number): string {
    if (ms <= 0) {
      return '';
    }
    const d = new Date(ms);
    const p = (n: number): string => n < 10 ? `0${n}` : `${n}`;
    return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
  }

  private viewerItem(): MediaItem | null {
    return this.source.at(this.viewerIndex);
  }

  private viewerInfoText(): string {
    const item: MediaItem | null = this.viewerItem();
    if (item === null) {
      return '';
    }
    const lines: string[] = [item.name];
    const rest: string[] = this.viewerDetailLines(item);
    for (let i = 0; i < rest.length; i++) {
      lines.push(rest[i]);
    }
    return lines.join('\n');
  }

  private viewerDetailLines(item: MediaItem): string[] {
    const lines: string[] = [];
    lines.push(item.isVideo ? (this.zh ? '类型：视频' : 'TYPE: VIDEO')
      : (this.zh ? '类型：照片' : 'TYPE: PHOTO'));
    const dims: number[] = displayDims(item.asset);
    const w: number = dims[0];
    const h: number = dims[1];
    if (w > 0 && h > 0) {
      lines.push(`${this.zh ? '尺寸' : 'SIZE'}: ${Math.round(w)} × ${Math.round(h)}`);
    }
    if (item.isVideo) {
      lines.push(`${this.zh ? '时长' : 'DURATION'}: ${fmtDuration(item.durationMs)}`);
    }
    const dt: string = this.fmtDate(item.takenMs);
    if (dt.length > 0) {
      lines.push(`${this.zh ? '时间' : 'DATE'}: ${dt}`);
    }
    if (this.folderIndex >= 0 && this.folderIndex < this.folders.length) {
      lines.push(`${this.zh ? '文件夹' : 'FOLDER'}: ${this.folders[this.folderIndex].name}`);
    }
    return lines;
  }

  private titleText(): string {
    if (this.folderIndex >= 0 && this.folderIndex < this.folders.length) {
      return this.folders[this.folderIndex].name.toLowerCase();
    }
    return this.zh ? '相册' : 'pictures';
  }

  private folderMeta(f: FolderItem): string {
    const parts: string[] = [];
    if (f.photoCount > 0) {
      parts.push(this.zh ? `${f.photoCount} 张照片` : `${f.photoCount} PHOTOS`);
    }
    if (f.videoCount > 0) {
      parts.push(this.zh ? `${f.videoCount} 个视频` : `${f.videoCount} VIDEOS`);
    }
    if (parts.length === 0) {
      parts.push(this.zh ? `${f.count} 项` : `${f.count} ITEMS`);
    }
    return parts.join(' · ');
  }

  private viewerTitle(): string {
    const item: MediaItem | null = this.source.at(this.viewerIndex);
    return item === null ? '' : item.name;
  }

  private viewerMeta(): string {
    const item: MediaItem | null = this.source.at(this.viewerIndex);
    if (item === null) {
      return '';
    }
    const kind: string = item.isVideo ? (this.zh ? '视频' : 'VIDEO') : (this.zh ? '照片' : 'PHOTO');
    return item.isVideo ? `${kind} · ${fmtDuration(item.durationMs)}` : kind;
  }

  /** 副标题（数量行）文案：根列表为相册数，文件夹内为文件数。 */
  private countLineText(): string {
    if (this.selecting) {
      return '';
    }
    if (this.folderIndex >= 0) {
      return this.zh ? `${this.itemCount} 个文件` : `${this.itemCount} FILES`;
    }
    if (this.status !== 'ready') {
      return '';
    }
    return this.zh ? `${this.folderCount} 个文件夹` : `${this.folderCount} FOLDERS`;
  }

  @Builder
  pageHeader() {
    // Canvas 顶部已画好巨大的「相册」标题；这里不再放「返回」按钮，
    // 点击标题本身返回主菜单。仅在多选态显示右上角全选/已选控制。
    Stack({ alignContent: Alignment.TopStart }) {
      if (this.selecting) {
        Row() {
          Blank()
          Text(this.selectedCount === this.itemCount && this.itemCount > 0
            ? (this.zh ? '取消全选' : 'NONE')
            : (this.zh ? '全选' : 'ALL'))
            .fontColor('#FFFFFF')
            .fontSize(14)
            .fontWeight(FontWeight.Medium)
            .padding({ left: 10, right: 14, top: 6, bottom: 6 })
            .onClick(() => {
              this.toggleSelectAll();
            })
          Text(this.zh ? `已选 ${this.selectedCount}` : `${this.selectedCount} SELECTED`)
            .fontColor('#AAAAAA')
            .fontSize(13)
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: this.safeTopVp() + 10, bottom: 6 })
        .position({ x: 0, y: 0 })
      }
    }
    .width('100%')
    .height(this.headerH)
  }

  @Builder
  folderList() {
    Grid() {
      ForEach(this.folders, (f: FolderItem, idx: number) => {
        GridItem() {
          FolderCell({
            f: f,
            meta: this.folderMeta(f),
            ensureCover: (x: FolderItem): void => {
              this.ensureCover(x);
            },
            onOpen: (): void => {
              this.openFolder(idx);
            },
          })
        }
      }, (f: FolderItem, idx: number) => `${idx}:${f.lpath}:${f.name}`)
    }
    .columnsTemplate('1fr 1fr')
    .columnsGap(10)
    .rowsGap(16)
    .width('100%')
    .layoutWeight(1)
    .padding({ left: 16, right: 16, top: this.gridTopVp, bottom: 20 })
    .scrollBar(BarState.Off)
    .cachedCount(18)
  }

  @Builder
  mediaGrid() {
    if (this.gridStatus === 'loading') {
      Column() {
        Text(this.zh ? '正在读取文件夹…' : 'LOADING')
          .fontColor('#888888')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else if (this.gridStatus === 'empty') {
      Column() {
        Text(this.zh ? '这个文件夹里没有照片或视频' : 'NO PHOTOS OR VIDEOS HERE')
          .fontColor('#888888')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
      }
      .width('100%')
      .layoutWeight(1)
      .justifyContent(FlexAlign.Center)
    } else {
      WaterFlow() {
        LazyForEach(this.source, (item: MediaItem, idx: number) => {
          FlowItem() {
            MediaCell({
              item: item,
              cellW: this.cellWpx,
              selecting: this.selecting,
              onTap: (): void => {
                if (this.selecting) {
                  this.toggleSelect(item);
                } else {
                  this.openViewer(idx);
                }
              },
              onLongPress: (): void => {
                this.enterSelect(item);
              },
            })
          }
          .width('100%')
        }, (item: MediaItem, idx: number) => `${idx}:${item.uri}`)
      }
      .columnsTemplate('1fr 1fr 1fr')
      .columnsGap(3)
      .rowsGap(3)
      .padding({ top: this.gridTopVp })
      .width('100%')
      .layoutWeight(1)
      .cachedCount(24)
      .scrollBar(BarState.Off)
    }
  }

  @Builder
  viewerPage(item: MediaItem) {
    Stack({ alignContent: Alignment.Center }) {
      if (item.isVideo) {
        if (item.thumb !== null) {
          Image(item.thumb)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Contain)
        }
        Video({ src: item.uri })
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .controls(true)
          .autoPlay(true)
          .loop(false)
          .backgroundColor('#000000')
          .onError((e: Error): void => {
            hilog.warn(DOMAIN, TAG, 'video play failed: %{public}s', e.message);
          })
      } else {
        Image(item.uri)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Contain)
          .interpolation(ImageInterpolation.Medium)
          .backgroundColor('#000000')
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }

  @Builder
  viewerLayer() {
    Stack({ alignContent: Alignment.TopStart }) {
      Swiper() {
        LazyForEach(this.source, (item: MediaItem, idx: number) => {
          this.viewerPage(item)
        }, (item: MediaItem, idx: number) => `view:${idx}:${item.uri}`)
      }
      .index(this.viewerIndex)
      .loop(false)
      .indicator(false)
      .cachedCount(1)
      .width('100%')
      .height('100%')
      .backgroundColor('#000000')
      .onChange((i: number): void => {
        this.viewerIndex = i;
        this.infoOpen = false;
      })

      // 所有照片/视频统一同一套顶部标题栏：返回 + 文件名 + 序号 + 类型信息。
      Column() {
        Row() {
          Text(this.zh ? '‹  返回' : '‹  BACK')
            .fontColor('#FFFFFF')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .padding({ left: 4, right: 16, top: 10, bottom: 10 })
            .onClick(() => {
              this.viewerIndex = -1;
            })
          Text(this.viewerTitle())
            .fontColor('#FFFFFF')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .textAlign(TextAlign.Center)
            .layoutWeight(1)
          Text(`${this.viewerIndex + 1} / ${this.source.totalCount()}`)
            .fontColor('#CCCCCC')
            .fontSize(13)
            .margin({ left: 12 })
        }
        .width('100%')
        .padding({ left: 18, right: 18, top: this.safeTopVp() + 10, bottom: 4 })

        Text(this.viewerMeta())
          .fontColor('#888888')
          .fontSize(12)
          .maxLines(1)
          .width('100%')
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .backgroundColor('#66000000')

      if (this.infoOpen) {
        Stack({ alignContent: Alignment.Center }) {
          Column() {
            Text(this.viewerInfoText())
              .fontColor('#FFFFFF')
              .fontSize(14)
              .lineHeight(24)
              .width('100%')
          }
          .width('80%')
          .padding(20)
          .borderRadius(16)
          .backgroundColor('#E61A1A1A')
        }
        .width('100%')
        .height('100%')
        .backgroundColor('#66000000')
        .onClick(() => {
          this.infoOpen = false;
        })
      }

      Column() {
        Blank()
        Row() {
          Text(this.zh ? '分享' : 'SHARE')
            .fontColor('#FFFFFF')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .padding({ left: 20, right: 20, top: 12, bottom: 12 })
            .onClick(() => {
              const it: MediaItem | null = this.viewerItem();
              if (it !== null) {
                this.shareItems([it]);
              }
            })
          Text(this.zh ? '详情' : 'INFO')
            .fontColor('#FFFFFF')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            .onClick(() => {
              this.infoOpen = !this.infoOpen;
            })
          Text(this.zh ? '删除' : 'DELETE')
            .fontColor('#FF4D4F')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            .onClick(() => {
              const it: MediaItem | null = this.viewerItem();
              if (it !== null) {
                this.confirmDelete([it]);
              }
            })
          Text(this.zh ? '系统相册打开' : 'OPEN IN ALBUM')
            .fontColor('#FFFFFF')
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .padding({ left: 12, right: 12, top: 12, bottom: 12 })
            .onClick(() => {
              const it: MediaItem | null = this.viewerItem();
              if (it !== null) {
                this.openInSystemGallery(it);
              }
            })
        }
        .width('100%')
        .justifyContent(FlexAlign.SpaceEvenly)
        .padding({ top: 8, bottom: this.safeBottomVp() + 18 })
        .backgroundColor('#99000000')
      }
      .width('100%')
      .height('100%')
      .hitTestBehavior(HitTestMode.Transparent)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .transition(
      TransitionEffect.translate({ y: 64 })
        .combine(TransitionEffect.scale({ x: 0.86, y: 0.86 }))
        .combine(TransitionEffect.OPACITY)
        .animation({ duration: 300, curve: Curve.FastOutSlowIn })
    )
  }

  @Builder
  emptyView() {
    Column() {
      Text(this.zh ? '相册里还没有照片或视频' : 'NO PHOTOS OR VIDEOS YET')
        .fontColor('#888888')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
    }
    .width('100%')
    .layoutWeight(1)
    .justifyContent(FlexAlign.Center)
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        this.pageHeader()
        if (this.status === 'loading') {
          Column() {
            Text(this.zh ? '正在读取系统相册…' : 'LOADING ALBUM')
              .fontColor('#888888')
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
        } else if (this.folderIndex < 0) {
          this.folderList()
        } else {
          this.mediaGrid()
          if (this.selecting) {
            Row() {
              Text(this.zh ? '分享所选' : 'SHARE SELECTED')
                .fontColor(this.selectedCount > 0 ? '#FFFFFF' : '#666666')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .padding({ left: 18, right: 18, top: 12, bottom: 12 })
                .onClick(() => {
                  if (this.selectedCount > 0) {
                    this.shareItems(this.selectedItems());
                  }
                })
              Text(this.zh ? '删除' : 'DELETE')
                .fontColor(this.selectedCount > 0 ? '#FF4D4F' : '#666666')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .padding({ left: 18, right: 18, top: 12, bottom: 12 })
                .onClick(() => {
                  if (this.selectedCount > 0) {
                    this.confirmDelete(this.selectedItems());
                  }
                })
              Text(this.zh ? '退出多选' : 'DONE')
                .fontColor('#AAAAAA')
                .fontSize(15)
                .fontWeight(FontWeight.Medium)
                .padding({ left: 18, right: 18, top: 12, bottom: 12 })
                .onClick(() => {
                  this.exitSelect();
                })
            }
            .width('100%')
            .justifyContent(FlexAlign.SpaceEvenly)
            .backgroundColor('#141414')
            .borderWidth({ top: 1 })
            .borderColor('#222222')
            .padding({ top: 4, bottom: this.safeBottomVp() + 14 })
          }
        }
      }
      .width('100%')
      .height('100%')

      // 数量副标题：与列表页「27 首歌曲」同一 token（左对齐、同字号、同透明度）。
      if (this.countLineText().length > 0) {
        Text(this.countLineText())
          .fontColor('#99FFFFFF')
          .fontSize(this.subFontVp)
          .fontWeight(FontWeight.Lighter)
          .maxLines(1)
          .position({ x: this.subX, y: this.subY })
          .hitTestBehavior(HitTestMode.None)
      }

      // 点击 Canvas 上放大的「相册」标题两字返回主菜单（与音乐/播放列表/历史记录/设置一致）。
      if (!this.selecting && this.viewerIndex < 0 && this.titleHit.length === 4) {
        Stack() {
        }
        .width(this.titleHit[2])
        .height(this.titleHit[3])
        .position({ x: this.titleHit[0], y: this.titleHit[1] })
        .backgroundColor(Color.Transparent)
        .onTouch((e: TouchEvent) => {
          if (e.type === TouchType.Down) {
            this.ctrl.onTitlePress(true);
          } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
            this.ctrl.onTitlePress(false);
          }
        })
        .onClick(() => {
          this.goBack();
        })
      }

      if (this.viewerIndex >= 0) {
        this.viewerLayer()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .onTouch((e: TouchEvent) => {
      this.onPanelTouch(e);
    })
  }
}

/** 兼容旧路由入口（main_pages.json 仍登记 pages/PhotoGallery）；主菜单已改为 Index 内嵌 GalleryPanel。 */
@Entry
@Component
struct PhotoGallery {
  private ctrl: GalleryPanelCtrl = new GalleryPanelCtrl();

  onBackPress(): boolean {
    if (this.ctrl.onSystemBack()) {
      return true;
    }
    router.back();
    return true;
  }

  build() {
    Stack() {
      GalleryPanel({
        ctrl: this.ctrl,
        onBack: (): void => {
          router.back();
        },
      })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
  }
}