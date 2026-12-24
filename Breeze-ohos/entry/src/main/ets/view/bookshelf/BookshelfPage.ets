/**
 * 职责：书架页（一级 Tab 2）—— 3 列封面网格、进度角标、下拉刷新、点击进阅读器。
 * 依赖：StateViews / Theme；data 层 MangaRepository + Models。公共顶栏由 pages/Index.ets 统一提供。
 * 第 3 条（冷启动首屏不再要点重试）：数据层初始化在 data/DataBootstrap.ets 的 initDataLayer，而 EntryAbility 不 await 它
 *      ⇒ 首屏常跑在 DbHelper.init 前面，旧写法直接查库必抛「数据库尚未初始化」⇒ 出错误态，要人手点一次重试才出内容。
 *      现在 reload() 先 await repo.init(ctx)（幂等，见 data/db/DbHelper.ets:108）失败再退避重试；空态只在查询成功之后才出现。
 * s124 需求 1（用户 m00271「根据官方设计规范，为书架设置批量管理的功能」）：
 *      长按封面不再直接弹「移出这一本」，而是**进入管理态并选中该项**（官方多选入口 = 长按进入编辑态，
 *      见 HarmonyOS 应用设计规范「列表/网格的批量操作」：长按进入 → 点选增减 → 底部/顶部操作条执行 → 完成退出）。
 *      管理态下：顶栏下方常驻一条操作条（已选 N 项 / 全选 / 移出书架 / 退出管理），封面左上角出选中徽标，
 *      点封面改为切换选中（不再跳详情），破坏性动作前保留确认框并沿用「图源已卸」的分支文案。
 *      ★ 操作条做在**页面内顶部**而不是悬浮底部：一级页底部 16..72vp 是悬浮 Tab 胶囊的地盘
 *      （见下方 r6 那段真机取证），在那里再叠一条悬浮操作条必然与胶囊打架。
 * 新七条第 5 条（删了插件之后，书架里的书删不掉）：本页原本只有「点封面进详情」和空态「去发现」两个触点，
 *      而移出书架的唯一 UI 出口在 pages/DetailPage.ets:384 —— 进详情页要先拿到图源数据，插件已卸 ⇒ 进不去 ⇒ 删不掉（死锁）。
 *      现在长按封面即可「移出书架」：路径上只调 MangaRepository.removeFromBookshelf(id)（data/db/MangaRepository.ets:105，
 *      ★s124 需求 1 起这条单删链由管理态接管，本页改调 removeManyFromBookshelf（批量档）；
 *      只删本地 bookshelf 表的一行），不碰图源、不联网 ⇒ 「源还在但不想要」与「源已删的孤儿条目」两种情形同一入口都能删。
 * 对应 Flutter：lib/page/bookshelf/view/bookshelf_page.dart + widgets/folder_shelf_page.dart
 *              + widgets/comic_simplify_entry_grid.dart（childAspectRatio 0.75、间距 15、3 列）。
 */

import { promptAction, router } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { common } from '@kit.AbilityKit';
import { Theme, Dim, Type, Gap, Rad, AppKeys } from '../common/Theme';
import { Anim } from '../common/Anim';
import { TabAutoHide } from '../common/TabAutoHide';
import { LoadingView, EmptyView, ErrorView } from '../common/StateViews';
import { SourceCover } from '../common/SourceCover';
import { MangaRepository } from '../../data/db/MangaRepository';
import { MangaSummary, ReadProgress } from '../../data/model/Models';
import { DetailParams } from '../detail/DetailParams';
import { SourceManager } from '../../data/source/SourceManager';
import { TextConvert } from '../../util/TextConvert';

/** 第 3 条：等数据库就绪的退避档（毫秒）；首屏最多 1 + 2 次尝试，全失败才落错误态。 */
const READY_RETRY_DELAYS: number[] = [150, 300];

/**
 * r6：空态里 EmptyView 那一段的固定高度（托盘 76 + 标题间距 Gap.lg + 标题 + 提示间距 Gap.sm
 * + 提示两行 ≈ 155vp，留到 240vp 让整组在屏幕中部有呼吸感）。
 * ★ 为什么是固定高而不是 layoutWeight(1)：行动点（实心品牌蓝胶囊）必须跟着这一段走，
 *   两者组成一个居中的组；若 EmptyView 继续 layoutWeight(1)，行动点就会被顶到页面底部、
 *   压在半透明悬浮底栏下面（r2..r5 四轮误判的那块蓝）。
 */
const EMPTY_GROUP_TRAY_H: number = 240;

/** 让出若干毫秒：与 data/image/ImageCache.ets:40 的 yieldFrame 同型写法（Promise 包 setTimeout）。 */
function sleepMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, ms);
  });
}

@Component
export struct BookshelfPage {
  /** 请求切换到某个一级页签（如空态引导去「发现」） */
  onRequestTab: (index: number) => void = (index: number) => {};

  /**
   * C6-①：Grid 的 onDidScroll 只给「每帧增量」（OnScrollCallback = (scrollOffset, scrollState)），
   * 拿不到绝对偏移 ⇒ 必须绑 Scroller，从 currentOffset().yOffset 读累计值喂顶栏斜坡。
   */
  private gridScroller: Scroller = new Scroller();

