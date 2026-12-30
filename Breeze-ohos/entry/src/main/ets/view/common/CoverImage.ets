/**
 * 职责（s116fix 修①）：带**图源上下文**的封面缩略图组件 —— 首页 / 发现 / 阅读记录三处原先
 *      都是裸 `Image(coverUrl)`，即由 **Image 组件自己发那条网络请求**。
 * 为什么要换成走 ImageCache（缺陷①「网络正常情况下，始终存在部分书籍封面不加载」的根因）：
 * ① 裸 Image 发的是**宿主组件的请求**，永远不带插件源要的那些头（Cookie / Referer / UA 由插件
 *    在 fetchImage / httpFetch 里自己拼）⇒ 带防盗链的域就会**部分** 403；
 * ② 裸 Image **不落任何受控缓存**：翻回上一页、退出再进来都要重新打网络，每一次重打都是重新
 *    掷一次「这次 403 不 403」⇒ 观感就是「有些书一直不出来、有些一直好」，且滑动时这些重复
 *    请求本身就是额外的主线程/网络负载；
 * ③ 走 ImageCache 才有单飞合流、内存/磁盘两级、LRU 与 retain 账本（与阅读器同一套纪律）。
 * ★ 与 view/common/MangaGridCard.ets 的封面块同形（retain 在前 unpin 在后的持有账本、地址变化
 *   重取、失败回到占位色块不留白洞）。两处刻意各自独立：栅格卡还带标题/图源小字与简繁转换。
 *   ★纪律一致 ⇒ 以后改「持有账本」这条纪律要同时改两处（在此登记，免得漏改）。
 * s124 需求 2（用户 m00271）：确认取不到封面 ⇒ 铺该图源的默认封面 SourceCover（不再是纯底色）。
 *   源名不要求调用方传：本件自己按 sourceId 问 SourceManager.nameOf（同步内存查表，无 IO），
 *   三处调用点的入参因此一字未改。宿主直连（sourceId 空）时源名为空 ⇒ SourceCover 只画图形。
 * ★ s146：书架（view/bookshelf/BookshelfPage.ets）的封面已换成本组件 —— 此前它是全仓最后一处
 *   裸 `Image(coverUrl)`（Image 组件自发宿主请求、不带插件源要的风控/来源头 ⇒ 防盗链域 403
 *   露出底色 = 用户眼里的「黑块」），因共享元素转场约束被落下（s116 时登记的开放项）。
 *   现在 heroId 非空即参与转场，参数与 pages/DetailPage.ets DetailCover 逐字同值；转场挂
 *   **容器根**（同 DetailCover s30 第 7 条口径：PixelMap 未解码那帧飞出去的是稳定尺寸的
 *   占位块而不是半张图）。
 * 依赖：data/image/ImageCache、view/common/Theme；@kit.ImageKit。
 */
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Theme, Gap, Rad } from './Theme';
import { SourceCover } from './SourceCover';
import { ImageCache } from '../../data/image/ImageCache';
import { SourceManager } from '../../data/source/SourceManager';
import { Anim } from './Anim';

@Component
export struct CoverImage {
  /** 封面地址（空串 = 直接占位块，不发请求） */
  @Prop @Watch('onCoverChanged') coverUrl: string = '';
  /**
   * 图源 id（形如 plugin:<uuid>）。★必传：ImageCache 靠它判定「这条地址该由插件取字节，
   * 还是宿主直连够用」。空串 = 按宿主直连处理（与改造前的裸 Image 同一条腿，行为不倒退）。
   * ★也挂 @Watch：列表/栅格虚拟滚动复用节点时，若只换了图源而封面地址恰好相同（两家源共用
   *   同一个 CDN 直链是有的），不 watch 这一位就会沿用按旧图源取到的那一张。
   */
  @Prop @Watch('onCoverChanged') sourceId: string = '';
  /** 宽（px）。0 = '100%'（随父容器） */
  w: number = 0;
  /** 高（px）。0 = '100%'（随父容器） */
  h: number = 0;
  /** 圆角（默认沿用各处原值 Rad.sm） */
  radius: number = Rad.sm;
  /** true = 极淡投影（发现页那处 re-ui 二轮加的；首页/记录页原本没有 ⇒ 由调用方给，各处观感不变） */
  elevate: boolean = false;
  /** true = 官方图片内容过渡淡入（同上，各处原值不同 ⇒ 由调用方给） */
  fade: boolean = false;
  /**
   * s146：共享元素转场 id（与详情页头图成对，规则 'cover_' + sourceId + '_' + 作品 id，
   * 两边逐字符一致）。空串 = 不参与转场（SDK：id 为空串则不施加共享转场）。
   * ★一页内同 id 至多两枚组件，超了会撞 SDK 上限挑错目标（纪律同 DetailPage DetailCover.heroId）。
   */
  @Prop heroId: string = '';
  @StorageProp('isDark') isDark: boolean = false;

