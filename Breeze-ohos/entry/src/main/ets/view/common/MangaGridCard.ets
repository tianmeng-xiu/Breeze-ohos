/**
 * 职责：搜索结果大图栅格的封面卡（T9 需求 3）—— 封面走 ImageCache（PixelMap 由缓存持有，
 *      调用方不 release），空地址/加载失败给占位色块不留白洞；标题两行 + 图源小字。
 * s124 需求 2（用户 m00271「无法获取到封面的书籍能否采用对应源的默认封面代替白屏」）：
 *  原来 @State failed 记了却没在 build 里用 ⇒ 取不到封面就是一块 Theme.fillColor 的灰底（=「白屏」）。
 *  现在三态分清：**没到货** = 灰占位（不闪色块）；**确认取不到**（地址空 或 拉图失败）= 铺该图源的
 *  默认封面 SourceCover（按源稳定配色 + 书页图形 + 源名），一眼看出「这本书的源没给封面」而不是页面坏了。
 * 依赖：data/image/ImageCache、view/common/Theme；@kit.ImageKit。
 * 说明：单独成组件是因为每张卡要各自异步取图（@State pm），页面层只管布局与点击。
 */
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Theme, Type, Rad } from './Theme';
import { SourceCover } from './SourceCover';
import { ImageCache } from '../../data/image/ImageCache';
import { TextConvert } from '../../util/TextConvert';

@Component
export struct MangaGridCard {
  /** 作品标题（@Prop 原始类型，父层换数据自动刷新） */
  @Prop title: string = '';
  /** 封面地址（空串 = 直接占位块） */
  @Prop @Watch('onCoverChanged') coverUrl: string = '';
  /** 图源小字（如 MangaDex / 禁漫天堂） */
  @Prop sourceName: string = '';
  /**
   * 图源 id（形如 plugin:<uuid>）。s116fix 修① 起必传：以前 load(coverUrl) 传下去的 sourceId
   * 是空串 ⇒ ImageCache 里 `isPlugin` 恒 false ⇒ **封面从来不走插件的 fetchImage**，只用宿主
   * HttpClient（不带图源要的风控/来源头）⇒ 带防盗链的域就是「部分封面永远出不来」。
   * 空串仍按宿主直连处理（与改造前同一条腿，内置图源行为零变化）。
   * ★同时挂 @Watch：虚拟滚动复用的节点若只换了图源而封面地址恰好相同（两家源共用同一个 CDN
   *   直链是有的），不 watch 这一位就会沿用按旧图源取到的那一张。两个 watch 同时触发的双取
   *   不致命 —— loadPage 有单飞合流，两次只会真打一发。
   */
  @Prop @Watch('onCoverChanged') sourceId: string = '';
  @StorageProp('isDark') isDark: boolean = false;
  /**
   * 简繁转换版本号（util/TextConvert.bumpRev 在词典就绪或切档后自增）。
   * ★ 关键：它必须在**渲染书名那个节点的表达式里被读到一次**（见 cvtShow）——
   *   节点级依赖只记「求值这段表达式时读到的状态变量」，光声明不用则词典异步到货时
   *   这一行停在首帧的原文。这条机制本仓已实测两处并写下注释：
   *   pages/SettingPage.ets:355-361（subOf 取值函数为什么必须是函数）、
   *   pages/CommentPage.ets:297-298（ForEach 键不变 ⇒ 子项不重建，只能靠节点级依赖）。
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

  @State pm: image.PixelMap | undefined = undefined;
  @State failed: boolean = false;
  /**
   * s21 黑区修法：与 @State pm 分开的**持有账本**（同 view/reader/ReaderView.ets 的 held/setShown 口径）。
   * 「清理图片缓存」与 LRU 淘汰都不该 release 仍在显示的那一张：被 release 后 Image 画整幅纯黑，
   * 不抛异常也不留日志（阅读器上的同款缺陷就是那条黑区）。
   */
  private held: image.PixelMap | undefined = undefined;
  /**
   * scan-fix(L1/L2)：存活闸门 + 载入世代（与 CoverImage 同款，两处纪律同步改）。
   * 销毁后迟到回包再 retain 会永久钉住位图（pinned 无容量闸）；换地址后旧链后到会盖新链。
   */
  private alive: boolean = false;
  private loadSeq: number = 0;

  aboutToAppear(): void {
    this.alive = true;
    this.load();
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.loadSeq = this.loadSeq + 1;
    this.setShown(undefined);
  }

  /** 挂载/摘除唯一入口：retain 在前、unpin 在后，再把值喂给 @State。 */
  private setShown(next: image.PixelMap | undefined): void {
    // scan-fix(L2)：同实例短路（单飞合流同枚 PixelMap 双 retain ⇒ 计数卡 2 不回落）。
    if (next !== undefined && next === this.held) {
      return;
    }
    const prev: image.PixelMap | undefined = this.held;
    if (next !== undefined) {
      ImageCache.getInstance().retain(next);
      this.held = next;
    } else {
      this.held = undefined;
    }
    this.pm = next;
    if (prev !== undefined && prev !== next) {
      ImageCache.getInstance().unpin(prev);
    }
  }

  /** Grid 虚拟滚动可能复用节点：地址变了必须清掉旧图重取，否则串封面 */
  onCoverChanged(): void {
    this.setShown(undefined);
    this.failed = false;
    this.load();
  }

  private async load(): Promise<void> {
    if (this.coverUrl.length === 0) {
      this.failed = true;
      return;
    }
    const seq: number = this.loadSeq + 1;
    this.loadSeq = seq;
    try {
      const map: image.PixelMap = await ImageCache.getInstance().loadCover(this.coverUrl, this.sourceId);
      // scan-fix(L1)：销毁后/已被新链取代的迟到回包一律不接（不 retain，交缓存 LRU 释放）。
      if (!this.alive || seq !== this.loadSeq) {
        return;
      }
      this.setShown(map);
    } catch (err) {
      const e = err as BusinessError;
      console.error('[SearchCard] cover failed: code=' + e.code + ' msg=' + e.message);
      this.failed = true;
    }
  }

  build() {
    Column() {
      // 封面：竖版漫画比例 0.7（宽/高）。三态：真图 / 取不到 ⇒ 图源默认封面 / 还没到货 ⇒ 占位色块
      Stack({ alignContent: Alignment.Center }) {
        if (this.pm !== undefined) {
          Image(this.pm)
            .width('100%')
            .height('100%')
            .objectFit(ImageFit.Cover)
            .draggable(false)
            // scan-fix(动画 P0 轮): 搜索卡封面淡入,与 CoverImage fade:true / 书架同口径
            .contentTransition(ContentTransitionEffect.OPACITY)
        } else if (this.failed) {
          // s124 需求 2：这一支以前不存在（failed 只记不渲染）⇒ 用户看到的是白屏
          SourceCover({
            sourceId: this.sourceId,
            sourceName: this.sourceName,
            radius: Rad.sm,
            glyphSize: 28
          })
        }
      }
      .width('100%')
      .aspectRatio(0.7)
      .borderRadius(Rad.sm)
      .clip(true)
      .backgroundColor(Theme.fillColor(this.isDark))

      Text(this.title.length > 0 ? this.cvtShow(this.title) : '无标题')
        .fontSize(Type.bodyM)
        .fontColor(Theme.text1(this.isDark))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Start)
        .margin({ top: 6 })

      Text(this.sourceName)
        .fontSize(Type.captionL)
        .fontColor(Theme.text3(this.isDark))
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .width('100%')
        .textAlign(TextAlign.Start)
        .margin({ top: 2 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
