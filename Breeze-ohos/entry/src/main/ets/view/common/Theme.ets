/**
 * 职责：Breeze 鸿蒙端全局设计 Token（颜色 / 尺寸 / 安全区键名），全项目唯一来源。
 * 依赖：无（纯常量与纯函数，禁止在此引用组件或数据层）。
 * 对应 Flutter：lib/config/theme/* 与各页面内的 ThemeData / MediaQuery 尺寸。
 * 规范：HarmonyOS 设计系统色板 —— 品牌蓝 #0A59F7、警告 #ED6F21、成功 #64BB5C、错误 #E84026。
 * 深色模式：组件声明 @StorageProp('isDark') isDark，再调用 Theme.xxx(isDark) 解析出具体色值。
 */

export class Theme {
  // ---------------- 品牌与语义色 ----------------
  /** 品牌蓝：选中态、主按钮、可点击文字 */
  static readonly brand: string = '#0A59F7';
  /** 品牌蓝按下态（约 -15% 亮度） */
  static readonly brandPressed: string = '#0846C4';
  /** 警告 */
  static readonly warning: string = '#ED6F21';
  /** 成功 */
  static readonly success: string = '#64BB5C';
  /** 错误 */
  static readonly error: string = '#E84026';

  // ---------------- 浅色模式 ----------------
  /** 页面背景 */
  static readonly bg: string = '#F1F3F5';
  /** 卡片 / 顶栏 / 底栏背景 */
  static readonly card: string = '#FFFFFF';
  /** 主文字 */
  static readonly textPrimary: string = '#182431';
  /** 次文字（主文字 40% 透明度） */
  static readonly textSecondary: string = '#66182431';
  /** 三级文字（主文字 30%） */
  static readonly textTertiary: string = '#4D182431';
  /** 分割线（主文字 10%） */
  static readonly divider: string = '#1A182431';
  /** 底栏未选中（主文字 60%） */
  static readonly tabUnselected: string = '#99182431';
  /** 输入框 / 占位块底色（主文字 5%） */
  static readonly fill: string = '#0D182431';
  /** 图片占位底色 */
  static readonly coverPlaceholder: string = '#E5E8EA';
  /** 阅读器 / 遮罩 */
  static readonly scrim: string = '#99000000';
  static readonly white: string = '#FFFFFF';
  /** 全透明（re-ui：给"未选中就不画"的衬底用；写常量而不是 '#00000000' 字面量，过 R003 token 校验） */
  static readonly transparentFill: string = '#00000000';
  static readonly black: string = '#000000';

  // ---------------- 深色模式 ----------------
  static readonly dBg: string = '#000000';
  static readonly dCard: string = '#1C1C1E';
  static readonly dTextPrimary: string = '#E5E5E5';
  static readonly dTextSecondary: string = '#99E5E5E5';
  static readonly dTextTertiary: string = '#66E5E5E5';
  static readonly dDivider: string = '#33FFFFFF';
  static readonly dTabUnselected: string = '#99E5E5E5';
  static readonly dFill: string = '#1AFFFFFF';
  static readonly dCoverPlaceholder: string = '#2C2C2E';

  // ---------------- 深 / 浅解析（组件里统一走这里） ----------------
  static background(isDark: boolean): string {
    return isDark ? Theme.dBg : Theme.bg;
  }

  static cardColor(isDark: boolean): string {
    return isDark ? Theme.dCard : Theme.card;
  }

  static text1(isDark: boolean): string {
    return isDark ? Theme.dTextPrimary : Theme.textPrimary;
  }

  static text2(isDark: boolean): string {
    return isDark ? Theme.dTextSecondary : Theme.textSecondary;
  }

  static text3(isDark: boolean): string {
    return isDark ? Theme.dTextTertiary : Theme.textTertiary;
  }

  static dividerColor(isDark: boolean): string {
    return isDark ? Theme.dDivider : Theme.divider;
  }

  static tabUnselectedColor(isDark: boolean): string {
    return isDark ? Theme.dTabUnselected : Theme.tabUnselected;
  }

  static fillColor(isDark: boolean): string {
    return isDark ? Theme.dFill : Theme.fill;
  }

  static coverColor(isDark: boolean): string {
    return isDark ? Theme.dCoverPlaceholder : Theme.coverPlaceholder;
  }

