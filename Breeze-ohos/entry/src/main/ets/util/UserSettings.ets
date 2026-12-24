/**
 * 职责：宿主级用户设置门面（s7a）—— 把 PreferenceStore 里四个「有键无入口无消费点」的死配置键
 *      收敛成一处可读可写的类型化 API，并保证「保存即生效」：
 *      - USER_AGENT（'http_user_agent'）：写入后立即 HttpClient.setUserAgent，不用重启；
 *      - COOKIE_PREFIX（'cookie:'）：键名生成收敛到 PrefKeys.cookieKey()，CookieJar 与设置页共用；
 *      - READ_DIRECTION（'read_direction'）：ReaderView 读它决定横向翻页方向（rtl 为日漫反向）；
 *      - READER_TAP_TO_SCROLL（'reader_tap_to_scroll'）：放大后点按改为平移（滚动）画面，不再误翻页。
 * 依赖：data/kv/PreferenceStore（同步读 / 异步写）；data/net/HttpClient（UA 落地点）。
 * 入口：pages/SettingPage 读写全部字段；view/reader/ReaderView 与 pages/ReaderPage 读阅读偏好。
 * 依赖方向：本模块可依赖 data/net；data/net 反过来只能依赖 PrefKeys（叶子），别 import 本模块，
 *          否则 UserSettings → HttpClient → CookieJar → UserSettings 成环。
 *
 * 对应 Flutter：lib/config/global/global_setting.dart（上游 ReadSettingState）。
 * 差异说明：上游没有 UA 与 Cookie 设置项（lib/config 内 grep userAgent、cookie 零命中），
 *          这两项属我方自定范围；阅读方向对齐上游 reverseHorizontalPageTurn 的行为。
 *          上游 tapPageTurnInWebtoon 依赖纵向滚动模式（我方 T4 未落地），同一语义在横向模式下
 *          没有消费点；我方把它定成「放大后点按 = 平移一屏」：现在缩放最高 4 倍却没有连续平移手势，
 *          这个键把点按映射成**横向**平移。
 *          ★scan-fix(C9) 口径更正：本键只补**横轴**——ReaderView 的 tapSide 只写 offsetX，
 *          offsetY 的全部写点都是归零/钳位（无任何输入路径），放大后纵向视野仍是中间一块；
 *          旧注释「把放大后只能看到中间一块这个缺陷补掉」对纵轴不成立，纵向平移属未落地功能。
 */
import { PreferenceStore, PrefKeys } from '../data/kv/PreferenceStore';
import { HttpClient, DEFAULT_UA } from '../data/net/HttpClient';
import { CONVERT_AUTO } from './SystemLocale';

/**
 * 阅读模式取值（s13 第 6 条，存库用短码，同样「只能新增不能改既有语义」）：
 * PAGER = 横向翻页（现役档，一页一张，Swiper）；WEBTOON = 从上向下连续滚动（条漫档，List）。
 */
export class ReadScrollMode {
  /** 横向翻页（默认） */
  static readonly PAGER: string = 'pager';
  /** 从上向下连续滚动 */
  static readonly WEBTOON: string = 'webtoon';
}

/** 阅读方向取值（存库用短码，改值等于改已有数据：只能新增，不能改既有语义）。 */
export class ReadDirection {
  /** 从左到右（默认） */
  static readonly LTR: string = 'ltr';
  /** 从右到左（日漫） */
  static readonly RTL: string = 'rtl';
}

/**
 * 简繁转换**实档**取值（存库用英文名，与上游 lib/config/global/global_setting.dart 的
 * enum ChineseConvertMode 成员名逐字一致 ⇒ 老用户的存档跨端可读）。
 * 只影响界面显示（util/TextConvert），不参与搜索匹配与屏蔽词匹配。
 *
 * ⚠ 这里**没有** 'auto'。自动档是 s58 加的第 4 档，但它不属于上面这个「与上游 enum 逐字对齐、
 * 且被词典方向直接读」的取值域 —— util/TextConvert 的 currentMode 只能装这三枚之一
 * （词典按方向装、cvt 按 currentMode 选表）。'auto' 必须在进引擎之前被 util/SystemLocale 的
 * resolveConvert 解成实档。存库侧允许存 'auto'，见 CONVERT_AUTO。
 */