  @StorageProp('isDark') isDark: boolean = false;
  /**
   * 简繁转换版本号（util/TextConvert.bumpRev 在词典就绪或切档后自增）：
   * 词典是异步读入的，就绪那一刻 this.list 里的数据没变、只有这个数变 ⇒ 由本页观察它，
   * 下面 CoverCell 里的书名才会重新求值。
   */
  @StorageProp('textConvertRev') cvtRev: number = 0;

  /**
   * 显示文案过一遍简繁转换（只改显示，不参与搜索匹配与屏蔽词匹配）。
   * ★ 版本号必须**在渲染这行文案的表达式里被读到一次**：CoverCell 是 @Builder，
   *   形参是按值快照、父层状态变化不会重跑整个 builder 子树，但**取值函数里读到的状态
   *   会记成该 Text 节点的依赖**（本仓实测口径，见 pages/SettingPage.ets 的 ManageRow 注释、
   *   pages/DetailPage.ets 的 ActionBtn 注释）⇒ 词典异步读完或切档时这一行才会重画。
   *   rev 为 0 = 本次进程从未切过档也从未就绪过（首帧），直接给原文，连表都不查。
   */
  private cvtShow(raw: string): string {
    const rev: number = this.cvtRev;
    if (rev <= 0) {
      return raw;
    }
    return TextConvert.getInstance().cvt(raw);
  }
  /** 书架数据版本号：DetailPage 加/移书架后 push（AppStorage 'shelfRevision'），变化即静默重查。
   *  本页是 TabContent 子组件，router.back 回来不会重跑 aboutToAppear，不接这个就会「加完不显示」。 */
  @StorageProp('shelfRevision') @Watch('onShelfRevision') shelfRevision: number = 0;
  @State list: MangaSummary[] = [];
  @State progressMap: Map<string, number> = new Map<string, number>();
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State errorMsg: string = '';
  /**
   * 第 3 条：是否已完成过一次成功的查询。空态（书架还是空的）只在本开关为真之后才允许渲染，
   * 否则「还没查到」会被显示成「没有书」——这是文案不对的另一半原因。
   */
  @State loadedOnce: boolean = false;
  /** 新七条第 5 条：删除在飞的闸门，防连点长按重复下发同一条 delete。 */
  private removing: boolean = false;
  /**
   * s124 需求 1：管理态（批量多选）。true = 点封面切换选中、操作条常驻、封面出选中徽标。
   * 三条自动退出：退出管理按钮 / 一次批量移出成功 / reload 后发现选中的书一本都不在了。
   */
  @State editing: boolean = false;
  /**
   * 选中集，元素 = 与 ForEach 键同规则的 'sourceId_id'（不同源的漫画 id 会撞号，见 s30 第 7 条）。
   * ★为什么是 @State 数组而不是 private Set：@Builder 里的节点级依赖只记「求值这段表达式时读到的
   *   状态变量」，普通 Set 变了 UI 不刷新（同 cvtRev / CommentPage.ets:297 那两条实测结论）。
   *   @State 数组在调用 push/splice 后触发依赖它的节点重算（ArkUI V1 观测数组的变更方法），
   *   代价是一次点选会重算全部 GridItem 的 build —— 管理态是低频操作，换来的是零刷新风险。
   */
  @State selIds: string[] = [];
  /**
   * s126 缺陷②（用户 m00870「打开管理页面后，两侧侧滑返回应是退出管理页面，而不是直接退出应用」）：
   * 系统返回 / 侧滑手势的回调**只长在 @Entry 页上**（pages/Index.ets 的 onBackPress），
   * TabContent 子组件没有这个入口 ⇒ 只能由宿主把「请你退出」当信号发回来。
   * 判据走自增数（不是布尔）：两次返回之间没有复位窗口，布尔会在第二次静默失效。
   * 与本页 shelfRevision / ReaderView 的 readerRetryKey 是同一套路（@StorageProp + @Watch 信号）。
   */
  @StorageProp('shelfManageExitReq') @Watch('onManageExitRequest') manageExitReq: number = 0;

  /** s126 缺陷②：宿主 Index 判定「当前在书架 + 正在管理态」后递增本信号 ⇒ 这里退出管理态。 */
  private onManageExitRequest(): void {
    if (this.editing) {
      this.exitEditing();
    }
  }

  /**
   * s126 缺陷①：把管理态同步给宿主 Index（它据此让顶栏在管理态期间走不透明页面底色）。
   * ★为什么不只靠顶栏自己判滚动：未滚动时顶栏是透明 + THIN 磨砂（Material 档），
   * 而操作条是自己的实底 ⇒ 「上下与其本身脱节」；滚起来后顶栏切实底 ⇒ 又「恢复一致」——
   * 这正是用户描述的两句现象。管理态期间两段必须同源，故由宿主统一给同一个底色令牌。
   */
  private publishManaging(): void {
    AppStorage.setOrCreate<boolean>(AppKeys.shelfManaging, this.editing);
  }

  private onShelfRevision(): void {
    // 初值 0 ⇒ 首次绑定不会误触发（@Watch 只在变化后回调）
    this.reload();
  }

  aboutToAppear(): void {
    // T1：登记本页滚动容器，底栏「上滑下沉隐藏」由 TabAutoHide 统一绑定（页索引 0 = 书架）
    TabAutoHide.attach(TabAutoHide.IDX_SHELF, this.gridScroller);
    this.reload();
  }