  // ---------------- 悬浮底栏 / 材质回退（三档降级链的坑3） ----------------
  /**
   * 无材质档（tier=0）与「材质未生效」时胶囊的**不透明等价底色**。
   * 规范 §8：材质不可用时绝不允许透明胶囊叠在列表上（不可读）。
   * 取 card 色 + 95% alpha（#F2），保证即使下方有内容也几乎不透出。
   */
  static capsuleFallback(isDark: boolean): string {
    return isDark ? '#F21C1C1E' : '#F2FFFFFF';
  }

  /**
   * 悬浮底栏上方渐变遮罩色（规范 §8「渐变层比内容顶边高 16vp」）。
   * ArkUI 会把它做成「透明 → maskColor」的渐变，故取页面背景色本身，
   * 这样列表滚入底栏下方时是淡出到背景，而不是淡出到白/黑块。
   */
  static maskColorFor(isDark: boolean): string {
    return isDark ? Theme.dBg : Theme.bg;
  }

  // ============ re-ui 新增：品牌衍生、卡片描边、光晕与渐变端点 ============
  /**
   * 深色档品牌蓝。依据官方 design.color 的 font_emphasize 令牌
   * （浅色 ff0a59f7 / 深色 ff317af7）：同一语义色在深色档必须换值，
   * 直接把 #0A59F7 压在纯黑上会发闷 —— 这是旧版深色档整体发灰的成因之一。
   */
  static readonly brandOnDark: string = '#317AF7';

  /** 品牌色按明暗解析（新界面一律走这里，不再直读 Theme.brand） */
  static brandOf(isDark: boolean): string {
    return isDark ? Theme.brandOnDark : Theme.brand;
  }

  /** 品牌淡底 8% / 14%：图标托盘、未选中胶囊、次级按钮底 */
  static brandTint(isDark: boolean): string {
    return isDark ? '#24317AF7' : '#140A59F7';
  }

  /** 品牌淡底强档 14% / 20%：选中行、进度条底 */
  static brandTintStrong(isDark: boolean): string {
    return isDark ? '#33317AF7' : '#240A59F7';
  }

  /** 图标托盘底（分组菜单 / 三态占位的圆形托盘） */
  static trayColor(isDark: boolean): string {
    return isDark ? '#22317AF7' : '#1A0A59F7';
  }

  /**
   * 卡片描边（0.5vp）。旧版卡片只靠色差分开，深色档卡片 #1C1C1E 压在纯黑底上
   * 几乎没有边界 ⇒ 补一道极淡描边。
   * ★ 互斥铁律：描边只画在「不走 systemMaterial 的分支」上
   *   （systemMaterial 与 backgroundColor、borderColor、borderWidth、shadow 互斥）。
   */
  static strokeCard(isDark: boolean): string {
    return isDark ? '#1AFFFFFF' : '#14182431';
  }

  /** 卡片投影色（同样只在非材质档使用） */
  static shadowCard(isDark: boolean): string {
    return isDark ? '#66000000' : '#14000000';
  }

  /** 环境光晕：品牌蓝一层 */
  static haloBrand(isDark: boolean): string {
    return isDark ? '#30317AF7' : '#240A59F7';
  }

  /** 环境光晕：暖橙二层（与品牌蓝错开色相，避免整屏一片蓝） */
  static haloWarm(isDark: boolean): string {
    return isDark ? '#20ED6F21' : '#18E08A38';
  }

  /**
   * 错误态托盘底（re-ui 二轮）：替代原先那圈 radialGradient 暖色光晕。
   * 光晕在真机上会连成一片可见色块（用户报的缺陷①），所以错误态也改成**确定的实底圆盘**。
   */
  static trayWarm(isDark: boolean): string {
    return isDark ? '#26ED6F21' : '#1AED6F21';
  }

  /** 光晕收边端点：必须同色相渐隐到 0，直接渐隐到 #00000000 会发灰（re-ui 二轮起无调用点，保留备查） */
  static haloBrandOut(): string {
    return '#00317AF7';
  }

  static haloWarmOut(): string {
    return '#00ED6F21';
  }

  /**
   * 英雄渐变（选中胶囊、空态托盘、榜单前三序号底）。
   * ★ linearGradient 的 angle 不在可动画属性表里（旧版踩过：套 animateTo 会硬跳），
   *   所以这些渐变只做静态装饰，不参与任何动画。
   */
  static heroGrad(isDark: boolean): Array<[ResourceColor, number]> {
    return isDark
      ? [['#317AF7', 0.0], ['#5C9BFF', 1.0]] as Array<[ResourceColor, number]>
      : [['#0A59F7', 0.0], ['#4D8BFF', 1.0]] as Array<[ResourceColor, number]>;
  }

