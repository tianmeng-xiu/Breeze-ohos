/**
 * 职责：全应用公共顶栏（沉浸式自适应 + **滚动响应**）。左返回 + 单行标题 + 可选右侧文字动作。
 * 依赖：Theme/Dim（./Theme）、SafeAreaUtil（./SafeArea）、Material（./Material）、@kit.AbilityKit。
 * 对应 Flutter：各页面 Scaffold(appBar: AppBar(...))，如 lib/page/bookshelf/view/bookshelf_page.dart、
 *              lib/page/discover/view/discover_page.dart 的 AppBar。
 * 关键：EntryAbility 已 setWindowLayoutFullScreen(true)，顶栏自行追加状态栏高度（AppStorage 'topSafeHeight'），
 *      不写死 24vp；页面挂载时兜底重测一次避让区（EntryAbility 未写入时也能正确避让）。
 * 尺寸依据（华为 titlebar 规范）：行高 56vp、主标题 20fp Medium、返回图标 24vp、返回热区 40x40vp。
 * 来源（OpenHarmony 官方组件文档 titleMode=Mini）："从 API version 12 开始，该模式下标题栏高度为 56vp"
 *   https://gitee.com/openharmony/docs/blob/master/zh-cn/application-dev/reference/apis-arkui/arkui-ts/ts-basic-components-navigation.md
 *   （华为 doccenter UX 设计页为 SPA，抓不到正文；数值按上述规范与实机走查确定。）
 *
 * ===== 滚动响应 =====
 * 新增 @Prop scrollProgress（0–1，由五个内容页的滚动容器写入 AppStorage 'topBarProgress' 后传入）：
 *   0 → 完全透明、无分隔线（页面内容与顶栏融合，玻璃档此时生效）
 *   1 → 实底 cardColor + 0.5 分隔线
 * ⚠ 风险 R6（SDK 声明原话）：systemMaterial 与 backgroundColor、border、shadow 系列互斥 ⇒
 *   只在「非玻璃档」给实底色，玻璃档一律传 Color.Transparent，两者不同时出现真实取值。
 * 进度是连续量（跟手），故不套 animateTo；仅标题文字用 .transition 做淡切（A5 180ms）。
 */

import { common } from '@kit.AbilityKit';
import { Theme, Dim, Type, Gap, Rad } from './Theme';
import { SafeAreaUtil } from './SafeArea';
import { SurfaceMaterial } from './Material';
import { TextConvert } from '../../util/TextConvert';
import { Anim } from './Anim';

@Component
export struct BreezeTopBar {
  /** 标题（单行，超长省略） */
  @Prop title: string = '';
  /** 是否显示返回箭头 */
  @Prop showBack: boolean = false;
  /** 右侧文字动作；空串表示不显示 */
  @Prop actionText: string = '';
  /**
   * 右侧是否显示搜索图标（需求 1，用户 m05810：「收敛发现页搜索栏，收到右上方与发现齐平，
   * 缩为一个单独的搜索图标，点击进入搜索页」）。五个一级页的顶栏由 pages/Index.ets 统一提供，
   * 所以这个开关只能长在顶栏组件上，由各页通过 Index 传。
   */
  @Prop showSearch: boolean = false;
  /** 滚动进度 0–1：0=透明无分隔线，1=实底+分隔线（介于中间按比例给分隔线不透明度） */
  @Prop scrollProgress: number = 1;
  /**
   * s11 第 7 条（用户 11-12 16:15 report 第 7 条「统一搜索页上下配色」）：
   * 打开后实底档底色从 cardColor 换成页面底色 Theme.background，与页面根容器同一个令牌
   * ⇒ 顶栏与下方不再「一白一灰」两块皮。
   * 默认 false = 其余页面行为逐字节不变（本轮口径 = 只统一搜索页，不动全局顶栏）。
   * 影响面：只有显式传 true 的调用点会变。
   * ★s127（用户 m00271 批次回传缺陷②「未打开管理界面、书架本身向下滑时页面上方和书架本身颜色
   * 不一样」）后**本仓 13 个调用点已全部传 true**（实测 grep `BreezeTopBar({` = 13）：另外 12 枚路由页
   * 按 s11 裁定本就传，最后漏传的一枚就是 pages/Index.ets（三个一级页所在的路由根页）⇒ 一级页滚动过
   * 斜坡后顶栏切实底 cardColor（浅色档纯白）压在 Theme.background（浅色档浅灰）的页面根上 = 一条白带。
   * 现在全应用实底档同源，
   * 本 Prop 事实上恒真；保留开关是为了「万一将来要退回传统浮起顶栏」还留一条路。
   * 与 R6 无冲突：只替换实底档的取值，玻璃档仍走 systemMaterial 那条路。
   */
  @Prop flatBackground: boolean = false;
  /**
   * s126 缺陷①（用户 m00870「长按进管理态后，管理条上下都比它本身更白，脱节；向下滚动后才恢复一致」）：
   * 打开后**强制走实底档**，即使滚动进度 < 0.5 也不再上玻璃材质。
   * 根因：未滚动时本顶栏是「透明 + THIN 磨砂」（useGlass 那条路），而它下面贴的那条管理态操作条
   * 是自己的不透明实底 ⇒ 顶部出现「磨砂一段 + 实底一段」两块皮；滚起来后本顶栏切到实底
   * ⇒ 两段同色 ⇒ 「滚动后才一致」。要消除脱节，管理态期间必须由本组件给出**不透明的页面底色**
   * （= flatBackground + forceSolid 两个开关同时打开），而不是靠材质透底。
   * 默认 false = 其余页面/其余状态逐字节不变（只有显式传 true 的调用点受影响）。
   */
  @Prop forceSolid: boolean = false;
  /** 返回回调（默认 router.back 由调用方决定） */
  onBack: () => void = () => {};
  /** 右侧动作回调 */
  onAction: () => void = () => {};
  /** 搜索图标回调 */
  onSearch: () => void = () => {};