export class ChineseConvertMode {
  /** 关闭（原文照显） */
  static readonly OFF: string = 'off';
  /** 转为简体中文 */
  static readonly SIMPLIFIED: string = 'simplified';
  /** 转为繁体中文 */
  static readonly TRADITIONAL: string = 'traditional';
}

/** 设置项的可读标签（选择器与摘要行共用，避免两处文案文案漂移）。 */
export class SettingLabels {
  /** 与 ReadDirection 取值顺序一一对应 */
  static readonly READ_DIRECTION: string[] = ['从左到右', '从右到左'];
  /** 与 ReadScrollMode 取值顺序一一对应（s13 第 6 条：更多页「阅读模式」行与选项菜单共用） */
  static readonly READ_SCROLL_MODE: string[] = ['横向翻页', '从上向下滚动'];
  /**
   * 简繁转换四档的可读标签（s58 加「自动」并置首 = 默认档）。
   * ⚠ 顺序变了 ⇒ 别再拿数组下标当语义读：前一档「关闭」现在在 [1] 位，
   * pages/SettingPage 的 convertSub 判「是不是关闭档」用的是 SettingCodes.CHINESE_CONVERT[1]，
   * 不是字面量 0。文案前三字照抄上游 zh_CN.i18n.json 的 chineseConvertMode。
   */
  static readonly CHINESE_CONVERT: string[] = ['自动', '关闭', '简体中文', '繁体中文'];
}

/** 与上面各档标签**同序**的存库码（选择器 index → 值、值 → 下标都查这一枚，别再写 if 链）。 */
export class SettingCodes {
  static readonly CHINESE_CONVERT: string[] =
    [CONVERT_AUTO, ChineseConvertMode.OFF, ChineseConvertMode.SIMPLIFIED, ChineseConvertMode.TRADITIONAL];
}

/** 1 MB / 1 GB 的字节数：容量档位一律用它乘出来，别写十亿级的裸数字（形似手机号，会被发布门禁的
 *  P1-PHONE 拦住，也让读代码的人先愣一下）。 */
const MB: number = 1048576;
const GB: number = 1024 * MB;

/**
 * 缓存上限的可选档位（s58 缓存管理页）。**数值与顺序逐字照抄上游**
 * Breeze/lib/page/setting/cache/cache_setting_page.dart 的 _cacheLimitLabels：
 * 512 MB / 1 GB（上游 @Default(1 GB)）/ 2 GB / 4 GB / 8 GB / 16 GB。
 * 存的是**字节数**不是下标（与自动阅读三项同一口径：存实际值，以后增删档位不作废老数据）。
 * ⚠ 4 GB 以上超出 int32：OHOS preferences 存的是 int64，ArkTS number 是 double，
 *   2^53 以内精确，所以这里可以直接存字节数，别改成 MB（换单位 = 换语义，老数据要重算）。
 */
export class CacheLimitOptions {
  /** 与 SettingLabels 一样：下标只在本表内自洽，别拿它当别处的下标读 */
  static readonly VALUES: number[] = [
    512 * MB, 1 * GB, 2 * GB, 4 * GB, 8 * GB, 16 * GB
  ];
  static readonly LABELS: string[] = ['512 MB', '1 GB', '2 GB', '4 GB', '8 GB', '16 GB'];
  /** 上游默认档（global_setting.dart:181 @Default(1073741824)） */
  static readonly DEFAULT: number = 1 * GB;

  /** 字节数 → 展示文案；不在档位表里（手改库/以后加档）也给得出人话，不甩一长串裸数字 */
  static labelOf(bytes: number): string {
    for (let i = 0; i < CacheLimitOptions.VALUES.length; i++) {
      if (CacheLimitOptions.VALUES[i] === bytes) {
        return CacheLimitOptions.LABELS[i];
      }
    }
    if (bytes >= GB) {
      return (bytes / GB).toFixed(1) + ' GB';
    }
    if (bytes >= MB) {
      return (bytes / MB).toFixed(0) + ' MB';
    }
    return bytes + ' B';
  }