  /** 封面底部压暗层（书名或进度压在封面上时的可读层） */
  static coverScrim(): Array<[ResourceColor, number]> {
    return [['#00000000', 0.42], ['#73000000', 1.0]] as Array<[ResourceColor, number]>;
  }

  /**
   * 页面根背景"氛围光"渐变（re-ui）：三张一级页共用同一条，切页签底色连续。
   * ★ 首档必须与页面底色同色（浅色给不透明 #F1F3F5，深色给全透明 = 露出底下的 #000000），
   *   品牌光带从 12% 处才起。原因：公共顶栏是**压在页面之上的一行**（不是浮层），
   *   它在滚动进度 0 时是透明/玻璃，露出的是 Index 列的纯底色；若渐变第一档就带品牌色，
   *   顶栏下沿会出现一道横向"亮度接缝" —— 与用户明确否掉的「明显分割线」同一个观感来源。
   *   光带完整落在页面内部（12% 最亮 → 52% 回底色）就既有了层次又不会切出一道边。
   * ★ 只写在页面根节点，不写在滚动内容上（写在内容上会随滚动跑，光就"漂"了）。
   *
   * ★★ re-ui 二轮：**已停用**（三个一级页的调用点全部摘除）。真机浅色档在这条渐变的
   *    峰值区间拍出横贯全宽的蓝色带（#AFC7F7 vs 两侧 #F2F3F5），深色档拍出蓝雾，
   *    用户判为"背景不明原因的蓝色区块"。函数体留着只为万一要复用时有取色参考，
   *    **不要再往任何根节点上接**。
   */
  static ambientGrad(isDark: boolean): Array<[ResourceColor, number]> {
    if (isDark) {
      return [['#00000000', 0.0], ['#22317AF7', 0.12], ['#00000000', 0.52], ['#00000000', 1.0]] as Array<[ResourceColor, number]>;
    }
    return [['#FFF1F3F5', 0.0], ['#240A59F7', 0.12], ['#0A0A59F7', 0.32], ['#FFF1F3F5', 0.52], ['#FFF1F3F5', 1.0]] as Array<[ResourceColor, number]>;
  }

  /**
   * 磨砂卡片底（配 backgroundBlurStyle 用）。透明度刻意压到 80% / 70%：
   * 再高就看不出磨砂、再低会让下方列表文字透上来干扰可读性。
   * ★ 只与 backgroundBlurStyle 搭配，**不与 systemMaterial 同时出现**（互斥铁律）。
   */
  static cardFrost(isDark: boolean): string {
    return isDark ? '#B31C1C1E' : '#CCFFFFFF';
  }

  /** 胶囊/次级按钮底（比 fill 略实，用于未选中的图源 chip、工具胶囊） */
  static chipBg(isDark: boolean): string {
    return isDark ? '#26FFFFFF' : '#1A182431';
  }

  /** 半透明顶栏底（材质不可用时的磨砂顶栏） */
  static barFrost(isDark: boolean): string {
    return isDark ? '#CC000000' : '#CCFFFFFF';
  }

  /** 半透明卡片底（配合 backgroundBlurStyle 做磨砂；材质档不用它，材质与填充互斥） */
  static cardTrans(isDark: boolean): string {
    return isDark ? '#E81C1C1E' : '#F2FFFFFF';
  }

  /** 卡片实底渐隐（三态托盘外圈、列表尾部的柔和收口） */
  static fadeToBg(isDark: boolean): Array<[ResourceColor, number]> {
    return isDark
      ? [['#00000000', 0.0], ['#FF000000', 1.0]] as Array<[ResourceColor, number]>
      : [['#00F1F3F5', 0.0], ['#FFF1F3F5', 1.0]] as Array<[ResourceColor, number]>;
  }
}

export class Dim {
  // ---------------- 顶栏 ----------------
  /**
   * 顶栏行高 56vp（不含状态栏避让）。
   * 依据：华为 titlebar 规范 / OpenHarmony Navigation 小标题模式——
   * "从 API version 12 开始，该模式下标题栏高度为 56vp"
   * 来源：https://gitee.com/openharmony/docs/blob/master/zh-cn/application-dev/reference/apis-arkui/arkui-ts/ts-basic-components-navigation.md
   */
  static readonly topBarH: number = 56;
  /** 顶栏主标题 20fp / Medium（华为 titlebar 主标题规范） */
  static readonly topBarTitle: number = 20;
  /** 返回图标 24vp */
  static readonly backIcon: number = 24;
  /** 返回按钮点击热区 40x40vp */
  static readonly backHit: number = 40;