  /**
   * 第 3 条：把「等数据层就绪」收进本页。repo.init 转交 DbHelper.init，它是幂等的（data/db/DbHelper.ets:108-123：
   * store 已存在直接返回；init 在飞则共享同一个 initPromise）⇒ 本页 await 它不会与 DataBootstrap 抢建库；
   * 失败时 DbHelper 会把 initPromise 置空 ⇒ 下一次调用是真重试。仍失败才按退避档重试，全败抛出落错误态。
   */
  private async ensureDbReady(): Promise<void> {
    const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
    const repo: MangaRepository = MangaRepository.getInstance();
    let last: Error = new Error('数据库尚未初始化');
    for (let k: number = 0; k <= READY_RETRY_DELAYS.length; k++) {
      try {
        await repo.init(ctx);
        return;
      } catch (err) {
        last = err as Error;
        console.warn('[Bookshelf] 等数据库就绪第 ' + (k + 1) + ' 次失败：' + last.message);
        if (k < READY_RETRY_DELAYS.length) {
          await sleepMs(READY_RETRY_DELAYS[k]);
        }
      }
    }
    throw last;
  }

  async reload(): Promise<void> {
    if (!this.refreshing) {
      this.loading = this.list.length === 0;
    }
    this.errorMsg = '';
    try {
      // 第 3 条：先等库就绪再查（幂等 await + 退避重试），首屏不再撞在未初始化的库上
      await this.ensureDbReady();
      const repo: MangaRepository = MangaRepository.getInstance();
      const items: MangaSummary[] = await repo.listBookshelf();
      const history: ReadProgress[] = await repo.listHistory();
      const map: Map<string, number> = new Map<string, number>();
      for (let i = 0; i < history.length; i++) {
        const p: ReadProgress = history[i];
        map.set(p.mangaId, p.page);
      }
      this.loadedOnce = true;
      this.list = items;
      this.progressMap = map;
      // s124 需求 1：重查之后把选中集里已不在册的键剔掉（别处删了书、下拉刷新、批量移出后收敛）；
      // 一本书都没剩 ⇒ 直接退出管理态，不留一条「已选 0 项」的死操作条。
      if (this.editing) {
        const alive: string[] = [];
        for (let i: number = 0; i < items.length; i++) {
          const k: string = items[i].sourceId + '_' + items[i].id;
          if (this.selIds.indexOf(k) >= 0) {
            alive.push(k);
          }
        }
        if (alive.length === 0) {
          // scan-fix(C22): 收口到 exitEditing()——旧三行是绕过「管理态唯一退出路径」的第四处
          // 逃逸(少了末尾 Anim.reportTopBar 重报 ⇒ 顶栏停在管理态残留档),exitEditing 同时
          // 负责 setSelection 清理,语义完全覆盖。
          this.exitEditing();
        } else if (alive.length !== this.selIds.length) {
          this.selIds = alive;
        }
      }
      // T3：顺手把阅读条数推给「更多」页行尾角标（本页已经查过 history，零额外开销；
      // 否则用户没进过阅读记录页时那一行会一直显示「未知」）
      // scan-fix(C20): 角标口径统一为权威计数(与 HistoryPage 显示过滤同判据),不再写原始 length
      const displayable: number = await repo.countDisplayableHistory();
      if (displayable >= 0) {
        AppStorage.setOrCreate<number>('readHistoryCount', displayable);
      }
    } catch (err) {
      const e = err as BusinessError;
      console.error(`[Bookshelf] load failed: code=${e.code} msg=${e.message}`);
      // 第 3 条：只有真失败（含等库三次都败）才落错误态；loadedOnce 保持原值 ⇒ 空态不会被误显示
      this.errorMsg = '书架加载失败';
    } finally {
      this.loading = false;
      this.refreshing = false;
    }
  }

  /** 进度角标文案：无阅读记录时返回空串 */
  private progressText(mangaId: string): string {
    const page: number | undefined = this.progressMap.get(mangaId);
    if (page === undefined || page <= 0) {
      return '';
    }
    return `第 ${page} 页`;
  }

  private openManga(m: MangaSummary): void {
    // 先详情页（s6j 需求 4）：与发现页/搜索页同口径
    const params: DetailParams = new DetailParams(m.id, m.sourceId, m.title);
    router.pushUrl({ url: 'pages/DetailPage', params: params })
      .catch((err: BusinessError) => {
        console.error(`[Bookshelf] pushUrl failed: code=${err.code} msg=${err.message}`);
      });
  }

  /**
   * 图源显示名（s124 需求 2：默认封面那行小字）。SourceManager.nameOf 是同步内存查表，无 IO；
   * 源已卸或宿主直连 ⇒ 回空串，SourceCover 退成「只有图形、没有字」。
   */
  private sourceNameOf(sourceId: string): string {
    if (sourceId.length === 0) {
      return '';
    }
    try {
      return SourceManager.getInstance().nameOf(sourceId);
    } catch (err) {
      return '';
    }
  }

  /** 新七条第 5 条：源是否还在册。只用来决定确认框怎么说，删除路径本身不读它（孤儿条目必须删得掉）。 */
  private sourceAlive(sourceId: string): boolean {
    try {
      return SourceManager.getInstance().get(sourceId) !== null;
    } catch (err) {
      console.warn('[Bookshelf] 查图源在册状态失败，按孤儿条目处理：' + (err as Error).message);
      return false;
    }
  }