  /** 合法档位表内的下限（脏数据回落用；0/负数/表外值一律落 DEFAULT） */
  static nearest(bytes: number): number {
    if (!Number.isFinite(bytes)) {
      return CacheLimitOptions.DEFAULT;
    }
    for (let i = 0; i < CacheLimitOptions.VALUES.length; i++) {
      if (CacheLimitOptions.VALUES[i] === bytes) {
        return bytes;
      }
    }
    return CacheLimitOptions.DEFAULT;
  }
}

/** 设置页展示用的运行时快照（不含敏感值，Cookie 只给条目数）。 */
export class UserSettingsSnapshot {
  userAgent: string = '';
  /** HttpClient 当前实际生效的 UA（未设置过 = 内置默认值） */
  effectiveUserAgent: string = '';
  readDirection: string = ReadDirection.LTR;
  tapToScroll: boolean = false;
  /** s13 第 6 条：阅读模式（pager / webtoon） */
  scrollMode: string = ReadScrollMode.PAGER;
  /** 简繁转换存档档（auto / off / simplified / traditional；auto 是 s58 新增的**默认**档） */
  chineseConvert: string = CONVERT_AUTO;
  cookieHostCount: number = 0;
}

export class UserSettings {
  /**
   * 阅读模式的配置键（s13 第 6 条）。
   * 为什么不放进 data/kv/PreferenceStore 的 PrefKeys：本轮写域只有三个文件，PrefKeys 在写域外，
   * 越界改它会与并行的改动撞车。键名按 PrefKeys 的口径取（短码、下划线、语义唯一），
   * 消费点只有本模块（读写）⇒ 与 PrefKeys 里那些「一处定义多处引用」的键等价。
   * 后续整理时可原样搬进 PrefKeys 并改成引用，值不得改（改值 = 作废老用户已存的档位）。
   */
  private static readonly KEY_SCROLL_MODE: string = 'reader_scroll_mode';
  /**
   * 简繁转换的配置键。同样不进 PrefKeys（写域外），键名照抄上游
   * global_setting.dart 里 ChineseConvertMode 的存档字段名 chineseConvertMode，
   * 值域也照抄（成员名字符串），这样同一份偏好在两端语义一致。值不得改。
   */
  private static readonly KEY_CHINESE_CONVERT: string = 'chineseConvertMode';
  /**
   * 自动阅读三项（五项轮新增，口径照抄上游 ReadSettingState：竖向间隔 / 横向间隔 / 竖向距离%）。
   * 存实际值不存档位下标 ⇒ 以后调界不作废老数据。非法值（0/负数）一律返 0 由消费方回落默认。
   */
  private static readonly KEY_AUTO_COL_MS: string = 'reader_auto_col_ms';
  private static readonly KEY_AUTO_PAGE_MS: string = 'reader_auto_page_ms';
  private static readonly KEY_AUTO_DIST_PCT: string = 'reader_auto_dist_pct';
  /**
   * s58 缓存管理页两枚键（照抄上游语义、不照抄键名）：上限字节数 + 是否自动清理。
   * 上游对应 global_setting.dart 的 cacheSizeLimit / autoCleanCache；我方不进 PrefKeys
   * 的理由与自动阅读三项相同 = PrefKeys 属 data 层写域，本模块只加自己的 private 键。
   */
  private static readonly KEY_CACHE_LIMIT: string = 'cache_limit_bytes';
  private static readonly KEY_CACHE_AUTO_CLEAN: string = 'cache_auto_clean';
  /** 阅读方向；非法值（老数据或手改库）一律回落默认 */
  static readDirection(): string {
    const v: string = PreferenceStore.getInstance().getString(PrefKeys.READ_DIRECTION, ReadDirection.LTR);
    return v === ReadDirection.RTL ? ReadDirection.RTL : ReadDirection.LTR;
  }

  static isRtl(): boolean {
    return UserSettings.readDirection() === ReadDirection.RTL;
  }

  /**
   * 方向的响应式副本键（AppStorage）：五项轮起阅读器内设置面板可直接改向，
   * 口径与 STORAGE_SCROLL_MODE 完全一致（键名与写入口只在本类一处，消费方别各自 setOrCreate）。
   */
  static readonly STORAGE_DIRECTION: string = 'readerDirection';