  /** 状态栏避让高度（vp），由 EntryAbility / SafeAreaUtil 写入 */
  @StorageProp('topSafeHeight') topSafe: number = 0;
  @StorageProp('isDark') isDark: boolean = false;
  /**
   * 简繁转换版本号：util/TextConvert 在词典就绪或切档后 bumpRev 自增它。
   * 词典是异步读入的，就绪那一刻 title 这个 @Prop 没变、只有这个数变了 ⇒
   * 本组件必须观察它（V1 的刷新粒度是组件：观察的状态变量一变，build 整段重跑，
   * 标题这行才会重新求值）。声明了不用即可生效，与 DetailPage 里
   * @StorageProp('shelfRevision') 驱动 TabContent 重读是同一套路。
   */
  @StorageProp('textConvertRev') cvtRev: number = 0;

  /** 显示文案过一遍简繁转换（只改显示，不参与搜索匹配与屏蔽词匹配）。 */
  private cvtShow(raw: string): string {
    const rev: number = this.cvtRev;
    if (rev <= 0) {
      // 本进程还没就绪过词典也没切过档 = 首帧，原样给，连表都不查
      return raw;
    }
    return TextConvert.getInstance().cvt(raw);
  }

  aboutToAppear(): void {
    // 兜底：若 EntryAbility 还没写入，这里补测一次（幂等，不会覆盖已有正确值）
    SafeAreaUtil.sync(getContext(this) as common.UIAbilityContext);
  }

  /** 归一化进度，防外部传越界 */
  private p(): number {
    const v: number = this.scrollProgress;
    if (v <= 0) {
      return 0;
    }
    if (v >= 1) {
      return 1;
    }
    return v;
  }

  /**
   * 是否走玻璃档：运行时支持材质（tier>=1）且还没滚起来（进度 < 0.5）。
   * 滚起来后切实底，保证长列表在顶栏下的文字可读。
   */
  private useGlass(): boolean {
    // s126 缺陷①：forceSolid 打开 = 管理态这类「顶栏下面还贴一条自绘操作条」的场景，
    // 材质透底会让两段底色不同源 ⇒ 直接钉死实底档（滚动前后都不跳）。
    if (this.forceSolid) {
      return false;
    }
    return SurfaceMaterial.hasMaterial() && this.p() < 0.5;
  }

  /** 实底档底色：默认卡片色（浮在内容之上的传统顶栏）；flatBackground 打开后与页面底色同令牌 */
  private solidBg(): string {
    return this.flatBackground ? Theme.background(this.isDark) : Theme.cardColor(this.isDark);
  }

  // ============ re-ui：图标按钮的圆形衬底与按压态 ============
  /**
   * 常态衬底色。旧版两个图标按钮是"裸图标"，没有可点范围的暗示；
   * 这里给一层极淡圆形衬底（Theme.fill = 5%/10% 中性），点起来才有"这是个按钮"的反馈。
   */
  private discNormal(): string {
    return Theme.fillColor(this.isDark);
  }


  // re-ui 明确**不加**顶栏分隔线：上一版就是因为在实底顶栏下画了一条线被用户否掉
  // （「不要明显分割线」），实底与页面底色本身有色差，够分离了。

