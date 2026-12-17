// Language switch (Display > Language): English / 中文.
// Every user-visible word goes through `word()` / `textWidth()` in Words.ets,
// so translating the string there localises the whole canvas-drawn UI at once.
// The vocabulary follows the original app's menu wording and the reference
// Chinese build (FunePlayer 汉化版) where it has a term.

function buildDict(): Map<string, string> {
  const d: Map<string, string> = new Map<string, string>([
    // home / navigation / library
    ['music', '音乐'],
    ['pictures', '相册'],
    ['gallery camera', '系统相册 照片'],
    ['quickplay', '快速播放'],
    ['playlists', '播放列表'],
    ['playlist', '播放列表'],
    ['history', '历史记录'],
    ['settings', '设置'],
    ['search', '搜索'],
    ['home', '主页'],
    ['about', '关于'],
    ['queue', '播放队列'],
    ['favorites', '收藏'],
    ['favorite', '收藏'],
    ['albums', '专辑'],
    ['album', '专辑'],
    ['artists', '歌手'],
    ['artist', '歌手'],
    ['songs', '歌曲'],
    ['song', '歌曲'],
    ['genres', '流派'],
    ['genre', '流派'],
    ['folders', '文件夹'],
    ['folder', '文件夹'],
    ['recently played', '最近播放'],
    ['recent', '最近'],
    ['new', '新增'],
    ['newest', '最新'],
    ['pins', '固定'],
    ['your mixes', '为你推荐'],
    ['albums artists playlists songs genres', '专辑 歌手 播放列表 歌曲 流派'],
    ['now playing saved', '正在播放 已保存'],
    ['recent new', '最近 新增'],
    ['output library display power', '输出 曲库 显示 电源'],
    ['select music', '选择音乐'],
    ['importing', '导入中'],
    ['imported', '已导入'],
    ['import', '导入'],
    ['import failed', '导入失败'],
    ['exit', '退出'],
    ['back', '返回'],
    ['cancel', '取消'],
    ['ok', '确认'],
    ['yes', '是'],
    ['no', '否'],
    ['done', '完成'],
    ['retry', '重试'],
    ['try again', '重试'],
    ['none', '无'],
    ['empty', '空'],
    ['loading', '加载中'],
    ['scanning', '扫描中'],
    ['not read', '未读取'],
    ['no audio files', '没有音频文件'],
    ['no results', '没有结果'],
    ['no music yet', '还没有音乐'],
    ['nothing here', '这里没有内容'],
    ['pick audio files and they show up here', '选择音频文件后会显示在这里'],
    ['no space', '空间不足'],
    ['error', '错误'],
    ['failed', '失败'],
    ['disconnected', '未连接'],
    ['playing', '正在播放'],
    ['paused', '已暂停'],
    ['pause', '暂停'],
    ['play', '播放'],
    ['stop', '停止'],
    ['next', '下一首'],
    ['prev', '上一首'],
    ['shuffle', '随机播放'],
    ['repeat', '循环播放'],
    ['volume', '音量'],
    ['info', '详情'],
    ['controls', '控制'],
    ['lyrics', '歌词'],
    ['microphone off', '麦克风已关闭'],
    ['up next', '接下来播放'],
    // settings pivots
    ['output', '输出'],
    ['effects', '音效'],
    ['library', '曲库'],
    ['display', '显示'],
    ['screens', '屏幕'],
    ['power', '电源'],
    ['system', '系统'],
    ['connect', '连接'],
    ['eq', '均衡器'],
    ['equalizer', '均衡器'],
    // look / settings rows
    ['background', '背景'],
    ['gray', '灰色'],
    ['black', '黑色'],
    ['accent', '主题色'],
    ['clock', '时钟'],
    ['12h', '12 小时制'],
    ['24h', '24 小时制'],
    ['battery percent', '电量百分比'],
    ['status volume', '状态栏音量'],
    ['language', '语言'],
    ['off', '关'],
    ['on', '开'],
    ['auto', '自动'],
    ['default', '默认'],
    ['low', '低'],
    ['mid', '中'],
    ['high', '高'],
    ['huge', '超大'],
    ['min', '最小'],
    ['max', '最大'],
    ['charge', '充电'],
    ['wireless', '无线'],
    ['dock', '底座'],
    ['text', '文字'],
    ['mv', '静态 MV'],
    ['static mv', '静态 MV'],
    ['saver', '屏幕保护'],
    ['saver blur', '屏保背景模糊'],
    ['lyrics scene', '歌词场景'],
    ['lockscreen', '锁屏'],
    ['android screen saver', '安卓屏幕保护'],
    ['artist photo', '歌手照片'],
    ['art credits', '图片来源'],
    ['clear cache', '清除缓存'],
    ['clear photos', '清除照片'],
    ['keep cache', '保留缓存'],
    ['keep photos', '保留照片'],
    ['nav bar', '导航栏'],
    ['gestures', '手势'],
    ['lyrics style', '歌词样式'],
    ['no synced lyrics', '无同步歌词'],
    ['home entries', '主页项目'],
    ['hidden apps', '隐藏的应用'],
    ['lyrics online', '在线歌词'],
    ['made up library', '演示曲库'],
    ['last.fm', 'Last.fm'],
    ['listenbrainz', 'ListenBrainz'],
    ['default home', '默认主页'],
    ['sign in', '登录'],
    ['sign out', '退出登录'],
    ['sleep timer', '睡眠定时'],
    ['on while charging', '充电时保持亮屏'],
    ['on while playing', '播放时保持亮屏'],
    ['usb dac', 'USB DAC'],
    ['priority', '设备优先级'],
    ['volume step', '音量步进'],
    ['max volume', '最大音量'],
    ['power on volume', '开机音量'],
    ['balance', '左右平衡'],
    ['dsd output', 'DSD 输出'],
    ['sample rate', '采样率'],
    ['no audio output', '无音频输出'],
    ['correction eq', '耳机校正'],
    ['crossfeed', '交叉馈送'],
    ['tube', '电子管音效'],
    ['stereo width', '立体声宽度'],
    ['replaygain', '回放增益'],
    ['crossfade', '交叉淡化'],
    ['library folders', '音乐文件夹'],
    ['rescan library', '重新扫描曲库'],
    ['play through', '连续播放'],
    ['resume', '恢复播放'],
    ['track', '单曲'],
    ['position', '位置'],
    ['folders', '文件夹'],
    ['bit perfect', '位完美'],
    ['pcm', 'PCM'],
    ['usb direct', 'USB 直通'],
    ['bluetooth', '蓝牙'],
    ['remove folder', '移除文件夹'],
    ['rebuild', '重新构建'],
    ['read every file again?', '重新读取每个文件？'],
    ['blocked', '已屏蔽'],
    ['picked', '已选'],
    ['photos', '照片'],
    ['commons', '维基共享'],
    ['deezer', 'Deezer'],
    ['fanarttv', 'fanart.tv'],
    ['youtube', 'YouTube'],
    ['block image', '屏蔽图片'],
    ['pick image', '选择图片'],
    ['unblock', '取消屏蔽'],
    ['undo pick', '撤销选择'],
    ['wrong artist', '歌手不符'],
    ['no blocked images', '无已屏蔽图片'],
    ['no picked images', '无已选图片'],
    ['no photos', '无照片'],
    ['no credits', '无来源信息'],
    ['no key', '无密钥'],
    ['connect', '连接'],
    // descriptions
    ['adds tube harmonics', '添加电子管谐波'],
    ['blends left and right', '混合左右声道'],
    ['widens or narrows stereo', '调整立体声宽度'],
    ['plays at the ReplayGain tag level', '按回放增益标签调整音量'],
    ['headphone correction before EQ', '在均衡器之前进行耳机校正'],
    ['what plays when the queue ends', '设置队列结束后播放的内容'],
    ['restores the queue at power on', '开机时恢复播放队列'],
    ['CHARGE shows it on external power', '充电模式下接电时显示'],
    ['lyrics as the saver text', '在屏保上显示歌词'],
    ['blurs the photo behind the saver', '模糊屏保背景照片'],
    ['shows the saver while charging and playing', '充电并播放时显示屏保'],
    ['the tile panel left of home', '位于主页左侧的面板'],
    ['drawn behind now playing', '用作播放页背景'],
    ['the look of lyrics mode', '调整歌词模式的显示方式'],
    ['lyrics mode with no synced lyrics', '没有同步歌词时的显示方式'],
    ['keeps the screen on while plugged in', '接电时保持屏幕开启'],
    ['keeps now playing and lyrics on while music plays', '播放时保持播放页和歌词亮屏'],
    ['opens on the home button', '按主页键打开此播放器'],
    ['DoP skips EQ, crossfeed, tube, width', 'DoP 模式跳过均衡器及其他音效'],
    ['usb dac or bluetooth when both connect', '两种设备同时连接时的优先级'],
    ['on opens with the unlock', '开机后解锁时开启'],
    ['opens with the unlock', '解锁时开启'],
    ['try again opens with the unlock', '解锁后重试'],
    ['static mv opens with the unlock', '解锁时开启静态 MV'],
    ['usb direct opens with the unlock', '解锁时开启 USB 直通'],
    // sheets / menus / dialogs
    ['add to playlist', '添加到播放列表'],
    ['add to now playing', '加入播放队列'],
    ['play next', '下一首播放'],
    ['pin to quickplay', '固定到快速播放'],
    ['unpin from quickplay', '从快速播放取消固定'],
    ['unpin', '取消固定'],
    ['rename playlist', '重命名播放列表'],
    ['new playlist', '新建播放列表'],
    ['create new playlist', '新建播放列表'],
    ['delete', '删除'],
    ['delete album', '删除专辑'],
    ['delete album?', '删除专辑？'],
    ['delete playlist', '删除播放列表'],
    ['delete playlist?', '删除播放列表？'],
    ['delete song', '删除单曲'],
    ['delete song?', '删除单曲？'],
    ['delete preset', '删除预设'],
    ['delete preset?', '删除预设？'],
    ['update preset', '更新预设'],
    ['update preset?', '更新预设？'],
    ['save preset', '保存预设'],
    ['rename preset', '重命名预设'],
    ['export preset', '导出预设'],
    ['reset custom', '重置自定义'],
    ['reset custom?', '重置自定义？'],
    ['discard', '放弃'],
    ['discard text?', '放弃文本？'],
    ['remove', '移除'],
    ['move up', '上移'],
    ['move down', '下移'],
    ['keep', '保留'],
    ['keep album', '保留专辑'],
    ['keep playlist', '保留播放列表'],
    ['keep song', '保留单曲'],
    ['keep custom', '保留自定义'],
    ['keep preset', '保留预设'],
    ['go to album', '前往专辑'],
    ['go to artist', '前往歌手'],
    ['open album', '打开专辑'],
    ['open playlist', '打开播放列表'],
    ['add to favorites', '添加收藏'],
    ['remove from favorites', '取消收藏'],
    ['added to favorites', '已添加收藏'],
    ['removed from favorites', '已取消收藏'],
    ['in collection', '已收藏'],
    ['songs added to now playing.', '已加入播放队列。'],
    ['songs will play next.', '将在下一首播放。'],
    ['pinned to quickplay.', '已固定到快速播放。'],
    ['unpinned from quickplay.', '已取消固定到快速播放。'],
    ['playlist already exists', '播放列表已存在'],
    ['name required', '请输入名称'],
    ['name taken', '名称已被使用'],
    ['name not allowed', '名称无效'],
    ['playlist could not be renamed', '无法重命名播放列表'],
    ['deleted playlist', '已删除播放列表'],
    ['list order changed', '列表顺序已更改'],
    ['playlist not readable', '播放列表无法读取'],
    ['favorites not readable', '收藏无法读取'],
    ['removed from list', '已从列表移除'],
    ['import failed', '导入失败'],
    ['cancel', '取消'],
    // EQ
    ['parametric', '参数均衡器'],
    ['graphic', '图形均衡器'],
    ['graphic eq', '图形均衡器'],
    ['parametric eq', '参数均衡器'],
    ['preset', '预设'],
    ['preamp', '前置增益'],
    ['preamp db', '前置增益 dB'],
    ['peak', '峰值'],
    ['peak gain', '峰值增益'],
    ['low shelf', '低架'],
    ['high shelf', '高架'],
    ['frequency', '频率'],
    ['frequency hz', '频率 Hz'],
    ['gain', '增益'],
    ['gain db', '增益 dB'],
    ['add band', '添加频段'],
    ['remove band', '移除频段'],
    ['custom', '自定义'],
    ['flat', '平直'],
    ['offset', '偏移'],
    ['offset ms', '偏移 ms'],
    ['lyrics mode on', '歌词模式开'],
    ['lyrics mode off', '歌词模式关'],
    ['type value', '输入数值'],
    ['no audio output', '无音频输出'],
    ['tap to retry', '点击重试'],
  ]);
  // Keys are matched against the lower-cased UI word, so normalise every key.
  const out: Map<string, string> = new Map<string, string>();
  d.forEach((v: string, k: string): void => {
    out.set(k.toLocaleLowerCase(), v);
  });
  return out;
}