  /** 同步推方向副本（不落库） */
  static pushDirection(value: string): string {
    const v: string = value === ReadDirection.RTL ? ReadDirection.RTL : ReadDirection.LTR;
    AppStorage.setOrCreate<string>(UserSettings.STORAGE_DIRECTION, v);
    return v;
  }

  static async setReadDirection(value: string): Promise<void> {
    const v: string = UserSettings.pushDirection(value);
    await PreferenceStore.getInstance().putString(PrefKeys.READ_DIRECTION, v);
  }

  /**
   * 阅读模式（s13 第 6 条）：非法值（老数据、手改库、以后新增档位的旧版本）一律回落 pager，
   * 与 readDirection 同一套兜底口径 —— 兜底方向选「现役行为」，不让一次脏数据改变所有人的阅读方式。
   */
  static readScrollMode(): string {
    const v: string = PreferenceStore.getInstance().getString(UserSettings.KEY_SCROLL_MODE, ReadScrollMode.PAGER);
    return v === ReadScrollMode.WEBTOON ? ReadScrollMode.WEBTOON : ReadScrollMode.PAGER;
  }

  static isWebtoon(): boolean {
    return UserSettings.readScrollMode() === ReadScrollMode.WEBTOON;
  }

  /**
   * 档位的响应式副本键（AppStorage）：阅读器（view/reader/ReaderView）用 @StorageProp 加 @Watch
   * 订阅它 ⇒ 阅读器还在路由栈里时从「更多」页改档也能立刻翻档（TabContent 子组件不重跑
   * aboutToAppear 这条老口径在这里同样成立，靠版本号 push 是同一个套路）。
   * 键名与写入口只在本类一处，两个消费方都调 pushScrollMode，别各自 setOrCreate。
   */
  static readonly STORAGE_SCROLL_MODE: string = 'readerScrollMode';

  /** 同步推档位副本（不落库）：落库见 setScrollMode，两者顺序 = 先推再落，见 setScrollMode 注释 */
  static pushScrollMode(value: string): string {
    const v: string = value === ReadScrollMode.WEBTOON ? ReadScrollMode.WEBTOON : ReadScrollMode.PAGER;
    AppStorage.setOrCreate<string>(UserSettings.STORAGE_SCROLL_MODE, v);
    return v;
  }

  /**
   * 写档：先同步推 AppStorage 副本（界面立刻响应），再异步落库（重启才需要）。
   * 顺序反过来的话，库卡住的那几百毫秒里界面停在旧档 = 用户以为没点上会再点一次。
   * 落库失败不回滚界面：档位是纯展示偏好，「界面跟手、重启回落」比「界面卡住」好，
   * 失败由调用方 toast 或打日志（ReaderView 里打日志，更多页里 toast）。
   */
  static async setScrollMode(value: string): Promise<void> {
    const v: string = UserSettings.pushScrollMode(value);
    await PreferenceStore.getInstance().putString(UserSettings.KEY_SCROLL_MODE, v);
  }

  /**
   * 简繁转换**存档**档：s58 起默认 'auto'（跟随系统语言）。四档之外的值（老数据、手改库、
   * 别端写进来的陌生档）也回落 auto —— 兜底方向从「原文照显」改成「按系统语言推断」，
   * 是本轮用户裁定的默认档（"默认选择自动选项"）；判定本身对第三者语言输出 off，
   * 所以脏数据最坏结果是「不转换」，仍然不会乱改用户看到的字。
   * ⚠ 返回的是**存档档**，可能等于 'auto'，不能直接喂 TextConvert.setMode —— 要先过
   *    util/SystemLocale.resolveConvert 解成实档（冷启动点 pages/Index、切档点 pages/SettingPage）。
   */
  static readChineseConvert(): string {
    const v: string = PreferenceStore.getInstance()
      .getString(UserSettings.KEY_CHINESE_CONVERT, CONVERT_AUTO);
    if (v === ChineseConvertMode.SIMPLIFIED || v === ChineseConvertMode.TRADITIONAL
      || v === ChineseConvertMode.OFF) {
      return v;
    }
    return CONVERT_AUTO;
  }