  @State pm: image.PixelMap | undefined = undefined;
  /**
   * s124 需求 2：**确认**取不到封面（地址为空 或 拉图抛错）才为真。
   * ★刻意与「还没到货」分开：地址有值但请求在飞时保持 false ⇒ 中途铺色块会闪一下假封面。
   */
  @State failed: boolean = false;
  /**
   * 与 @State pm 分开的持有账本（同 ReaderView / MangaGridCard 的口径）：清理缓存与 LRU
   * 淘汰都不该 release 仍在显示的那一张，否则 Image 画整幅纯黑且不抛异常不留日志。
   */
  private held: image.PixelMap | undefined = undefined;
  /**
   * scan-fix(L1/L2)：存活闸门 + 载入世代。
   * ① 组件销毁后迟到的回包**不得再进持有账本**（retain 无对应 unpin ⇒ pinned 计数只增不减、
   *    位图永久滞留——诊断 16 号行 pin= 单调上升就是这个指纹）；缓存自身的 LRU 会释放它，
   *    组件侧直接不接即可。
   * ② 换地址/换图源重取时旧链后到不得盖新链（世代不符即弃）。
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
    // scan-fix(L2)：同实例短路——单飞合流可能让两条链拿到同一枚 PixelMap 先后 setShown，
    // 不短路则 retain 计数卡 2 不回落（ReaderPage.loadHero 早有此守卫，全仓 7 份拷贝补齐）。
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

  /** 列表/栅格虚拟滚动会复用节点：地址或图源变了必须清掉旧图重取，否则串封面。 */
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
      // s124 需求 2：封面取不到 ⇒ 铺图源默认封面（原来是留底色 = 用户眼里的「白屏」），
      // 只留一条日志不打扰用户
      const e = err as BusinessError;
      console.error('[CoverImage] cover failed: code=' + e.code + ' msg=' + e.message);
      this.failed = true;
    }
  }

  /** 图源名（默认封面右下角那行小字）；查不到（宿主直连 / 源已卸）回空串 ⇒ 只画图形。 */
  private sourceLabel(): string {
    if (this.sourceId.length === 0) {
      return '';
    }
    try {
      return SourceManager.getInstance().nameOf(this.sourceId);
    } catch (err) {
      return '';
    }
  }

  build() {
    // ★尺寸统一施加在**外层 Stack**、Image 恒 100%/100%：旧写法尺寸在 Image 上，取图期间
    // 那一枚的盒子要由 URL 图的固有尺寸参与测量，PixelMap 到货后盒子会跳一下；尺寸放 Stack
    // 则盒子从第一帧起就是终值。顺带这是「图片加载时滑动卡顿」的一个次要来源 —— 列表里逐行
    // 跳盒子会触发整片重排，滚得越快重排的行越多，掉帧越明显。
    // ★Image 节点刻意**内联**在 if 里、不抽 @Builder：与 pages/DetailPage.ets 的 DetailCover
    //   同一 proven 写法；@Builder 内读 this 上的 @State 虽可用，但 V1 的状态刷新边界历来有坑，
    //   这里没任何复用需求，少一层少一类风险。
    Stack({ alignContent: Alignment.Center }) {
      if (this.pm !== undefined) {
        Image(this.pm)
          .width('100%')
          .height('100%')
          .objectFit(ImageFit.Cover)
          .draggable(false)
          .borderRadius(this.radius)
          .contentTransition(this.fade ? ContentTransitionEffect.OPACITY : ContentTransitionEffect.IDENTITY)
          // ★单一对象字面量，不写成 `this.elevate ? {…} : {…}`：shadow 的参数是
          // `ShadowOptions | ShadowStyle` 联合（component/common.d.ts），三元两个分支的对象字面量
          // 会让 ArkTS 多做一次联合推断；把三元的分支放进字段里最稳（本仓既有写法都是单字面量）。
          .shadow({
            radius: this.elevate ? Gap.sm : 0,
            color: this.elevate ? Theme.shadowCard(this.isDark) : Color.Transparent,
            offsetY: this.elevate ? 2 : 0,
            offsetX: 0
          })
      } else if (this.failed) {
        // s124 需求 2：确认取不到封面 ⇒ 铺该图源的默认封面（原来是纯底色 = 用户眼里的「白屏」）。
        // 小尺寸（列表行 44×58 那类）自动关掉源名、图形也缩一档，免得字糊在盒子里。
        SourceCover({
          sourceId: this.sourceId,
          sourceName: this.sourceLabel(),
          radius: this.radius,
          showName: this.h >= 96,
          glyphSize: this.h > 0 && this.h < 64 ? 16 : 20
        })
      }
    }
    .width(this.w > 0 ? this.w : '100%')
    .height(this.h > 0 ? this.h : '100%')
    .borderRadius(this.radius)
    .clip(true)
    .backgroundColor(Theme.coverColor(this.isDark))
    // s146：书架 ↔ 详情页共享元素转场。挂容器根（同 DetailCover s30 第 7 条口径），
    // 参数与 pages/DetailPage.ets DetailCover 逐字同值（同 duration/curve/type/zIndex，
    // 两边不同值会让进出观感不对称）。heroId 空串 = SDK 语义「不施加共享转场」。
    .sharedTransition(this.heroId, {
      duration: Anim.pageHero,
      curve: Anim.curveEaseOut(),
      type: SharedTransitionEffectType.Exchange,
      zIndex: Anim.heroZ
    })
  }
}