  // ---------------- 底栏（华为 BottomTab 规范） ----------------
  /** 底栏内容高度（不含导航条避让） */
  static readonly bottomBarH: number = 56;
  /** 页签图标 24vp */
  static readonly tabIcon: number = 24;
  /** 页签文字 10fp */
  static readonly tabText: number = 10;
  /** 图标与文字间距 2vp */
  static readonly tabGap: number = 2;
  /** 页签点击热区下限 48vp */
  static readonly tabHitMin: number = 48;
  /** 页签数下限 / 上限（华为规范：2~5，通用建议 3~5） */
  static readonly minTabs: number = 3;
  static readonly maxTabs: number = 5;
  /**
   * 底部安全区追加上限 20vp。
   * 华为元服务 UX 上架标准：系统导航条已预留安全边距，页签栏与导航条直接贴合对齐即可；
   * 避让间距超过 20vp 属空间浪费，因此对 getWindowAvoidArea 的 bottomRect 做上限收敛。
   */
  static readonly navAvoidMax: number = 20;

  // ---------------- 悬浮胶囊底栏（换层不变的 Token） ----------------
  /**
   * 胶囊高度 56vp。
   * 依据：华为 BottomTab UX 规范 §2/§7「悬浮式默认 56vp」（平铺式才是 48vp），
   * 且 §2 明确「控件默认避让导航条」⇒ 本值**不再**手工追加 bottomSafe（修 D3）。
   */
  static readonly floatingBarH: number = 56;
  /** 胶囊距屏幕底边 16vp（barBottomMargin，不含导航条避让——控件自动避让） */
  static readonly floatingBarBottom: number = 16;
  /** 胶囊距左右边 16vp（barSideMargin） */
  static readonly floatingBarSide: number = 16;
  /** 5 页签时的胶囊最大宽 360vp（规范 §7：≥5 页签上限 360vp） */
  static readonly floatingBarMaxWidth5: number = 360;
  /** 内容区底部预留 = 胶囊距底 + 胶囊高（C6-④ 各页 Scroll/Grid 用它补 padding，V15） */
  static readonly contentBottomReserve: number = 16 + 56;
  /** 渐变遮罩比内容顶边高出 16vp（规范 §8） */
  static readonly floatingMaskExtra: number = 16;

  // ---------------- 通用 ----------------
  static readonly pagePadding: number = 16;
  static readonly radius: number = 12;
  static readonly coverRadius: number = 8;
  /** 列表行高（发现 / 榜单 / 搜索结果） */
  static readonly listItemH: number = 72;
  /** 菜单行高（我的 / 更多） */
  static readonly menuItemH: number = 56;
  static readonly icon: number = 24;
  static readonly iconSm: number = 16;
  /** re-ui：三态托盘里符号的尺寸（图标尺寸不属于文字 15 级阶梯，落在 Dim 里才不会被 R023 当魔法字号） */
  static readonly iconTray: number = 32;
  /** re-ui：顶栏搜索符号尺寸（沿用旧版观感的 21，抽成常量） */
  static readonly iconSearch: number = 21;
  static readonly gridGap: number = 12;
  /** 页内工具条高 */
  static readonly toolbarH: number = 48;
  /** 书架封面宽高比 3:4 */
  static readonly coverRatio: number = 3 / 4;
  /** 书架网格列数（手机竖屏） */
  static readonly shelfColumns: number = 3;
}

/**
 * re-ui 字号 / 字重令牌。取值逐条抄 HarmonyOS 官方 design.font 的**手机档**：
 *  - Display 系 Light、Title 系 Bold、Subtitle 系 Medium、Body_M/S 与 Caption 系 Regular/Medium
 *  - Title_S 20 = 顶栏主标题（与 Dim.topBarTitle 同值，保留 Dim 不动以免动到既有 13 个调用点）
 * 规范 R003/R024：页面里不许出现魔法字号，一律引这里的常量。
 */
