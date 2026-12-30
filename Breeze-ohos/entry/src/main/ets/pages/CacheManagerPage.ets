/**
 * 职责：缓存管理详情页（第 14 条路由 pages/CacheManagerPage，s58 需求 2）。
 * 入口：通用设置「存储」分组首行 + 更多页「存储」分组首行（两页原有的两行原样保留，
 *      本页是**加一层详情**，不是把功能搬走）。
 * 参照：上游 Breeze/lib/page/setting/cache/cache_setting_page.dart 三段结构
 *      （当前缓存 / 缓存限制六档 / 自动清理开关）。**一处有意差异写在这里，别当漏做**：
 *      上游 manage_cache.dart 是「总大小 ≥ cacheSizeLimit 就置标记、下次启动把整片缓存全删」，
 *      我方是「按文件最后写入时间从最旧开始削到上限内」（ImageCache.trimToLimit）——
 *      漫画站单页几十 MB，整片清一次的代价是全部重下，而那个删除还落在下次启动的主链路上。
 * 三条硬口径（都有 SDK 原文或真机依据，改动前先读）：
 *  1. **没数完不显示精确值**：所有数字走 CacheUsageText 的三档口径（数完 / ≈…未数完 /
 *     读不到大小）。旧缺陷就是「一次 stat 都没成功」被显示成「0 B」，用户以为清干净了。
 *  2. **atime 不可用**（@ohos.file.fs.d.ts :4907 Note：user data 分区默认 noatime）⇒ 本页
 *     只能按 mtime（最后写入）解释淘汰顺序，不承诺「最近看过的会留着」。
 *  3. **清理只动图片缓存**：书架、阅读记录、插件与插件登录态都不在本次清理范围内
 *     （ImageCache.clear 只删 cacheDir/breeze_img；插件文件那一行只能看不能删，
 *     删了等于把插件卸载，那该去插件管理页做）。
 * 版式：复用 view/common/Theme 的 Theme / Dim 令牌，与 SettingPage、AboutPage 同一套卡片与行高。
 *      ⚠ 卡片样式**没有**抽成 @Styles：@Styles 不支持带参数，而卡片底色要吃 isDark ⇒ 只能逐处
 *      写这四条属性（与 SettingPage 每一组卡片同写法），别为了少写几行去造 @Styles。
 * 异步：aboutToAppear 起一轮清点；图片数由 ImageCache.diskUsageAsync() 供（单飞闸门在缓存层，
 *      别在这儿再开一条并发 walk）；清完推 ImageCache.bumpCacheRevision() 让别的两页重算。
 */