  /**
   * 档位的响应式副本键（AppStorage）：写入口只在本类一处，消费方别各自 setOrCreate。
   * 注意转换结果的重绘不靠这个键 —— 词典是异步读入的，UI 需要的是「词典到货」信号，
   * 那条走 TextConvert.STORAGE_CONVERT_REV（util/TextConvert 里 bumpRev）。
   * 副本里存的是**存档档**（可能是 'auto'）：显示处要的是用户选的那档，不是推断结果。
   */
  static readonly STORAGE_CHINESE_CONVERT: string = 'chineseConvertMode';

  /** 同步推档位副本（不落库、不读词典、不解自动档） */
  static pushChineseConvert(value: string): string {
    let v: string = CONVERT_AUTO;
    if (value === ChineseConvertMode.SIMPLIFIED || value === ChineseConvertMode.TRADITIONAL
      || value === ChineseConvertMode.OFF) {
      v = value;
    }
    AppStorage.setOrCreate<string>(UserSettings.STORAGE_CHINESE_CONVERT, v);
    return v;
  }

  /**
   * 写档：先推副本再落库（顺序与 setScrollMode 同口径）。
   * 本方法刻意不 import TextConvert（依赖方向只能单向：TextConvert → UserSettings），
   * 读词典由调用方接手 —— 冷启动在 pages/Index 的 aboutToAppear，切档在设置页选择器里。
   */
  static async setChineseConvert(value: string): Promise<void> {
    const v: string = UserSettings.pushChineseConvert(value);
    await PreferenceStore.getInstance().putString(UserSettings.KEY_CHINESE_CONVERT, v);
  }

  /** 纵向滚动模式下点按是否翻一屏；横向翻页模式不受此项影响（点按恒翻页） */
  static tapToScroll(): boolean {
    return PreferenceStore.getInstance().getBool(PrefKeys.READER_TAP_TO_SCROLL, false);
  }

  /** 放大后点按平移的响应式副本键（五项轮，口径同 STORAGE_SCROLL_MODE / STORAGE_DIRECTION） */
  static readonly STORAGE_TAP_PAN: string = 'readerTapPan';

  /** 同步推平移档副本（不落库） */
  static pushTapPan(value: boolean): boolean {
    AppStorage.setOrCreate<boolean>(UserSettings.STORAGE_TAP_PAN, value);
    return value;
  }

  static async setTapToScroll(value: boolean): Promise<void> {
    const v: boolean = UserSettings.pushTapPan(value);
    await PreferenceStore.getInstance().putBool(PrefKeys.READER_TAP_TO_SCROLL, v);
  }

  /** 自动阅读：竖向滚动间隔 ms；0 = 未设置，消费方回落默认（上游默认 1600，界 300–5000） */
  static autoColIntervalMs(): number {
    const v: number = PreferenceStore.getInstance().getInt(UserSettings.KEY_AUTO_COL_MS, 0);
    return v > 0 ? v : 0;
  }

  /** 自动阅读：横向翻页间隔 ms；0 = 未设置（上游默认 3000，界 800–10000） */
  static autoPageIntervalMs(): number {
    const v: number = PreferenceStore.getInstance().getInt(UserSettings.KEY_AUTO_PAGE_MS, 0);
    return v > 0 ? v : 0;
  }

  /** 自动阅读：竖向每次滚动距离（视口高百分比）；0 = 未设置（上游默认 72，界 10–100） */
  static autoDistancePct(): number {
    const v: number = PreferenceStore.getInstance().getInt(UserSettings.KEY_AUTO_DIST_PCT, 0);
    return v > 0 ? v : 0;
  }

  static async setAutoColIntervalMs(ms: number): Promise<void> {
    await PreferenceStore.getInstance().putInt(UserSettings.KEY_AUTO_COL_MS, ms);
  }

  static async setAutoPageIntervalMs(ms: number): Promise<void> {
    await PreferenceStore.getInstance().putInt(UserSettings.KEY_AUTO_PAGE_MS, ms);
  }