export class Type {
  /** Title_S 20 / Bold —— 顶栏与页面主标题 */
  static readonly titleS: number = 20;
  static readonly titleSWeight: FontWeight = FontWeight.Bold;
  /** Title_M 24 / Bold —— 英雄区大标题（仅空态与详情头图用） */
  static readonly titleM: number = 24;
  static readonly titleMWeight: FontWeight = FontWeight.Bold;
  /** Subtitle_L 18 / Medium —— 卡片区标题 */
  static readonly subtitleL: number = 18;
  static readonly subtitleLWeight: FontWeight = FontWeight.Medium;
  /** Subtitle_M 16 / Medium —— 分组内一级项 */
  static readonly subtitleM: number = 16;
  static readonly subtitleMWeight: FontWeight = FontWeight.Medium;
  /** Subtitle_S 14 / Medium —— 强调正文、按钮 */
  static readonly subtitleS: number = 14;
  static readonly subtitleSWeight: FontWeight = FontWeight.Medium;
  /** Body_M 14 / Regular —— 正文 */
  static readonly bodyM: number = 14;
  static readonly bodyMWeight: FontWeight = FontWeight.Regular;
  /** Body_S 12 / Regular —— 辅助文字（书名、副标题） */
  static readonly bodyS: number = 12;
  static readonly bodySWeight: FontWeight = FontWeight.Regular;
  /** Caption_L 12 / Medium —— 分组标题、角标 */
  static readonly captionL: number = 12;
  static readonly captionLWeight: FontWeight = FontWeight.Medium;
  /** Caption_M 10 / Medium —— 页签文字（与 Dim.tabText 同值） */
  static readonly captionM: number = 10;
}

/**
 * re-ui 间距令牌（4 的倍数为主，8 为最小节奏）。
 * 规范 V03：间距必须成组，同一屏内不许出现无来源的散装数值。
 */
export class Gap {
  static readonly none: number = 0;
  static readonly xs: number = 4;
  static readonly sm: number = 8;
  static readonly md: number = 12;
  static readonly lg: number = 16;
  static readonly xl: number = 24;
  static readonly xxl: number = 32;
  /** 分组标题上间距（比 lg 大一档，让分组成为视觉块） */
  static readonly group: number = 20;
  /** 网格行距 */
  static readonly row: number = 18;
}

/** re-ui 圆角令牌（规范 V04：同一层级同一圆角） */
export class Rad {
  /** 图片、封面、小胶囊 */
  static readonly sm: number = 8;
  /** 列表项内的小托盘 */
  static readonly md: number = 12;
  /** 卡片（比分组圆角小一档） */
  static readonly card: number = 16;
  /** 分组卡片、弹层 */
  static readonly lg: number = 20;
  /** 托盘圆（配合 size/2 使用的那一档：图标托盘 40、圆形按钮 40） */
  static readonly circle: number = 20;
  /** 大胶囊（按钮、胶囊条） */
  static readonly pill: number = 999;
}

/**
 * AppStorage 键名（跨组件共享，EntryAbility 与各页面都按此写入/读取）：
 *  - 'topSafeHeight'    状态栏避让高度（vp），来自 AvoidAreaType.TYPE_SYSTEM 的 topRect
 *  - 'bottomSafeHeight' 导航条避让高度（vp），来自 AvoidAreaType.TYPE_NAVIGATION_INDICATOR 的 bottomRect（已收敛到 20vp）
 *  - 'isDark'           深色模式开关
 */
export class AppKeys {
  static readonly topSafe: string = 'topSafeHeight';
  static readonly bottomSafe: string = 'bottomSafeHeight';
  static readonly isDark: string = 'isDark';
  /**
   * 顶栏滚动响应进度（0–1），由五个内容页的滚动容器写入、BreezeTopBar 消费（C5/C6-①）。
   * 0 = 顶栏完全透明无分隔线；1 = 实底 + 0.5 分隔线。
   */
  static readonly topBarProgress: string = 'topBarProgress';
  /**
   * s126（用户 m00870 缺陷①②）：书架管理态的跨组件口径。**唯一写入方 = BookshelfPage**，
   * 读方 = pages/Index.ets（① 顶栏在管理态期间强制实底，不再走透明材质；② 返回手势归谁）。
   * 为什么不把 `editing` 本身搬进 AppStorage：@StorageProp 是「外部→组件」单向，
   * 组件内写回不会回传，@StorageLink 本仓零先例 ⇒ 沿用本仓既有的「@StorageProp + @Watch 信号」
   * 套路（同 shelfRevision / cacheRevision / readerRetryKey），只是方向反过来用。
   */
  static readonly shelfManaging: string = 'shelfManaging';
  /**
   * s126 缺陷②：外部（Index 的 onBackPress）请求退出管理态的**自增信号**。
   * 用自增数而不是布尔：连续两次「返回退管理态」之间没有复位窗口，布尔会在第二次失效。
   */
  static readonly shelfManageExitReq: string = 'shelfManageExitReq';
}