export class Lang {
  private static zh: boolean = false;
  private static version: number = 0;
  private static readonly dict: Map<string, string> = buildDict();

  static isZh(): boolean {
    return Lang.zh;
  }

  /** Increases whenever the language changes, so cached labels can rebuild. */
  static rev(): number {
    return Lang.version;
  }

  static setZh(on: boolean): void {
    if (Lang.zh !== on) {
      Lang.zh = on;
      Lang.version++;
    }
  }

  /** Translate one UI word; unknown words pass through unchanged. */
  static tr(text: string): string {
    if (!Lang.zh || text.length === 0) {
      return text;
    }
    const key = text.trim().toLocaleLowerCase();
    const hit = Lang.dict.get(key);
    if (hit !== undefined) {
      return hit;
    }
    const songs = /^(\d+) songs?$/.exec(key);
    if (songs !== null) {
      return `${songs[1]} 首歌曲`;
    }
    const albums = /^(\d+) albums?$/.exec(key);
    if (albums !== null) {
      return `${albums[1]} 张专辑`;
    }
    const artists = /^(\d+) artists?$/.exec(key);
    if (artists !== null) {
      return `${artists[1]} 位歌手`;
    }
    const photos = /^(\d+) photos?$/.exec(key);
    if (photos !== null) {
      return `${photos[1]} 张照片`;
    }
    const auto = /^auto (.+)$/.exec(key);
    if (auto !== null) {
      return `自动 ${text.substring(5)}`;
    }
    return text;
  }
}