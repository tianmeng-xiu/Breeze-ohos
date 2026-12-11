/**
 * 职责：图源默认封面 —— 一本书没有封面图（或封面取不到）时，铺一张「这个图源自己的脸」，
 *      替代原来的纯灰块 / app 图标。
 * 需求（s124 需求 2，用户 m00271「搜索页中无法获取到封面的书籍能否采用对应源的默认封面代替白屏」）：
 *  现状取证：view/common/MangaGridCard.ets 有 @State failed 却在 build 里没用 ⇒ 取不到封面就是
 *  一块 Theme.fillColor 的灰底（用户说的「白屏」）；书架页 BookshelfPage.ets:247 的兜底是
 *  $r('app.media.ic_app')（app 图标，跟书和源都没关系）；详情页 DetailPage 那一格是「无封面」三个字。
 * 为什么自绘、不用图源图标：图源身份图只有商店索引带的 iconUrl（util/PluginStore.ets:44 ShopMapEntry，
 *  手放文件与老落盘数据恒空），且要 loadShopMap 异步读（data/source/SourceManager.ets 根本没有图标字段）
 *  ⇒ 栅格里每格一次异步 IO 不值当，还会再引入「图标也拉不到」的二次白屏。自绘这张脸是零网络、
 *  零异步、按 sourceId 稳定（同一源永远同一个颜色，用户能把它当图源标识认）。
 * 设计口径：
 *  - 颜色按 sourceId 哈希取 8 色板固定档（不是随机 ⇒ 同一源每次进页面同一个颜色）；
 *    色板选**中饱和中间调**，白字在两档主题下对比都够（不跟主题走，深色浅色同一张脸，
 *    这正合「图源标识」的语义，也避免深色档出现近黑色块糊进底）。
 *  - 图形 = 系统符号 book_pages（书页），文字 = 图源名（可关）：小尺寸缩略图只留图形，
 *    避免 10px 字挤在 44×58 的盒子里糊成一团。
 *  - 尺寸全交给外层（width/height 100%），本件不决定盒子，避免接入点重排。
 * 依赖：@kit.ArkUI SymbolGlyph；view/common/Theme（只用 Type/Rad 令牌）。
 */
import { Type } from './Theme';

/**
 * 8 色板：中饱和中间调（浅底不刺眼、深底不发闷），白字对比度都在 3:1 以上。
 * 顺序刻意打乱相邻色相 ⇒ 搜索结果里相邻两格大概率是不同源，颜色不会连成一片。
 */
const PALETTE: string[] = [
  '#4E7CE5', '#7C6BE8', '#A065D9', '#D662A5',
  '#E27A5C', '#DC9C3C', '#4FA97A', '#3E9FB5'
];

/** 按 sourceId 取稳定颜色：FNV 式乘法散列，长度取模 ⇒ 同一个 id 永远同一个色。 */
function tintOf(sourceId: string): string {
  let h: number = 2166136261;
  for (let i: number = 0; i < sourceId.length; i++) {
    h = (h ^ sourceId.charCodeAt(i)) * 16777619;
    // ArkTS 的 number 是 double，这里只要求「确定性」，不要求溢出成 32 位整数
    h = h % 2147483647;
    if (h < 0) {
      h += 2147483647;
    }
  }
  return PALETTE[h % PALETTE.length];
}

/**
 * 图源默认封面。
 * 用法：外层给盒子（宽高或 aspectRatio），本件铺满。
 *  - 大封面（搜索卡 / 书架格 / 详情头图）：SourceCover({sourceId, sourceName}) ⇒ 图形 + 源名
 *  - 小缩略图（列表行 44×58）：SourceCover({sourceId, sourceName, showName: false}) ⇒ 只留图形
 */
@Component
export struct SourceCover {
  /** 图源 id（决定颜色）；空串 = 宿主直连，走色板首档。 */
  @Prop sourceId: string = '';
  /** 图源名（showName 为真时显示在图形下方）；空 ⇒ 只显示图形。 */
  @Prop sourceName: string = '';
  /** 圆角：跟随接入点的外层圆角令牌（默认 Rad.sm）。 */
  @Prop radius: number = 8;
  /** 是否显示源名（小缩略图关掉）。 */
  @Prop showName: boolean = true;
  /** 图形字号（0 ⇒ 用 22，缩略图与卡片通吃的档）；大封面可传 28~32。 */
  @Prop glyphSize: number = 0;

  build() {
    Column() {
      SymbolGlyph($r('sys.symbol.book_pages'))
        .fontSize(this.glyphSize > 0 ? this.glyphSize : 22)
        .fontColor(['#E6FFFFFF'])

      if (this.showName && this.sourceName.length > 0) {
        Text(this.sourceName)
          .fontSize(Type.captionM)
          .fontColor('#E6FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .textAlign(TextAlign.Center)
          .margin({ top: 4 })
          .padding({ left: 4, right: 4 })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(tintOf(this.sourceId))
    .borderRadius(this.radius)
    // 底部压一层极淡暗角：白字在浅饱和色上也稳（只作用于本件内部，不是全页装饰）
    .linearGradient({
      angle: 180,
      colors: [['#00000000', 0.55], ['#26000000', 1]]
    })
  }
}
