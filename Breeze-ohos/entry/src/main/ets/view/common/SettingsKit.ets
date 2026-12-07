/**
 * 职责：设置族页面（更多页及其全部二级页）共用的**分组小标题**与**行尾箭头**两个小件。
 * 依赖：Theme/Type/Gap/Rad（./Theme）。
 *
 * ===== 为什么存在（re-ui 二轮，用户回传缺陷③） =====
 * 用户原话：「更多页观测到页面设计风格更新，可以沿用该风格，但是要求其中所有二级界面统一设计风格」。
 * 取证到的事实：更多页（view/mine/MinePage.ets）一轮已换成「品牌标记条 + 分组小标题 + 描边投影卡片
 * + 图标托盘 + 系统箭头」，而 SettingPage / CacheManagerPage / AboutPage / DetailPage **各抄一份**
 * SectionCard + ManageRow（SettingPage:382 注释自述"版式沿用 PluginSettingsPage"），四份互相漂移：
 * 标签字号 13 / 15 / 16 三种、箭头是文本字符全角 '›'、圆角 Dim.radius(12)、无描边无投影无按压态。
 * ⇒ 把**跨页必然一致**的两件抽到这里；卡片外壳（描边/投影/圆角/内边距）要带 children，
 *   不能塞进普通 @Component（@BuilderParam 在本仓 22k 行里零先例，不引新写法），
 *   所以仍以同一组 token 在各页写同一串属性，值全部来自 Theme/Rad/Gap，不再出现魔法数。
 *
 * ★ 只放纯展示件：不发请求、不读业务状态；主题走 @StorageProp('isDark')（全仓同一口径）。
 */

import { Theme, Dim, Type, Gap, Rad } from './Theme';

/**
 * 分组小标题：左侧 3x12 品牌标记条 + Caption_L 标题（letterSpacing 1）。
 * 与 view/mine/MinePage.ets 的分组标题同规格 —— 那一处是用户点名"可以沿用"的观感基准。
 * ★ 不画分割线：上一版顶栏分隔线被用户否掉，本仓分段一律用「标记条 + 留白」表达。
 */
@Component
export struct SectionTitle {
  @Prop title: string = '';
  @StorageProp('isDark') isDark: boolean = false;

  build() {
    Row() {
      Column()
        .width(3)
        .height(12)
        .borderRadius(Rad.pill)
        .backgroundColor(Theme.brandOf(this.isDark))
        .margin({ right: Gap.sm })

      Text(this.title)
        .fontSize(Type.captionL)
        .fontWeight(Type.captionLWeight)
        .fontColor(Theme.text2(this.isDark))
        .letterSpacing(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Center)
    .padding({ left: Gap.lg, right: Gap.lg, top: Gap.group, bottom: Gap.sm })
  }
}

/**
 * 行尾箭头：统一用系统符号 chevron_right（16fp，text3 档）。
 * ★ 为什么不再用全角 '›'：那是文本字符，字号/行高/基线跟着正文走，各页字号一漂箭头就深浅不一；
 *   系统符号是矢量资源，尺寸只由 fontSize 决定。名字已在 openharmony/ets/build-tools/
 *   ets-loader/sysResource.js 按标识符核实存在（写错 = 10903329 Unknown resource name）。
 */
@Component
export struct RowChevron {
  @StorageProp('isDark') isDark: boolean = false;

  build() {
    SymbolGlyph($r('sys.symbol.chevron_right'))
      .fontSize(Dim.iconSm)
      .fontColor([Theme.text3(this.isDark)])
      .renderingStrategy(SymbolRenderingStrategy.SINGLE)
  }
}