  static async setAutoDistancePct(pct: number): Promise<void> {
    await PreferenceStore.getInstance().putInt(UserSettings.KEY_AUTO_DIST_PCT, pct);
  }

  // ---------------------------------------------------------- s58 缓存管理

  /**
   * 缓存上限（字节）；未设置或存了表外值都回落上游默认 1 GB。
   * 只放行档位表里的六个数（与 nearest 同一口径），所以「手改库改成 3GB」不会
   * 让淘汰逻辑去追一个界面上根本选不到的目标。
   */
  static cacheLimitBytes(): number {
    const v: number = PreferenceStore.getInstance().getInt(UserSettings.KEY_CACHE_LIMIT, CacheLimitOptions.DEFAULT);
    return CacheLimitOptions.nearest(v);
  }

  /**
   * 写上限：先落库再返回。与 setUserAgent 同一条理由 —— 先改内存再落库，
   * 一旦落库失败就是「本次生效、重启又变回去」，比不生效更难查。
   * 不落 AppStorage 副本：这枚值只有缓存页与淘汰逻辑自己读，没有 UI 需要即时响应。
   */
  static async setCacheLimitBytes(bytes: number): Promise<void> {
    await PreferenceStore.getInstance().putInt(UserSettings.KEY_CACHE_LIMIT, CacheLimitOptions.nearest(bytes));
  }

  /** 是否自动清理缓存（上游 autoCleanCache 默认 true）；关掉 = 淘汰整条链路空转 */
  static cacheAutoClean(): boolean {
    return PreferenceStore.getInstance().getBool(UserSettings.KEY_CACHE_AUTO_CLEAN, true);
  }

  static async setCacheAutoClean(on: boolean): Promise<void> {
    await PreferenceStore.getInstance().putBool(UserSettings.KEY_CACHE_AUTO_CLEAN, on);
  }

  /**
   * 数值偏好的通用钳位（五项轮）：脏数据（手改库 / 老版本越界值 / NaN）一律回落 def，
   * 落在界内才放行。消费方是阅读器读自动阅读三项的地方 —— 间隔被打成 0 会让自动阅读
   * 变成死循环，所以宁可用默认值也不能原样放行。
   */
  static clampInt(value: number, min: number, max: number, def: number): number {
    if (!Number.isFinite(value)) {
      return def;
    }
    const v: number = Math.round(value);
    if (v < min || v > max) {
      return def;
    }
    return v;
  }

  /** 已存的 UA 原文；空串 = 从未设置过，走 HttpClient 内置默认 */
  static userAgent(): string {
    return PreferenceStore.getInstance().getString(PrefKeys.USER_AGENT, '');
  }

  /**
   * 写 UA：trim 后空串 = 删除键（恢复内置默认 UA），非空 = 立即生效。
   * 先落库再改内存：反过来会出现「本次生效、重启又变回去」的漂移，比不生效更难查。
   * 注意 HttpClient.setUserAgent 对空串是不覆盖，所以清空必须走 PreferenceStore.remove。
   */
  static async setUserAgent(value: string): Promise<void> {
    const v: string = value.trim();
    if (v.length === 0) {
      await PreferenceStore.getInstance().remove(PrefKeys.USER_AGENT);
      HttpClient.getInstance().setUserAgent(DEFAULT_UA);
      return;
    }
    await PreferenceStore.getInstance().putString(PrefKeys.USER_AGENT, v);
    HttpClient.getInstance().setUserAgent(v);
  }

  /** 设置页一次性读取（偏好层没初始化时自然回落默认值，不外抛） */
  static snapshot(cookieHostCount: number): UserSettingsSnapshot {
    const s: UserSettingsSnapshot = new UserSettingsSnapshot();
    s.userAgent = UserSettings.userAgent();
    s.effectiveUserAgent = HttpClient.getInstance().getUserAgent();
    s.readDirection = UserSettings.readDirection();
    s.tapToScroll = UserSettings.tapToScroll();
    s.scrollMode = UserSettings.readScrollMode();
    s.chineseConvert = UserSettings.readChineseConvert();
    s.cookieHostCount = cookieHostCount;
    return s;
  }
}