  // ------------------------------------------------------ s124 需求 1：管理态（批量多选）
  // ★原「长按 ⇒ 单本确认框 ⇒ 删这一行」那条链（confirmRemove / doRemove，新七条第 5 条的实现）
  //   已被下面的管理态整条接走：单本删除 = 长按选中 1 项再按「移出书架」，路径与批量同一条，
  //   所以这里不再保留第二套删除代码（两套删除 = 两套确认文案 + 两套闸门，必然走岔）。
  //   保留的口径一条没丢：只碰本地 bookshelf 表、不联网、图源已卸也删得掉（sourceAlive 只用于文案）。

  /** 选中集成员判断用的键：与 ForEach 键、sharedTransition id 同规则（sourceId 前缀防撞号）。 */
  private cellKey(item: MangaSummary): string {
    return item.sourceId + '_' + item.id;
  }

  private isSelected(item: MangaSummary): boolean {
    return this.selIds.indexOf(this.cellKey(item)) >= 0;
  }

  /**
   * 写入选中集：**永远换新数组**而不是 push/splice。
   * ArkUI V1 虽观测数组变更方法，但「换引用」是唯一在所有版本上都无歧义的刷新口径，
   * 而这里的数组规模 = 选中数（不是全书架），一次复制的成本可以忽略。
   */
  private setSelection(next: string[]): void {
    this.selIds = next;
  }

  /** 长按 = 进管理态并选中该项（已选中时不反选：长按的语义是「我要管它」，不是「取消」）。 */
  private enterEditing(item: MangaSummary): void {
    const key: string = this.cellKey(item);
    if (!this.editing) {
      this.editing = true;
      this.publishManaging();
      this.setSelection([key]);
      return;
    }
    if (this.selIds.indexOf(key) < 0) {
      const next: string[] = this.selIds.slice();
      next.push(key);
      this.setSelection(next);
    }
  }

  /** 管理态下点封面 = 切换选中。 */
  private toggleSelect(item: MangaSummary): void {
    const key: string = this.cellKey(item);
    const at: number = this.selIds.indexOf(key);
    if (at >= 0) {
      const next: string[] = this.selIds.slice();
      next.splice(at, 1);
      this.setSelection(next);
      return;
    }
    const grown: string[] = this.selIds.slice();
    grown.push(key);
    this.setSelection(grown);
  }

  /**
   * 退出管理态（清空选择）；「退出管理」按钮、批量移出成功、宿主 Index 转发的返回手势（s126 缺陷②）
   * 三处都走这里。
   */
  private exitEditing(): void {
    this.editing = false;
    this.publishManaging();
    this.setSelection([]);
    // s126 缺陷①收尾：管理态期间顶栏被钉在不透明页面底色；退出后按**实际滚动位置**重报进度，
    // 让顶栏回到「滚到哪里就是哪档」，不会停在退出那一刻的残留档上。
    Anim.reportTopBar(this.gridScroller.currentOffset().yOffset);
  }

  /**
   * 全选 / 取消全选：已全选 ⇒ 清空；否则选中当前列表全部。
   * 判据用 selIds.length（不是逐条比对）⇒ reload 后即便残留了已不在册的键，
   * 再点一次也是「补齐全选」，观感不会反直觉。
   */
  private toggleSelectAll(): void {
    if (this.selIds.length >= this.list.length && this.list.length > 0) {
      this.setSelection([]);
      return;
    }
    const all: string[] = [];
    for (let i: number = 0; i < this.list.length; i++) {
      all.push(this.cellKey(this.list[i]));
    }
    this.setSelection(all);
  }