import { promptAction, router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { BreezeTopBar } from '../view/common/BreezeTopBar';
import { Theme, Dim, Type, Gap, Rad } from '../view/common/Theme';
import { SectionTitle, RowChevron } from '../view/common/SettingsKit';
import { Logger } from '../util/Logger';
import { UserSettings, CacheLimitOptions } from '../util/UserSettings';
import { ImageCache, DiskUsage, CacheUsageText, TrimResult } from '../data/image/ImageCache';
import { CacheAudit, CacheAuditResult, CacheDirRow } from '../data/image/CacheAudit';
// re-ui 二轮（缺陷④）：页级转场要用 Anim.pageHero / Anim.curveEaseOut（口径同 pages/DetailPage.ets）。
import { Anim } from '../view/common/Anim';

/** 清点的四相（比 CacheUsageText 多一档「正在数分目录」，两阶段各有各的等待文案） */
const PHASE_IMG: string = 'img';
const PHASE_AUDIT: string = 'audit';
const PHASE_DONE: string = 'done';
const PHASE_FAIL: string = 'fail';

/** 错因一句话（ImageCache 里的 errBrief 是私有的，页侧自己来一条；只带 code 与 message） */
function errText(e: Object): string {
  // 空值前置 + typeof 守卫（照 ImageCache:117 的已验写法；`throw undefined` 曾在 catch 内二次抛）
  if (e === null || e === undefined) {
    return String(e);
  }
  const be = e as BusinessError;
  let msg: string = '';
  if (typeof be.message === 'string') {
    msg = be.message;
  }
  if (msg.length === 0) {
    msg = String(e);
  }
  if (typeof be.code === 'number') {
    return '(' + be.code + ') ' + msg;
  }
  return msg;
}

@Entry
@Component
struct CacheManagerPage {
  @StorageProp('isDark') isDark: boolean = false;
  /** 别的页面清了缓存要能把本页刷新（TabContent 不吃 onPageShow，统一走 AppStorage 版本号） */
  @StorageProp('cacheRevision') @Watch('onCacheRevision') cacheRev: number = 0;
  @State phase: string = PHASE_IMG;
  /** 图片目录那一行（唯一真源在 ImageCache，本页只搬运） */
  @State imgFiles: number = 0;
  @State imgBytes: number = 0;
  @State imgSized: boolean = true;
  @State imgPartial: boolean = false;
  @State imgReady: boolean = false;
  @State imgNote: string = '';
  /** 分目录明细 */
  @State rows: CacheDirRow[] = [];
  @State totalBytes: number = 0;
  @State totalFiles: number = 0;
  @State anyPartial: boolean = false;
  @State diskTotal: number = 0;
  @State diskFree: number = 0;
  @State auditNote: string = '';
  /** 内存里正挂着多少张（与磁盘两码事，分开显示，别加成一个数） */
  @State memCovers: number = 0;
  @State memPages: number = 0;
  @State memPinned: number = 0;
  /** 两项设置（进页同步读，写走 UserSettings） */
  @State limitBytes: number = CacheLimitOptions.DEFAULT;
  @State autoClean: boolean = true;
  /** 最近一次动作的一句话（削峰结果 / 失败原因），空串不显示 */
  @State lastAction: string = '';
  /** 清点代数：迟到的旧轮结果必须丢，否则慢的那轮会把新数字盖回去 */
  private scanSeq: number = 0;

  aboutToAppear(): void {
    this.limitBytes = UserSettings.cacheLimitBytes();
    this.autoClean = UserSettings.cacheAutoClean();
    this.readMem();
    this.scan();
  }

  aboutToDisappear(): void {
    // scan-fix(P3-10): 清点不随页面销毁取消——旧写法只有 scanSeq 防状态错位,页面出栈后
    // 在途的 diskUsageAsync/scan 结果仍会写回已销毁组件的 @State。抬代数让在途结果全部作废。
    this.scanSeq = this.scanSeq + 1;
  }

  onPageShow(): void {
    // 从插件管理页删了插件回来等场景补一轮；aboutToAppear 已经跑过第一轮，这里不重复读设置
    this.scan();
  }

  onCacheRevision(): void {
    this.scan();
  }

  private ctx(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  private readMem(): void {
    const c: ImageCache = ImageCache.getInstance();
    this.memCovers = c.memSize();
    this.memPages = c.pageMemSize();
    this.memPinned = c.pinnedCount();
  }

  /**
   * 一轮完整清点：先数图片目录（复用缓存层的单飞与取消），再数别处。
   * 两段分开是因为图片数**不能**在这里重跑一遍 —— 两条 walk 并发跑在 UI 线程上就是
   * 旧缺陷「设置页首帧卡白」的成因（见 ImageCache.diskUsage 的注释）。
   */
  private async scan(): Promise<void> {
    const seq: number = this.scanSeq + 1;
    this.scanSeq = seq;
    this.phase = PHASE_IMG;
    let u: DiskUsage;
    try {
      u = await ImageCache.getInstance().diskUsageAsync();
    } catch (err) {
      if (seq !== this.scanSeq) {
        return;
      }
      this.phase = PHASE_FAIL;
      this.auditNote = errText(err as Object);
      Logger.ex('缓存管理页统计图片占用失败', err as Object);
      return;
    }
    if (seq !== this.scanSeq) {
      return;
    }
    this.imgFiles = u.files;
    this.imgBytes = u.bytes;
    this.imgSized = u.sized;
    this.imgPartial = !u.complete;
    this.imgReady = u.ready;
    this.imgNote = u.note;
    this.phase = PHASE_AUDIT;
    try {
      const r: CacheAuditResult = await CacheAudit.scan(this.ctx(), ImageCache.getInstance().cacheRootPath(),
        u.files, u.bytes, u.sized, u.complete, u.note);
      if (seq !== this.scanSeq) {
        return;
      }
      this.rows = r.rows;
      this.totalBytes = r.totalBytes;
      this.totalFiles = r.totalFiles;
      this.anyPartial = r.anyPartial;
      this.diskTotal = r.diskTotal;
      this.diskFree = r.diskFree;
      this.auditNote = r.note;
      this.phase = PHASE_DONE;
    } catch (err) {
      if (seq !== this.scanSeq) {
        return;
      }
      this.phase = PHASE_FAIL;
      this.auditNote = errText(err as Object);
      Logger.ex('缓存管理页分目录清点失败', err as Object);
    }
    this.readMem();
  }

  /** 总占用一句话（三档口径，绝不给假的 0 B） */
  private totalText(): string {
    if (this.phase === PHASE_IMG) {
      return '正在数图片…';
    }
    if (this.phase === PHASE_AUDIT) {
      return '正在数其它部分…';
    }
    if (this.phase === PHASE_FAIL) {
      return '统计失败，点这一行重试';
    }
    if (!this.imgReady) {
      return '缓存未就绪，点这一行重试';
    }
    if (this.anyPartial) {
      return '≈ ' + CacheUsageText.bytes(this.totalBytes) + ' · ' + this.totalFiles + ' 个文件（未数完）';
    }
    return CacheUsageText.bytes(this.totalBytes) + ' · ' + this.totalFiles + ' 个文件';
  }

  /** 图片那一行的摘要（与另外两页同一个口径：走 CacheUsageText.done 的三档） */
  private imgText(): string {
    if (!this.imgReady) {
      return '缓存未就绪';
    }
    if (!this.imgSized && this.imgFiles > 0) {
      return this.imgFiles + ' 个文件（读不到大小）';
    }
    const head: string = CacheUsageText.bytes(this.imgBytes) + ' · ' + this.imgFiles + ' 个文件';
    return this.imgPartial ? '≈ ' + head + '（未数完）' : head;
  }

  private memText(): string {
    let s: string = '封面 ' + this.memCovers + ' 张 · 页图 ' + this.memPages + ' 张';
    if (this.memPinned > 0) {
      s += '（' + this.memPinned + ' 张正在显示）';
    }
    return s + ' · 离开页面自动释放';
  }

  private diskText(): string {
    if (this.diskTotal <= 0 || this.diskFree <= 0) {
      return '读不到分区容量';
    }
    return '剩余 ' + CacheUsageText.bytes(this.diskFree) + ' / 共 ' + CacheUsageText.bytes(this.diskTotal);
  }

  private limitText(): string {
    return CacheLimitOptions.labelOf(this.limitBytes) + ' · 超过就删最旧的';
  }

  private rowText(row: CacheDirRow): string {
    if (!row.sized && row.files > 0) {
      return row.files + ' 个文件（读不到大小）';
    }
    const head: string = CacheUsageText.bytes(row.bytes) + ' · ' + row.files + ' 个文件';
    return row.complete ? head : head + '（未数完）';
  }

  /** 上限六档：按钮数正好等于 SDK 的硬上限 6（ActionMenuOptions.buttons 只收前六个） */
  private onLimitTap(): void {
    promptAction.showActionMenu({
      title: '图片缓存上限',
      buttons: [
        { text: '512 MB', color: Theme.brand },
        { text: '1 GB（默认）', color: Theme.brand },
        { text: '2 GB', color: Theme.brand },
        { text: '4 GB', color: Theme.brand },
        { text: '8 GB', color: Theme.brand },
        { text: '16 GB', color: Theme.brand }
      ]
    }).then(async (res: promptAction.ActionMenuSuccessResponse): Promise<void> => {
      const idx: number = res.index;
      if (idx < 0 || idx >= CacheLimitOptions.VALUES.length) {
        return;
      }
      const v: number = CacheLimitOptions.VALUES[idx];
      await UserSettings.setCacheLimitBytes(v);
      this.limitBytes = UserSettings.cacheLimitBytes();
      if (this.imgBytes > v) {
        this.lastAction = '上限已改为 ' + CacheLimitOptions.labelOf(v)
          + '，当前图片 ' + CacheUsageText.bytes(this.imgBytes) + ' 已超，点「立即削到上限」或等下次启动';
      } else {
        this.lastAction = '上限已改为 ' + CacheLimitOptions.labelOf(v);
      }
    }).catch((e: Error): void => {
      Logger.i('缓存上限选择取消：' + e.message);
    });
  }

  private async onAutoCleanTap(): Promise<void> {
    const next: boolean = !this.autoClean;
    try {
      await UserSettings.setCacheAutoClean(next);
      this.autoClean = UserSettings.cacheAutoClean();
      this.lastAction = this.autoClean ? '自动清理已开启' : '自动清理已关闭：图片缓存不再自动删除';
    } catch (err) {
      Logger.ex('写自动清理开关失败', err as Object);
      this.toast('开关没写进去：' + errText(err as Object));
    }
  }

  /** 立即削到上限（与启动那次同一个方法，只是 atBoot=false 会给反馈） */
  private async onTrimTap(): Promise<void> {
    try {
      const r: TrimResult = await ImageCache.getInstance().trimToLimit(this.limitBytes, false);
      CacheAudit.noteTrim(false, r.deleted, r.freed, r.before, r.note);
      this.lastAction = '削峰：清前 ' + CacheUsageText.bytes(r.before) + ' → 删 ' + r.deleted + ' 个 / 释放 '
        + CacheUsageText.bytes(r.freed) + (r.partial ? '（未削完：' + r.note + '）' : '');
      if (r.deleted > 0) {
        ImageCache.bumpCacheRevision();
        this.toast('已释放 ' + CacheUsageText.bytes(r.freed));
      } else {
        this.toast(r.note.length > 0 ? r.note : '没超过上限，没东西要删');
      }
    } catch (err) {
      this.lastAction = '削峰失败：' + errText(err as Object);
      Logger.ex('手动削峰失败', err as Object);
    }
    await this.scan();
  }

  /** 清空全部图片缓存：确认框对齐上游「此操作不可撤销」的语气，但把影响面写准 */
  private onClearTap(): void {
    const opts: promptAction.ShowDialogOptions = {
      title: '清空全部图片缓存',
      message: '将删除已下载的全部图片文件（' + this.imgFiles + ' 个）。书架、阅读进度、插件与登录状态都不受影响；'
        + '之后翻到看过的页会重新下载一次。',
      buttons: [
        { text: '取消', color: Theme.text2(this.isDark) },
        { text: '清空', color: Theme.error }
      ]
    };
    promptAction.showDialog(opts).then((res: promptAction.ShowDialogSuccessResponse): void => {
      if (res.index !== 1) {
        return;
      }
      this.doClear();
    }).catch((err: Object): void => {
      Logger.ex('清理确认框异常', err as Object);
    });
  }

  private async doClear(): Promise<void> {
    try {
      await ImageCache.getInstance().clear();
      this.lastAction = '已清空图片缓存';
      this.toast('已清空图片缓存');
      ImageCache.bumpCacheRevision();
    } catch (err) {
      this.lastAction = '清空失败：' + errText(err as Object);
      this.toast('清空失败：' + errText(err as Object));
      Logger.ex('清空图片缓存失败', err as Object);
    }
    await this.scan();
  }

  private toast(t: string): void {
    try {
      promptAction.showToast({ message: t });
    } catch (err) {
      Logger.ex('弹提示失败', err as Object);
    }
  }

  /**
   * re-ui 二轮（缺陷④：动画覆盖要成面）：补齐页级转场，与 pages/Index.ets（书架宿主）、
   * pages/DetailPage.ets、pages/ReaderPage.ets 已有那档**同 duration 同 curve 同构造**的交叉淡入淡出。
   * 此前本页吃 router 默认推拉，而详情页那侧是 360 ms 淡入淡出 ⇒ 两套方向感叠在一起就是「不统一」
   * （同 pages/Index.ets 那条裁定：两页四写点全同，方向感只交给封面共享元素）。
   */
  pageTransition() {
    PageTransitionEnter({ duration: Anim.pageHero, curve: Anim.curveEaseOut() })
      .opacity(0);
    PageTransitionExit({ duration: Anim.pageHero, curve: Anim.curveEaseOut() })
      .opacity(0);
  }

  build() {
    Stack() {
      Column() {
        BreezeTopBar({
          title: '缓存管理',
          showBack: true,
          scrollProgress: 1,
          flatBackground: true,
          onBack: (): void => {
            router.back();
          }
        })

        Scroll() {
          Column() {
            // ---- 当前占用
            this.SectionCard('当前占用')
            Column() {
                this.ManageRow('总占用（应用可控部分）', (): string => this.totalText(), false, (): void => {
                this.scan();
                }, false)
                this.ManageRow('图片缓存', (): string => this.imgText(), false, (): void => {
                this.scan();
                }, false)
                this.ManageRow('内存中的图片', (): string => this.memText(), false, (): void => {
                this.readMem();
                }, false)
              ForEach(this.rows, (row: CacheDirRow) => {
                this.ManageRow(row.label, (): string => this.rowText(row), false, (): void => {
                }, false)
              }, (row: CacheDirRow): string => row.label + '|' + row.files + '|' + row.bytes)
              if (this.diskTotal > 0) {
                this.ManageRow('存储分区', (): string => this.diskText(), false, (): void => {
                  this.scan();
                }, false)
              }
            }
            .padding({ left: Dim.pagePadding, right: Dim.pagePadding })
            .backgroundColor(Theme.cardColor(this.isDark))
            .borderRadius(Rad.card)
            .borderWidth(0.5)
            .borderColor(Theme.strokeCard(this.isDark))
            .shadow({ radius: Gap.md, color: Theme.shadowCard(this.isDark), offsetY: 2, offsetX: 0 })
            .margin({ left: Dim.pagePadding, right: Dim.pagePadding, top: 8 })

            // ---- 上限与清理
            this.SectionCard('上限与清理')
            Column() {
              this.ManageRow('图片缓存上限', (): string => this.limitText(), false, (): void => {
                this.onLimitTap();
              }, false)
              // scan-fix(C19) 警示:第三实参是 @Builder 标量快照(同 SettingPage「放大后点按平移」
              // 那行的警示);写库失败时 onAutoCleanTap 只 toast,Toggle 视觉与落盘值不符。
              // 评估 P3 潜伏,根治 = 转独立 @Component+@Prop,本轮不扩大。
              this.SwitchRow('自动清理', '启动时检查一次，超过上限就删最旧的', this.autoClean,
                (): void => {
                  this.onAutoCleanTap();
                })
              this.ManageRow('立即削到上限', (): string => '手动执行一次，只动图片缓存', false, (): void => {
                this.onTrimTap();
              }, false)
              this.ManageRow('清空全部图片缓存', (): string => '不看上限，全部删除', true, (): void => {
                this.onClearTap();
              }, false)
            }
            .padding({ left: Dim.pagePadding, right: Dim.pagePadding })
            .backgroundColor(Theme.cardColor(this.isDark))
            .borderRadius(Rad.card)
            .borderWidth(0.5)
            .borderColor(Theme.strokeCard(this.isDark))
            .shadow({ radius: Gap.md, color: Theme.shadowCard(this.isDark), offsetY: 2, offsetX: 0 })
            .margin({ left: Dim.pagePadding, right: Dim.pagePadding, top: 8 })

            if (this.lastAction.length > 0) {
              this.SectionCard('最近一次动作')
              Column() {
                Text(this.lastAction)
                  .fontSize(Type.bodyM)
                  .fontColor(Theme.text2(this.isDark))
                  .width('100%')
                  .padding({ top: 12, bottom: 12 })
              }
              .padding({ left: Dim.pagePadding, right: Dim.pagePadding })
              .backgroundColor(Theme.cardColor(this.isDark))
              .borderRadius(Rad.card)
            .borderWidth(0.5)
            .borderColor(Theme.strokeCard(this.isDark))
            .shadow({ radius: Gap.md, color: Theme.shadowCard(this.isDark), offsetY: 2, offsetX: 0 })
              .margin({ left: Dim.pagePadding, right: Dim.pagePadding, top: 8 })
            }

            if (this.auditNote.length > 0) {
              Text(this.auditNote)
                .fontSize(Type.bodyS)
                .fontColor(Theme.text3(this.isDark))
                .width('100%')
                .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: 10 })
            }
            if (this.imgNote.length > 0) {
              Text('图片目录：' + this.imgNote)
                .fontSize(Type.bodyS)
                .fontColor(Theme.text3(this.isDark))
                .width('100%')
                .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: 6 })
            }

            Text('图片缓存在系统缓存目录里，系统空间紧张时自己也会清。上限只作用于图片缓存：上面「插件文件」那一行'
              + '删掉等于卸载插件，请去插件管理页处理。「最近看过」在这套系统上读不出来（分区按 noatime 挂载），'
              + '所以淘汰顺序按文件的最后写入时间排。')
              .fontSize(Type.bodyS)
              .fontColor(Theme.text3(this.isDark))
              .lineHeight(19)
              .width('100%')
              .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: 14 })
              .margin({ bottom: Dim.contentBottomReserve })
          }
          .width('100%')
        }
        .scrollable(ScrollDirection.Vertical)
        .edgeEffect(EdgeEffect.Spring)
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(Theme.background(this.isDark))
    }
    .width('100%')
    .height('100%')
  }

  /**
   * 分组小标题。re-ui 二轮（缺陷③）：统一走共用件 SectionTitle（与「更多」页同规格）。
   * ★ 这里原先是 text3 档（比设置页还淡一档）—— 四份抄本的字号/色档各漂各的，正是缺陷③本体。
   */
  @Builder
  SectionCard(title: string) {
    SectionTitle({ title: title })
  }

  /** 摘要一律传**取值函数**（subOf）：@Builder 形参按值传递，直接传字符串会永远停在首帧值 */
  @Builder
  ManageRow(label: string, subOf: () => string, danger: boolean, onTap: () => void, navigable: boolean) {
    Row() {
      Column() {
        Text(label)
          .fontSize(Type.subtitleM)
          .fontWeight(Type.subtitleMWeight)
          .fontColor(danger ? Theme.error : Theme.text1(this.isDark))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        if (subOf().length > 0) {
          Text(subOf())
            .fontSize(Type.bodyS)
            .fontColor(Theme.text3(this.isDark))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .lineHeight(18)
            .margin({ top: Gap.xs })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      if (navigable) {
        RowChevron()
          .margin({ left: Gap.sm })
      }
    }
    .width('100%')
    .constraintSize({ minHeight: Dim.menuItemH })
    .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: Gap.md, bottom: Gap.md })
    .alignItems(VerticalAlign.Center)
    .clickEffect({ level: ClickEffectLevel.LIGHT })
    .onClick(() => {
      onTap();
    })
  }

  /** 行按压态：只淡一层品牌底 */

  /** 开关行：整行点击不接管（避免与 Toggle 撞车，同 PluginSettingsPage:1944 的口径） */
  @Builder
  SwitchRow(label: string, sub: string, isOn: boolean, onToggle: () => void) {
    Row() {
      Column() {
        Text(label)
          .fontSize(Type.subtitleM)
          .fontWeight(Type.subtitleMWeight)
          .fontColor(Theme.text1(this.isDark))
        if (sub.length > 0) {
          Text(sub)
            .fontSize(Type.bodyS)
            .fontColor(Theme.text3(this.isDark))
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .lineHeight(18)
            .margin({ top: Gap.xs })
        }
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Toggle({ type: ToggleType.Switch, isOn: isOn })
        .selectedColor(Theme.brandOf(this.isDark))
        .onChange((on: boolean) => {
          if (on !== isOn) {
            onToggle();
          }
        })
    }
    .width('100%')
    .constraintSize({ minHeight: Dim.menuItemH })
    .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: 10, bottom: 10 })
    .alignItems(VerticalAlign.Center)
  }
}