  build() {
    Column() {
      Row() {
        if (this.showBack) {
          // 返回：24vp 图标 / 40x40vp 热区
          // s117：自绘 Path 撤下（用户回传 = 「图示不合理，比例要正确」）。旧写法 24 盒里曲线只占
          // x∈[7.5,15.5] × y∈[5,19]，又小又窄且 x 中心 11.5 ≠ 12 ⇒ 真机看着偏左、比系统返回小一圈。
          // 换成官方符号 chevron_left（与本仓 RowChevron 的 chevron_right 同一符号体系，名字已在
          // openharmony/ets/build-tools/ets-loader/sysResource.js 核实 = 125832663；写错会报
          // 10903329 Unknown resource name）。矢量符号的几何由系统排版，比例天然正确。
          Stack() {
            SymbolGlyph($r('sys.symbol.chevron_left'))
              .fontSize(Dim.backIcon)
              .fontColor([Theme.text1(this.isDark)])
              .renderingStrategy(SymbolRenderingStrategy.SINGLE)
          }
          .width(Dim.backHit)
          .height(Dim.backHit)
          .accessibilityText('返回')
          .borderRadius(Rad.circle)
          .backgroundColor(this.discNormal())
          //   （给了 normal 就会盖掉常态底，圆形衬底直接消失）
          .clickEffect({ level: ClickEffectLevel.LIGHT })
          .onClick(() => {
            this.onBack();
          })
        }

        Text(this.cvtShow(this.title))
          // re-ui：字号与字重改用官方 design.font 的 Title_S（20 / Bold）。
          // 旧版 20fp Medium 是手抄值；Title 系按规范必须 Bold，故这里跟着规范走 Bold。
          .fontSize(Type.titleS)
          .fontWeight(Type.titleSWeight)
          .fontColor(Theme.text1(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .margin({ left: this.showBack ? 4 : 0 })
          // 标题淡切（A5）：切页签换标题时淡入 + 上移 6vp
          // scan-fix（动画 P0 轮/A7）：改走令牌——旧硬编码 180 + Curve.EaseOut=(0,0,0.58,1)
          // 与全站令牌 curveEaseOut()=(0.33,1,0.68,1) 不是同一条贝塞尔 ⇒ 标题淡切长期跑在
          // 与全站不同的曲线上（真实观感漂移，不只是令牌绕过）。令牌改动此处自动跟随。
          .transition(TransitionEffect.OPACITY
            .combine(TransitionEffect.translate({ y: 6 }))
            .animation({ duration: Anim.topBarFade, curve: Anim.curveEaseOut() }))

        if (this.actionText.length > 0) {
          Text(this.actionText)
            .fontSize(Type.subtitleS)
            .fontWeight(Type.subtitleSWeight)
            .fontColor(Theme.brandOf(this.isDark))
            .maxLines(1)
            .textAlign(TextAlign.End)
            .height(Dim.backHit)
            .padding({ left: 12, right: 4 })
            .clickEffect({ level: ClickEffectLevel.LIGHT })
            .onClick(() => {
              this.onAction();
            })
        }

        if (this.showSearch) {
          // 搜索图标：与返回箭头同热区（40x40vp）与同色（text1）。图形用系统符号
          // sys.symbol.magnifyingglass（DiscoverPage 的假搜索条同款，真机已验证可用），
          // 不自绘 Path ⇒ 明暗两套主题与线宽都由系统保证。
          Stack() {
            SymbolGlyph($r('sys.symbol.magnifyingglass'))
              .fontSize(Dim.iconSearch)
              .fontColor([Theme.text1(this.isDark)])
          }
          .width(Dim.backHit)
          .height(Dim.backHit)
          .accessibilityText('搜索')
          .borderRadius(Rad.circle)
          .backgroundColor(this.discNormal())
          //   （给了 normal 就会盖掉常态底，圆形衬底直接消失）
          .clickEffect({ level: ClickEffectLevel.LIGHT })
          .onClick(() => {
            this.onSearch();
          })
        }
      }
      .width('100%')
      .height(Dim.topBarH + this.topSafe)
      .padding({
        top: this.topSafe,
        left: this.showBack ? 8 : Dim.pagePadding,
        right: Dim.pagePadding
      })
      .alignItems(VerticalAlign.Center)

      // 第 5 条(1)：顶栏渐显分隔线删除 —— 滚起来后顶栏切实底（cardColor），
      // 与页面底色（background）本身有色差已足够分离；再画一条线就是用户说的「明显分割线」。
    }
    .width('100%')
    // R6：玻璃档与实底档二选一。玻璃档 backgroundColor 传 Transparent（不给真实填充），
    // 实底档 systemMaterial 传 undefined（SDK 声明允许 undefined ⇒ 属性不生效）
    // re-ui：玻璃档换成 topBarMaterialLight() —— 同一档 THIN 材质，多带一个官方
    // ImmersiveOptions.lightEffect（触摸时材质表面动态光感，@since 26.0.0）。工厂内部
    // try/catch：这台 ROM 若不认 lightEffect 会自动退回不带光感的 immersive，不会崩。
    .systemMaterial(this.useGlass() ? SurfaceMaterial.topBarMaterialLight(this.isDark) : undefined)
    .backgroundColor(this.useGlass() ? Color.Transparent : this.solidBg())
  }
}