  /**
   * 管理态的确认框：一本时沿用单条文案，多本时给条数 + 「已卸源」提示。
   * 与 confirmRemove 同一套 AlertDialog 参数（居中、autoCancel、次按钮红色）。
   */
  private confirmRemoveSelected(): void {
    if (this.removing || this.selIds.length === 0) {
      return;
    }
    const n: number = this.selIds.length;
    let deadCount: number = 0;
    for (let i: number = 0; i < this.list.length; i++) {
      const m: MangaSummary = this.list[i];
      if (this.isSelected(m) && !this.sourceAlive(m.sourceId)) {
        deadCount = deadCount + 1;
      }
    }
    let msg: string = '确定把选中的 ' + n + ' 本从书架移出？阅读进度会保留。';
    if (n === 1) {
      msg = '确定把选中的这 1 本从书架移出？阅读进度会保留。';
    }
    if (deadCount > 0) {
      msg = msg + '其中 ' + deadCount + ' 本的图源已不在册。';
    }
    AlertDialog.show({
      title: '移出书架',
      message: msg,
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '移出',
        fontColor: Theme.error,
        action: () => {
          this.doRemoveMany();
        }
      }
    });
  }

  /**
   * 批量落库：只删 bookshelf 表这些行（data/db/MangaRepository.ets removeManyFromBookshelf）。
   * 成功 ⇒ 退出管理态 + 推 shelfRevision 让本页重查收敛（与 doRemove 同协议，不手改 this.list）；
   * 部分成功（done < 选中数）⇒ 文案里报实际条数，不假装全删了。
   */
  private doRemoveMany(): void {
    if (this.removing) {
      return;
    }
    const ids: string[] = [];
    for (let i: number = 0; i < this.list.length; i++) {
      const m: MangaSummary = this.list[i];
      if (this.isSelected(m)) {
        ids.push(m.id);
      }
    }
    if (ids.length === 0) {
      return;
    }
    const asked: number = ids.length;
    this.removing = true;
    MangaRepository.getInstance().removeManyFromBookshelf(ids).then((done: number): void => {
      this.removing = false;
      this.exitEditing();
      const cur: number = AppStorage.get<number>('shelfRevision') ?? 0;
      AppStorage.setOrCreate<number>('shelfRevision', cur + 1);
      if (done < asked) {
        promptAction.showToast({ message: '已移出 ' + done + ' 本，' + (asked - done) + ' 本未成功' });
        return;
      }
      promptAction.showToast({ message: '已移出 ' + done + ' 本' });
    }).catch((err: Object): void => {
      this.removing = false;
      promptAction.showToast({ message: '移出失败：' + (err as BusinessError).message });
    });
  }

  /**
   * 管理态操作条（顶栏下方常驻一条，Dim.toolbarH 高）。
   * 做在页面内顶部而非悬浮底部：底部 16..72vp 是 Tab 悬浮胶囊的地盘（r6 真机取证）。
   *
   * s126 缺陷①（用户 m00870）：**底色从 cardColor 改成 Theme.background（页面根容器同一个令牌）**，
   * 并由宿主 Index 在管理态期间用 forceSolid 钉住顶栏的实底档（s127 起 flatBackground 已恒 true
   * = 顶栏实底档与页面底色本就同源，管理态只需再排除玻璃材质）。原来这里三段不同源 —— 顶栏（未滚动 = 透明 + THIN 磨砂 / 滚动后 = cardColor 实底）、
   * 本条（cardColor 实底）、网格区（Theme.background）⇒「管理页面的上下都比其本身更白，向下滚动后
   * 才与上方恢复一致」就是这三段在滚动前后重新配对的结果。三段同值后，滚动前后不可能再脱节；
   * 条的边界只留一条 1px 分隔线（不再靠色块分离，避免又出现一块"更白/更暗"的皮）。
   */
  @Builder
  ManageBar() {
    Row() {
      Text('已选 ' + this.selIds.length + ' 项')
        .fontSize(Type.subtitleS)
        .fontWeight(Type.subtitleSWeight)
        .fontColor(Theme.text1(this.isDark))
        .maxLines(1)
        .layoutWeight(1)

      Text(this.selIds.length >= this.list.length && this.list.length > 0 ? '取消全选' : '全选')
        .fontSize(Type.subtitleS)
        .fontColor(Theme.brandOf(this.isDark))
        .height(Dim.backHit)
        .padding({ left: Gap.sm, right: Gap.sm })
        .clickEffect({ level: ClickEffectLevel.LIGHT })
        .onClick(() => {
          this.toggleSelectAll();
        })

      Text('移出书架')
        .fontSize(Type.subtitleS)
        .fontColor(this.selIds.length > 0 ? Theme.error : Theme.text3(this.isDark))
        .height(Dim.backHit)
        .padding({ left: Gap.sm, right: Gap.sm })
        .clickEffect({ level: ClickEffectLevel.LIGHT })
        .enabled(this.selIds.length > 0 && !this.removing)
        .onClick(() => {
          this.confirmRemoveSelected();
        })

      Text('退出管理')
        .fontSize(Type.subtitleS)
        .fontColor(Theme.text2(this.isDark))
        .height(Dim.backHit)
        .padding({ left: Gap.sm, right: Gap.sm })
        .clickEffect({ level: ClickEffectLevel.LIGHT })
        .onClick(() => {
          this.exitEditing();
        })
    }
    .width('100%')
    .height(Dim.toolbarH)
    .padding({ left: Dim.pagePadding, right: Dim.pagePadding })
    .backgroundColor(Theme.background(this.isDark))
    .border({ width: { bottom: 1 }, color: Theme.dividerColor(this.isDark) })
  }

  @Builder
  CoverCell(item: MangaSummary) {
    Column() {
      Stack({ alignContent: Alignment.BottomEnd }) {
        // s124 需求 2（用户 m00271）：没有封面 ⇒ 铺该图源的默认封面，不再兜 $r('app.media.ic_app')
        // （app 图标跟这本书、跟它的源都没关系 = 用户眼里的"白屏/占位图"）。
        // ★只在**有封面**时才挂这枚带 sharedTransition 的真实 Image：共享元素转场要求两端各一枚
        // 真实节点且 id 成对，没有图可飞就不该占这个 id（书架封面无受控缓存那条开放项不变，
        // 见 view/common/CoverImage.ets 文件头的说明）。
        if (item.coverUrl.length === 0) {
          SourceCover({
            sourceId: item.sourceId,
            sourceName: this.sourceNameOf(item.sourceId),
            radius: Rad.sm,
            glyphSize: 26
          })
        } else {
          Image(item.coverUrl.length > 0 ? item.coverUrl : $r('app.media.ic_app'))
            .width('100%')
            .aspectRatio(Dim.coverRatio)
            .objectFit(ImageFit.Cover)
            .borderRadius(Rad.sm)
            .backgroundColor(Theme.coverColor(this.isDark))
            .draggable(false)
            // re-ui：封面换官方图片内容过渡（@since 21，image.d.ts:1722）—— 占位色 → 真图
            // 淡入而非硬切；配合下方 1px 内描边，浅色模式下封面不再"糊"进白底。
            .contentTransition(ContentTransitionEffect.OPACITY)
            // s124 需求 1：选中态走**属性级**表达式（不只看徽标那个 if 分支）⇒ V1 的属性刷新
            // 是这一套里最稳的一条路，万一条件渲染的刷新边界出问题，这圈品牌描边仍然如实反映选中集。
            // ★s127 实测：这句「万一」真的发生了（@Builder 值传参不随 selIds 刷新 = 只有描边没有勾，
            //   见下面徽标那段的说明）。这圈描边就是当时留下的一半正确答案，徽标现改为内联条件渲染。
            // 管理态下才可能出现（宽 2），非管理态恒 0 ⇒ 与 re-ui 那条 1px 描边互不干扰。
            .border({
              width: this.editing && this.isSelected(item) ? 2 : 0,
              color: Theme.brandOf(this.isDark)
            })
            // re-ui：一层极淡投影把封面从页面底色上"抬"起来。画在 Image 本身（不是外层 Stack）
            // 才会跟随封面圆角，画在 Stack 上会得到一圈直角方影。阴影色走 Theme.shadowCard。
            .shadow({ radius: Gap.md, color: Theme.shadowCard(this.isDark), offsetY: Gap.xs, offsetX: 0 })
            // s30 第 7 条「从哪来、到哪去」：这枚封面与详情页头图共享同一条转场线（id 规则 =
            // 'cover_' + sourceId + '_' + 作品 id，两边必须逐字符一致；带 sourceId 是因为不同源的
            // 作品 id 会撞号）。API = sharedTransition（common.d.ts:20241，@since 7，classic router 兼容）。
            // ★ id 只能配在两页各一枚组件上：详情页「相关推荐」那批 DetailCover 刻意**不带** id，
            //   否则一页内同 id 超两枚 = 撞 SDK 上限，转场会挑错目标。
            // s31 第 6 条（用户原话「从书架点开书本和关闭书本的时候动画应当统一……适当放缓动画速度」）：
            // 时长从 contentIn(220) 换 pageHero(360)，与 pages/DetailPage.ets 头图那一枚**逐字同参**。
            // 为什么必须两边同值：共享元素两端各自的 options 里 duration/curve 谁生效由框架决定，
            // 两边不同值时进入与退出的观感会不对称（这正是用户说的「点开是一套、关闭是另一套」）。
            .sharedTransition('cover_' + item.sourceId + '_' + item.id, {
              duration: Anim.pageHero,
              curve: Anim.curveEaseOut(),
              type: SharedTransitionEffectType.Exchange,
              // s32 第 1 条：飞行的封面必须压在目标页之上（默认 0 会被目标页不透明根底盖住
              // ⇒ 返回时看不见封面飞回，只剩淡出 = 两个方向观感不一致）。三处同值。
              zIndex: Anim.heroZ
            })
        }

        // s124 需求 1：管理态下的选中徽标。★用 position 定位而不是换 Stack 的 alignContent：
        // 右下角已有一条进度胶囊（Alignment.BottomEnd），一个 Stack 只有一个 alignContent。
        //
        // s127 缺陷①（用户 m00271 批次回传「除第一本外只有四面加粗的选中标识、没有勾」）：
        // ★★这里**刻意内联两支 if/else，不走 @Builder + 值传参**。原来写成
        // `this.SelectBadge(this.isSelected(item))` —— @Builder 的普通入参是**一次性值快照**，
        // 框架的节点级依赖只在「求值这段 build 时读到过的状态变量」上登记；把 boolean 当参数
        // 传进去，selIds 变化后框架认为参数不变 ⇒ 不重建那支 if，于是**勾永远停在进管理态
        // 那一刻选中的第一本**（第一本恰好是长按进去时选中的，所以它一直对；后来点选的本
        // 只更新了封面那圈**属性级**描边 —— 描边写在 Image 的属性表达式里、每次重算都重新
        // 求值，所以「四面加粗但没有勾」= 属性刷新到位、条件渲染没跟上，正是这条因果的两半）。
        // 内联后 this.isSelected(item) 直接在 CoverCell 的 build 体里求值 ⇒ selIds 一变即重建。
        if (this.editing && this.isSelected(item)) {
          SymbolGlyph($r('sys.symbol.checkmark'))
            .fontSize(14)
            .fontColor([Theme.white])
            .width(20)
            .height(20)
            .borderRadius(Rad.circle)
            .backgroundColor(Theme.brandOf(this.isDark))
            .accessibilityText('已选中')
            .position({ x: Gap.sm, y: Gap.sm })
        } else if (this.editing) {
          Column() {
          }
          .width(20)
          .height(20)
          .borderRadius(Rad.circle)
          .backgroundColor('#33000000')
          .border({ width: 1.5, color: Theme.white })
          .accessibilityText('未选中')
          .position({ x: Gap.sm, y: Gap.sm })
        }

        // scan-fix(C5): 进度角标改为在 build 体内**直读 progressMap**(节点级依赖)。
        // 旧写法 progressText 在 ForEach itemGenerator 里算好、经 @Builder 标量入参传入 =
        // 一次性快照;且 key 不含进度 ⇒ reload 换 progressMap 引用后子树不重建,
        // 角标冻结在首渲染的页码(读到第 50 页回书架刷新,角标还是旧的)。
        // 与 s127 选中徽标内联化同款修法:体内直读 @State ⇒ 引用一变即重建。
        if (this.progressText(item.id).length > 0) {
          // re-ui：进度角标改成「胶囊 + 品牌淡光」，字号走 Caption_M，间距走 Gap/Rad 令牌
          Text(this.progressText(item.id))
            .fontSize(Type.captionM)
            .fontWeight(Type.captionLWeight)
            .fontColor(Theme.white)
            .backgroundColor(Theme.scrim)
            .borderRadius(Rad.pill)
            .padding({ left: Gap.sm, right: Gap.sm, top: Gap.xs / 2, bottom: Gap.xs / 2 })
            .margin({ right: Gap.sm, bottom: Gap.sm })
            .maxLines(1)
        }
      }
      .width('100%')

      Text(this.cvtShow(item.title))
        // re-ui：Body_S（12/Regular）+ 官方行高比例，字号与行距不再手抄
        .fontSize(Type.bodyS)
        .fontColor(Theme.text1(this.isDark))
        .maxLines(2)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .lineHeight(Gap.lg)
        .margin({ top: Gap.xs + 2 })
        .width('100%')
        .textAlign(TextAlign.Start)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
    // C6-②：点按反馈（系统触感缩放，A7）
    .clickEffect({ level: ClickEffectLevel.LIGHT })
    .onClick(() => {
      // s124 需求 1：管理态下点封面 = 切换选中；非管理态维持「点封面进详情」。
      if (this.editing) {
        this.toggleSelect(item);
        return;
      }
      this.openManga(item);
    })
    // 新七条第 5 条：长按 = 处理「移出这一本」。TapGesture 与 LongPressGesture 系统本身互不冲突，
    // 这里**不要**用 GestureGroup 串（串成 EXCLUDE 会让点按进详情失效，同 SearchPage.ets:731 的口径）。
    // s124 需求 1 起改为**进管理态并选中**：官方「列表/网格批量操作」的入口就是长按，
    // 一次长按换一次确认框太轻（要清 50 本得长按 50 次），换进管理态后单本删除仍在管理态里做得到。
    .gesture(
      LongPressGesture({ duration: 400 })
        .onAction((): void => {
          this.enterEditing(item);
        })
    )
  }

  build() {
    Column() {
      if (this.loading) {
        LoadingView({ text: '正在加载书架…' })
          .layoutWeight(1)
      } else if (this.errorMsg.length > 0) {
        ErrorView({
          msg: this.errorMsg,
          onRetry: () => {
            this.reload();
          }
        })
          .layoutWeight(1)
      } else if (!this.loadedOnce) {
        // 第 3 条：既没成功也没报错（两次重载交错的窗口）⇒ 继续显示加载态，绝不显示「书架还是空的」
        LoadingView({ text: '正在加载书架…' })
          .layoutWeight(1)
      } else if (this.list.length === 0) {
        // ===== r6（用户第七条反馈；**用户的判断是对的**）=====
        // 反馈原文：底栏中间一块蓝，「1、仅书架有此问题；2、导入书本后该问题消失」。
        // 真因不在底栏：本页空态的行动点原来是**贴在页面底部**的一枚实心品牌蓝胶囊，
        // 而一级页底栏是 barOverlap(true) 的半透明悬浮胶囊、占屏幕底部
        // 16..72vp（Dim.floatingBarBottom..Dim.contentBottomReserve）
        // ⇒ 实心蓝从胶囊底下透出来，被读成"底栏里一个点不动的蓝色选中标记"。
        // 两条现象由此全解：全站只有书架页有贴底的实心色块；导入书后空态整支不渲染 ⇒ 蓝消失。
        // 真机取证（浅色截图 1311x290，3.25px/vp）：蓝板 x 505..800 = 80vp 宽、
        // 水平居中于胶囊（胶囊 x 263..1057 中心 660 vs 蓝板中心 652）、纵向覆盖胶囊整高
        // y 47..234。改前按钮宽 = 3 字 14fp(42) + 左右各 16（那里原本连着写了**两条**
        // .padding，后写的 16 覆盖掉前面的 Gap.xl，实际生效 16）≈ 74vp —— 与 80 的差值
        // 是胶囊材质把边缘糊开。顺手把那条重复的 .padding 删了（Gap.xl=24 才是本意，
        // 与 ErrorView「重试」按钮同口径）。
        // r2/r3/r4/r5 四轮全打在底栏上（撤 lightColor / 撤 systemMaterial / 底栏退回 main），
        // 全部无效，因为来源在页面层。这里改的是几何：托盘 + 文案 + 行动点成一个组、
        // 整组垂直居中 ⇒ 实心色块在任何 ROM 上都不可能进入底部 72vp，
        // 比"把 bottom 抬到 contentBottomReserve + Gap.xl"稳（后者依赖 ROM 对
        // barBottomMargin 的具体实现，且空态会明显下坠）。
        Column() {
          // EmptyView 内部是 height('100%') + 居中 ⇒ 给它一个**固定高的容器**，让那个 100%
          // 明确解析成容器高（外部属性与内部 100% 谁生效不依赖实现细节，组高才是确定的）。
          Column() {
            EmptyView({
              text: '书架还是空的',
              hint: '去「发现」找一部漫画加入书架吧'
            })
          }
          .width('100%')
          .height(EMPTY_GROUP_TRAY_H)
          // re-ui：空态行动点改成品牌色胶囊按钮（反馈走官方 clickEffect 水波）
          Text('去发现')
            .fontSize(Type.subtitleS)
            .fontWeight(Type.subtitleSWeight)
            .fontColor(Theme.white)
            .height(Dim.toolbarH)
            .padding({ left: Gap.xl, right: Gap.xl })
            .backgroundColor(Theme.brandOf(this.isDark))
            .borderRadius(Rad.circle)
            .clickEffect({ level: ClickEffectLevel.LIGHT })
            .margin({ top: Gap.xl })
            .onClick(() => {
              // s5g 页签顺序：0 书架 / 1 发现 / 2 云收藏 / 3 更多 ⇒ 去发现 = 1
              this.onRequestTab(1);
            })
        }
        .width('100%')
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        Column() {
          // 新七条第 5 条（lead 补，11-12 17:05）：长按是隐藏触点，UI 上零提示 = 用户找不到删除入口。
          // 只在「有书」这一支出现（空态不需要），一行灰字不吃高度。
          // s124 需求 1：管理态下这一行换成**操作条**（已选 N 项 / 全选 / 移出书架 / 退出管理），
          // 提示语同步改成「进管理态」的说法（原来写的是「移出书架」，现在长按不再直接删）。
          if (this.editing) {
            this.ManageBar();
          } else {
            Text('长按封面可批量管理')
              .fontSize(Type.bodyS)
              .fontColor(Theme.text3(this.isDark))
              .width('100%')
              .textAlign(TextAlign.Start)
              .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: Gap.xs / 2 })
          }
          Refresh({ refreshing: $$this.refreshing }) {
            Grid(this.gridScroller) {
              ForEach(this.list, (item: MangaSummary, index: number) => {
                GridItem() {
                  // scan-fix(C5): progress 标量入参已删(见 CoverCell 内联说明)
                  this.CoverCell(item);
                }
                // C6-③：网格项进场（A6 220ms + ease-out），滚动/刷新后新条目淡入上浮。
                // re-ui：前 12 项走 Anim.staggerIn(index)（每行 26ms 错峰，首屏像"铺开"）；
                // 第 13 项起走 Anim.plainIn()（不带 delay）。
                // ★ 为什么尾部必须换掉 staggerIn：TransitionEffect 没有"进场/退场分开配"的入口，
                //   delay 对退场同样生效。书架是全站唯一有删除（长按移出）的列表，若尾部条目
                //   也带 12×26=312ms 的 delay，删掉一本后其余封面要僵 312ms 才开始回流，
                //   观感像"没删掉"。尾部用无 delay 档把退场压回 220ms。
                .transition(index < Anim.staggerCap ? Anim.staggerIn(index) : Anim.plainIn())
              }, (item: MangaSummary) => item.sourceId + '_' + item.id)
            }
            .columnsTemplate('1fr 1fr 1fr')
            .columnsGap(Dim.gridGap)
            .rowsGap(16)
            // C6-④：底部预留 = 悬浮胶囊底距 16 + 胶囊高 56 ⇒ 末行不被胶囊遮挡（V15）
            .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: 12, bottom: Dim.contentBottomReserve })
            .width('100%')
            .height('100%')
            .scrollBar(BarState.Off)
            // C6-①：顶栏斜坡（Grid 回调是每帧增量 ⇒ 读 scroller 的累计偏移）
            // T1：同一个累计偏移交给 TabAutoHide 判方向（s5i：收起由它显式执行，不是框架自动收）
            .onDidScroll((_offset: number, state: ScrollState) => {
              const y: number = this.gridScroller.currentOffset().yOffset;
              Anim.reportTopBar(y);
              TabAutoHide.onScroll(TabAutoHide.IDX_SHELF, y, state);
            })
            // T1：Grid 只有在「有书」时才挂载，aboutToAppear 那次 bind 可能落空 ⇒ 挂载后补一次
            .onAppear(() => {
              TabAutoHide.flush();
            })
          }
          .onRefreshing(() => {
            this.reload();
          })
          .layoutWeight(1)
        }
        .width('100%')
        .layoutWeight(1)
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.background(this.isDark))
    // re-ui 二轮（真机回传缺陷①）：**这里不再叠氛围渐变**。
    // 上一轮给根节点叠了一条 linearGradient 品牌光带，本意是让大面积底色别太平，
    // 但真机两档都拍出来了：浅色档在页高 12%-30% 出现一条横贯全宽的蓝色带
    //（中轴取色 #AFC7F7，与两侧 #F2F3F5 差 dB-R≈72），深色档同位置是 #071021 的蓝雾。
    // 全屏性装饰一旦偏色就是"不明原因的蓝色区块"，用户明确判为缺陷 ⇒ 整条撤掉，
    // 只留不透明实底；层次改由卡片描边 + 投影 + 分组标记条承担（更多页那套观感）。
  }
}