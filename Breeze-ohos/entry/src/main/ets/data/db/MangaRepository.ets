/**
 * 职责：书架 / 漫画元数据 / 阅读进度 / 章节缓存的全部读写，UI 层唯一的数据访问入口。
 * 替换原 Flutter 依赖：objectbox（Box<UnifiedComicFavorite>/<UnifiedComicHistory> 的 put/remove/query）。
 * 依据系统 Kit：@kit.ArkData (relationalStore + RdbPredicates)。
 *
 * ---- ObjectBox 实体 -> 表 映射（原 Breeze/lib/object_box/model.dart）----
 * UnifiedComicFavorite { uniqueKey,source,comicId,title,description,cover,creator,metadata,createdAt,deleted }
 *   -> bookshelf (主键 manga_id)                        // 收藏 = 书架一行；metadata 里的 tags 落到 tags 列
 *   -> manga     (主键 manga_id)                        // 同一份元数据的缓存副本，供详情页/发现页复用
 *      source -> source_id, comicId -> manga_id, cover -> cover_url, creator -> author
 * UnifiedComicHistory { uniqueKey,source,comicId,chapterId,chapterTitle,chapterOrder,pageIndex,lastReadAt,updatedAt }
 *   -> read_progress (主键 manga_id)                     // 每部漫画只保留最后一条进度，等价于原 uniqueKey 去重
 *      chapterId -> chapter_id, pageIndex -> page, lastReadAt/updatedAt -> updated_at
 *   -> chapter (主键 chapter_id)                         // 章节列表离线缓存（原实现每次向源实时拉取）
 * ObjectBox 的自增 @Id 全部弃用：业务主键直接作为 TEXT 主键，跨端/跨源不会冲突。
 */
import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { DbHelper, TABLE_MANGA, TABLE_BOOKSHELF, TABLE_PROGRESS, TABLE_CHAPTER } from './DbHelper';
import { MangaSummary, ReadProgress, ChapterInfo } from '../model/Models';
import { encodeTags, decodeTags } from '../../util/JsonUtil';
import { Logger } from '../../util/Logger';

/** manga / bookshelf 共用的列顺序，供 query 时显式指定。 */
const COLS_MANGA: string[] = ['manga_id', 'source_id', 'title', 'author', 'cover_url', 'description', 'tags'];
/** v2：进度表带 source_id / title 最小元数据（bug④ 修法，见 DbHelper.MIGRATIONS）。 */
const COLS_PROGRESS: string[] = ['manga_id', 'chapter_id', 'page', 'source_id', 'title', 'updated_at'];
/** 万一迁移没跑成（老库 + ALTER 失败）时的降级列集：少了元数据但页面还能出内容，不能整页报错。 */
const COLS_PROGRESS_LEGACY: string[] = ['manga_id', 'chapter_id', 'page', 'updated_at'];
const COLS_CHAPTER: string[] = ['chapter_id', 'manga_id', 'title', 'chapter_index'];

export class MangaRepository {
  private static instance: MangaRepository | null = null;

  static getInstance(): MangaRepository {
    if (MangaRepository.instance === null) {
      MangaRepository.instance = new MangaRepository();
    }
    return MangaRepository.instance;
  }

  /** 幂等：内部转交 DbHelper，重复调用安全。 */
  async init(context: common.UIAbilityContext): Promise<void> {
    await DbHelper.getInstance().init(context);
  }

  // ---------------------------------------------------------------- 书架

  /** 书架列表，按加入时间倒序。 */
  async listBookshelf(): Promise<MangaSummary[]> {
    try {
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_BOOKSHELF);
      predicates.orderByDesc('added_at');
      const rs: relationalStore.ResultSet =
        await this.queryRows(predicates, TABLE_BOOKSHELF, 'ORDER BY added_at DESC', COLS_MANGA);
      const list: MangaSummary[] = [];
      try {
        while (rs.goToNextRow()) {
          list.push(this.rowToManga(rs));
        }
      } finally {
        rs.close();
      }
      return list;
    } catch (err) {
      throw this.wrap(err, '读取书架失败');
    }
  }

  /**
   * s125 性能 P13：一次问「这批 id 里哪些已经在书架上」，返回已在册的那些（Map 形态与
   * getMangaByIds 一致，不用 Set 是为了避开 ArkTS 侧对集合类型作返回值时的额外约束）。
   * 用途 = data/cloud/CloudFavoriteSync.ets 的同步循环：那里原先对每一条云端收藏都
   * await isInBookshelf(id) 一次 ⇒ 与 addToBookshelf 自身的两次写叠成**双重 N+1**
   *   （PERF_SCAN P13），云端 200 条就是 200 次查询 + 400 次写，还要挤在 180s 总超时里。
   * ★ 与 isInBookshelf 同一口径：只按 manga_id 判（bookshelf 主键 = manga_id，跨源同款视为同一条）。
   * ★ 失败**照抛**（与 getMangaByIds「吞掉返回部分结果」刻意不同）：这里的调用方正在写库，
   *   把「查不出来」当成「都不在册」会让 res.added 虚高、且掩盖真实故障；旧路径本来也是抛。
   */
  async bookshelfIdsAmong(ids: string[]): Promise<Map<string, boolean>> {
    const found: Map<string, boolean> = new Map<string, boolean>();
    if (ids.length === 0) {
      return found;
    }
    const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
    const BATCH: number = 100;
    try {
      for (let start: number = 0; start < ids.length; start += BATCH) {
        const stop: number = start + BATCH < ids.length ? start + BATCH : ids.length;
        const marks: string[] = [];
        const args: relationalStore.ValueType[] = [];
        for (let i: number = start; i < stop; i++) {
          const one: string = ids[i];
          if (one.length === 0 || found.has(one)) {
            continue;
          }
          marks.push('?');
          args.push(one);
        }
        if (marks.length === 0) {
          continue;
        }
        const sql: string = 'SELECT manga_id FROM ' + TABLE_BOOKSHELF
          + ' WHERE manga_id IN (' + marks.join(',') + ')';
        const rs: relationalStore.ResultSet = await store.querySql(sql, args);
        try {
          while (rs.goToNextRow()) {
            found.set(rs.getString(rs.getColumnIndex('manga_id')), true);
          }
        } finally {
          rs.close();
        }
      }
    } catch (err) {
      throw this.wrap(err, '批量查询书架状态失败');
    }
    return found;
  }

  async isInBookshelf(id: string): Promise<boolean> {
    try {
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_BOOKSHELF);
      predicates.equalTo('manga_id', id);
      const rs: relationalStore.ResultSet = await store.query(predicates, ['manga_id']);
      try {
        return rs.goToNextRow();
      } finally {
        rs.close();
      }
    } catch (err) {
      throw this.wrap(err, '查询书架状态失败');
    }
  }

  /** 加入书架：同时写入 manga 缓存；已存在则只刷新元数据、保留原 added_at（不改变排序）。 */
  async addToBookshelf(m: MangaSummary): Promise<void> {
    try {
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      const now: number = Date.now();
      await this.upsertManga(m);

      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_BOOKSHELF);
      predicates.equalTo('manga_id', m.id);
      const changed: number = await store.update(this.toBookshelfBucket(m, -1), predicates);
      if (changed === 0) {
        await store.insert(TABLE_BOOKSHELF, this.toBookshelfBucket(m, now));
      }
    } catch (err) {
      throw this.wrap(err, '加入书架失败');
    }
  }

  async removeFromBookshelf(id: string): Promise<void> {
    try {
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_BOOKSHELF);
      predicates.equalTo('manga_id', id);
      await store.delete(predicates);
    } catch (err) {
      throw this.wrap(err, '移出书架失败');
    }
  }

  /**
   * 批量移出书架（s124 需求 1：书架批量管理）。
   *
   * 为什么是「分批并发单条 delete」而不是 predicates.in(...)：RdbPredicates 的 in 在本仓从未用过，
   * 且 SDK 声明文件的对应方法行本机 grep 取不到证据（s124 实测）⇒ 不押未验证 API。
   * 每条 delete 走 manga_id 主键（bookshelf 主键 = manga_id），单条成本极低；每批 8 条并发
   * ⇒ 500 本 = 63 批，全程不阻塞 UI（都是 Promise，await 在主线程之外）。
   * 语义：单条失败不中断整批（部分成功比整批回滚更符合「批量清理」的直觉，
   * 且失败的那几行仍在书架上，用户看得见），返回**成功删除的条数**由调用方决定怎么报。
   * 只删 bookshelf 表这一行：阅读进度（read_progress）与漫画元数据缓存（manga）一律不动，
   * 与 removeFromBookshelf 同口径（"移出书架"不等于"删数据"）。
   */
  async removeManyFromBookshelf(ids: string[]): Promise<number> {
    if (ids.length === 0) {
      return 0;
    }
    const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
    let done: number = 0;
    let firstErr: Object | null = null;
    const BATCH: number = 8;
    for (let start: number = 0; start < ids.length; start += BATCH) {
      const end: number = start + BATCH;
      const stop: number = end < ids.length ? end : ids.length;
      const jobs: Promise<void>[] = [];
      for (let i: number = start; i < stop; i++) {
        const one: string = ids[i];
        if (one.length === 0) {
          continue;
        }
        jobs.push(this.deleteOneRow(store, one).then((): void => {
          done = done + 1;
        }).catch((err: Object): void => {
          if (firstErr === null) {
            firstErr = err;
          }
        }));
      }
      await Promise.all(jobs);
    }
    if (done === 0 && firstErr !== null) {
      // 一条都没删掉 ⇒ 当成失败抛出，让 UI 说「移出失败」而不是报「已移出 0 本」
      throw this.wrap(firstErr as Object, '移出书架失败');
    }
    return done;
  }

  /** 批量删的最小单元：按主键删一行。单独拆出来是为了让上面那批 Promise 各自独立。 */
  private deleteOneRow(store: relationalStore.RdbStore, id: string): Promise<void> {
    const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_BOOKSHELF);
    predicates.equalTo('manga_id', id);
    return store.delete(predicates).then((): void => {});
  }

  // ---------------------------------------------------------------- 漫画元数据

  /** 插入或更新漫画元数据缓存。 */
  async upsertManga(m: MangaSummary): Promise<void> {
    try {
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      const bucket: relationalStore.ValuesBucket = this.toMangaBucket(m, Date.now());
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_MANGA);
      predicates.equalTo('manga_id', m.id);
      const changed: number = await store.update(bucket, predicates);
      if (changed === 0) {
        await store.insert(TABLE_MANGA, bucket);
      }
    } catch (err) {
      throw this.wrap(err, '保存漫画信息失败');
    }
  }

  /**
   * s125 性能 P05：一次拿回一批 id 的元数据。原先两个调用方（pages/HistoryPage.ets:127 阅读记录、
   * view/home/HomePage.ets:60 首页「继续阅读」）都在 for 里逐条 await getManga
   * ⇒ N 条历史 = N 次串行查询往返（每次一趟 RdbPredicates 构造 + ResultSet 开合），
   *   200 条就是 201 次排队，而且整页数据要等循环跑完才换引用。
   *
   * ★ 返回 Map 而不是数组：调用方各自按自己的顺序对齐（历史 = updated_at 倒序），
   *   Map 取不到 = manga 表没这行 —— 与 getManga 返回 null 完全同一个语义，
   *   调用方那条「读过但没加书架」的回退分支（bug④ 修法）一字不用改。
   * ★ 每批 100 个占位符：SQL 变量数有上限（batchInsert 的官方文档也写明参数总量有硬上限，
   *   SELECT 侧同理），分批而不是赌上限，与 removeManyFromBookshelf 的分批口径一致。
   * ★ 单批查询失败 ⇒ 返回已拿到的部分、不抛：阅读记录页因为「查不到元数据」而整页报错
   *   正是 bug④ 的老症状，绝不能在这里复现（页面按各自的回退分支显示 = 少几本书名/封面）。
   * ★ 刻意不做 LEFT JOIN 版本：listHistory 的「v2 列失败退 v1 列」降级（queryProgress）
   *   要在 JOIN 里同样保留就得复制一套列集判断，改动面比这次优化本身还大。
   */
  async getMangaByIds(ids: string[]): Promise<Map<string, MangaSummary>> {
    const map: Map<string, MangaSummary> = new Map<string, MangaSummary>();
    if (ids.length === 0) {
      return map;
    }
    const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
    const BATCH: number = 100;
    for (let start: number = 0; start < ids.length; start += BATCH) {
      const stop: number = start + BATCH < ids.length ? start + BATCH : ids.length;
      const marks: string[] = [];
      const args: relationalStore.ValueType[] = [];
      for (let i: number = start; i < stop; i++) {
        const one: string = ids[i];
        if (one.length === 0 || map.has(one)) {
          continue;
        }
        marks.push('?');
        args.push(one);
      }
      if (marks.length === 0) {
        continue;
      }
      const sql: string = 'SELECT ' + COLS_MANGA.join(',') + ' FROM ' + TABLE_MANGA
        + ' WHERE manga_id IN (' + marks.join(',') + ')';
      try {
        const rs: relationalStore.ResultSet = await store.querySql(sql, args);
        try {
          while (rs.goToNextRow()) {
            const m: MangaSummary = this.rowToManga(rs);
            map.set(m.id, m);
          }
        } finally {
          rs.close();
        }
      } catch (err) {
        // 只记日志不抛：宁可少几本元数据（调用方有回退），不能让一次 IN 查询失败掀掉整页
        this.wrap(err, '批量读取漫画信息失败（降级为部分结果）');
        return map;
      }
    }
    return map;
  }

  /** 读缓存中的漫画元数据，未命中返回 null（调用方随后走网络）。 */
  async getManga(id: string): Promise<MangaSummary | null> {
    try {
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_MANGA);
      predicates.equalTo('manga_id', id);
      const rs: relationalStore.ResultSet = await store.query(predicates, COLS_MANGA);
      try {
        if (rs.goToNextRow()) {
          return this.rowToManga(rs);
        }
        return null;
      } finally {
        rs.close();
      }
    } catch (err) {
      throw this.wrap(err, '读取漫画信息失败');
    }
  }

  // ---------------------------------------------------------------- 阅读进度

  /**
   * 保存阅读进度（每部漫画仅一行，覆盖式）。
   * sourceId / title 由阅读器透传，随进度一起落库 —— 这样「读过但没加书架」的书在阅读记录里
   * 也有内容可显示（bug④ 空白页的根因就是 manga 表没这些书的行）。两个参数可空是为了
   * 兼容历史调用点；空值只是少显示书名，不影响进度本身。
   */
  async saveProgress(mangaId: string, chapterId: string, page: number,
    sourceId: string = '', title: string = ''): Promise<void> {
    try {
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      const bucket: relationalStore.ValuesBucket = {
        'manga_id': mangaId,
        'chapter_id': chapterId,
        'page': page,
        'source_id': sourceId,
        'title': title,
        'updated_at': Date.now()
      };
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_PROGRESS);
      predicates.equalTo('manga_id', mangaId);
      try {
        const changed: number = await store.update(bucket, predicates);
        if (changed === 0) {
          await store.insert(TABLE_PROGRESS, bucket);
        }
      } catch (inner) {
        // 降级路径：极老库上 v2 迁移未生效（ALTER 失败）⇒ 少两列也必须把进度写进去
        const legacy: relationalStore.ValuesBucket = {
          'manga_id': mangaId,
          'chapter_id': chapterId,
          'page': page,
          'updated_at': Date.now()
        };
        const changed2: number = await store.update(legacy, predicates);
        if (changed2 === 0) {
          await store.insert(TABLE_PROGRESS, legacy);
        }
      }
    } catch (err) {
      throw this.wrap(err, '保存阅读进度失败');
    }
  }

  async getProgress(mangaId: string): Promise<ReadProgress | null> {
    try {
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_PROGRESS);
      predicates.equalTo('manga_id', mangaId);
      const rs: relationalStore.ResultSet = await store.query(predicates, COLS_PROGRESS);
      try {
        if (rs.goToNextRow()) {
          return this.rowToProgress(rs);
        }
        return null;
      } finally {
        rs.close();
      }
    } catch (err) {
      throw this.wrap(err, '读取阅读进度失败');
    }
  }

  /** 阅读历史，按 updatedAt 倒序。 */
  async listHistory(): Promise<ReadProgress[]> {
    try {
      const rs: relationalStore.ResultSet = await this.queryProgress('ORDER BY updated_at DESC');
      const list: ReadProgress[] = [];
      try {
        while (rs.goToNextRow()) {
          list.push(this.rowToProgress(rs));
        }
      } finally {
        rs.close();
      }
      return list;
    } catch (err) {
      throw this.wrap(err, '读取阅读历史失败');
    }
  }

  /**
   * scan-fix(C20): 可显示阅读记录条数的**权威口径**——与 HistoryPage 的显示过滤同一判据:
   * 「manga 表与进度行都没有 sourceId」的残留行不计入(那种行点进去必然「图源未就绪」)。
   * readHistoryCount 角标的三个写者(BookshelfPage / MinePage / HistoryPage)自此同源,
   * 不再各写一套。v1 老库(read_progress 无 source_id 列)自动退到只判 manga 侧的口径。
   * 失败返 -1(调用方保持原值,绝不写 0——与 MinePage 第 4 条同一纪律)。
   */
  async countDisplayableHistory(): Promise<number> {
    try {
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      try {
        return await this.countHistorySql(store,
          'SELECT COUNT(*) AS c FROM ' + TABLE_PROGRESS + ' p LEFT JOIN ' + TABLE_MANGA +
          ' m ON p.manga_id = m.manga_id' +
          " WHERE COALESCE(NULLIF(m.source_id, ''), p.source_id) <> ''");
      } catch (err) {
        // v1 老库:read_progress 没有 source_id 列 ⇒ 主 SQL 必炸,退到只判 manga 侧
        return await this.countHistorySql(store,
          'SELECT COUNT(*) AS c FROM ' + TABLE_PROGRESS + ' p LEFT JOIN ' + TABLE_MANGA +
          ' m ON p.manga_id = m.manga_id' +
          " WHERE COALESCE(m.source_id, '') <> ''");
      }
    } catch (err) {
      Logger.ex('统计可显示阅读记录失败', err as Object);
      return -1;
    }
  }

  private async countHistorySql(store: relationalStore.RdbStore, sql: string): Promise<number> {
    const rs: relationalStore.ResultSet = await store.querySql(sql);
    let n: number = 0;
    try {
      while (rs.goToNextRow()) {
        n = rs.getLong(rs.getColumnIndex('c'));
      }
    } finally {
      rs.close();
    }
    return n;
  }

  /**
   * T3：清空全部阅读进度（read_progress 整表）。
   * 影响面：阅读记录页会空、书架封面的「第 N 页」角标会消失（两者同源，见 BookshelfPage.progressText）。
   * 不动书架列表与章节缓存 —— 用户清的是「读到哪了」，不是「我收藏了什么」。
   */
  async clearProgress(): Promise<void> {
    try {
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_PROGRESS);
      await store.delete(predicates);
    } catch (err) {
      throw this.wrap(err, '清空阅读记录失败');
    }
  }

  // ---------------------------------------------------------------- 章节缓存（附加能力）


  /**
   * 覆盖式保存某漫画的章节列表（先删后插，保证顺序与源一致）。
   *
   * s125 性能 P06：两条改动，都在「一册几百章」这个量级上才看得出。
   * ① batchInsert 代替 for 内逐条 insert —— 旧写法每章一趟 IPC + 一次隐式事务
   *   （每条 insert 自己就是一个自动提交事务），一章一次 fsync。
   *   ★ 每批 500 行的依据 = 官方硬约束原文「Write 32766 parameters per batch」：
   *     参数量 = 行数 × 列并集大小 = 500 × 5 = 2500，距 32766 有一倍以上余量；
   *     现役最大册约 1500 章 ⇒ 实际会切成 3 批。
   *   ★ batchInsert 官方语义「Returns -1 otherwise / returns immediately upon a failure」
   *     ⇒ 返回值 -1 是**不抛异常的失败**，必须自己判，否则「静默少一批章节」查都查不出来。
   * ② 整段包进一个显式事务（beginTransaction/commit/rollBack，均 @since 9、非 deprecated）
   *   —— 旧写法最坏情况是「delete 成功、第 200 章插入失败」⇒ 这本书的章节列表永久残缺，
   *     而详情页只有空态可看。有了事务，任何一步失败就整笔回滚，旧列表原样还在。
   *   ★ 用 RdbStore 上的同步 beginTransaction/commit/rollBack（void 版），不用 @since 14
   *     的 Transaction.commit()/rollback() Promise 版：那套接口名字是 rollback 小写 b，
   *     与本仓已经在用的 rollBack 拼写不同，混用容易踩；本仓 SDK 是 API 26，两套都在，
   *     取与既有代码同一形状的那套。
   *   ★ commit 单独 catch：SQLite 满（14800029）这类失败发生在 commit 落盘那一刻，
   *     不接住就会以「缓存章节列表失败」的名义抛出但不回滚 ⇒ 事务悬着影响后续写。
   *   ★ 事务内不得 await 长任务（持锁），这里只有 delete + 分批 insert，全是本地写。
   */
  async saveChapters(mangaId: string, chapters: ChapterInfo[]): Promise<void> {
    const BATCH: number = 500;
    let store: relationalStore.RdbStore | null = null;
    let inTx: boolean = false;
    try {
      store = DbHelper.getInstance().getStore();
      store.beginTransaction();
      inTx = true;
      const del: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_CHAPTER);
      del.equalTo('manga_id', mangaId);
      await store.delete(del);
      const now: number = Date.now();
      for (let start: number = 0; start < chapters.length; start += BATCH) {
        const stop: number = start + BATCH < chapters.length ? start + BATCH : chapters.length;
        const rows: relationalStore.ValuesBucket[] = [];
        for (let i: number = start; i < stop; i++) {
          const c: ChapterInfo = chapters[i];
          const bucket: relationalStore.ValuesBucket = {
            'chapter_id': c.id,
            'manga_id': c.mangaId,
            'title': c.title,
            'chapter_index': c.index,
            'updated_at': now
          };
          rows.push(bucket);
        }
        const n: number = await store.batchInsert(TABLE_CHAPTER, rows);
        if (n < 0) {
          throw new Error('batchInsert 返回 ' + n + '（第 ' + (start + 1) + '-' + stop + ' 章）');
        }
      }
      // commit 刻意放在同一个 try 里：SQLite 满（14800029）这类失败是在 commit 落盘那一刻
      // 才爆的，落在 try 内才会走到下面的 rollBack —— 否则事务悬空，后面每次写都受影响。
      store.commit();
      inTx = false;
    } catch (err) {
      if (inTx && store !== null) {
        try {
          store.rollBack();
        } catch (err3) {
          // 回滚本身失败只记日志：它改变不了「本次保存失败」这个结论，也不该盖掉原始错误
          this.wrap(err3, '章节事务回滚失败（附带信息）');
        }
      }
      throw this.wrap(err, '缓存章节列表失败');
    }
  }

  async listChapters(mangaId: string): Promise<ChapterInfo[]> {
    try {
      const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates(TABLE_CHAPTER);
      predicates.equalTo('manga_id', mangaId);
      predicates.orderByAsc('chapter_index');
      const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
      const rs: relationalStore.ResultSet = await store.query(predicates, COLS_CHAPTER);
      const list: ChapterInfo[] = [];
      try {
        while (rs.goToNextRow()) {
          const c: ChapterInfo = {
            id: rs.getString(rs.getColumnIndex('chapter_id')),
            mangaId: rs.getString(rs.getColumnIndex('manga_id')),
            title: rs.getString(rs.getColumnIndex('title')),
            index: rs.getLong(rs.getColumnIndex('chapter_index'))
          };
          list.push(c);
        }
      } finally {
        rs.close();
      }
      return list;
    } catch (err) {
      throw this.wrap(err, '读取章节列表失败');
    }
  }

  // ---------------------------------------------------------------- 内部

  /**
   * 统一的查询出口：优先用 RdbPredicates（契约要求），
   * 若某些 ROM 版本对"无条件谓词"支持异常，则回退到等价 SQL，保证列表页永远不白屏。
   */
  private async queryRows(predicates: relationalStore.RdbPredicates, table: string,
    orderSql: string, columns: string[]): Promise<relationalStore.ResultSet> {
    const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
    try {
      return await store.query(predicates, columns);
    } catch (err) {
      const be = err as BusinessError;
      Logger.w('RdbPredicates 查询失败(' + be.code + ')，回退 SQL：' + be.message);
      const sql: string = 'SELECT ' + columns.join(',') + ' FROM ' + table + ' ' + orderSql;
      return await store.querySql(sql);
    }
  }

  private toMangaBucket(m: MangaSummary, updatedAt: number): relationalStore.ValuesBucket {
    const bucket: relationalStore.ValuesBucket = {
      'manga_id': m.id,
      'source_id': m.sourceId,
      'title': m.title,
      'author': m.author,
      'cover_url': m.coverUrl,
      'description': m.description,
      'tags': encodeTags(m.tags),
      'updated_at': updatedAt
    };
    return bucket;
  }

  /** addedAt < 0 表示"不写 added_at"（更新已有行时保留原值），避免刷新元数据打乱书架排序。 */
  private toBookshelfBucket(m: MangaSummary, addedAt: number): relationalStore.ValuesBucket {
    if (addedAt < 0) {
      const partial: relationalStore.ValuesBucket = {
        'source_id': m.sourceId,
        'title': m.title,
        'author': m.author,
        'cover_url': m.coverUrl,
        'description': m.description,
        'tags': encodeTags(m.tags)
      };
      return partial;
    }
    const full: relationalStore.ValuesBucket = {
      'manga_id': m.id,
      'source_id': m.sourceId,
      'title': m.title,
      'author': m.author,
      'cover_url': m.coverUrl,
      'description': m.description,
      'tags': encodeTags(m.tags),
      'added_at': addedAt,
      'sort_index': addedAt
    };
    return full;
  }

  private rowToManga(rs: relationalStore.ResultSet): MangaSummary {
    const m: MangaSummary = {
      id: rs.getString(rs.getColumnIndex('manga_id')),
      sourceId: rs.getString(rs.getColumnIndex('source_id')),
      title: rs.getString(rs.getColumnIndex('title')),
      author: rs.getString(rs.getColumnIndex('author')),
      coverUrl: rs.getString(rs.getColumnIndex('cover_url')),
      description: rs.getString(rs.getColumnIndex('description')),
      tags: decodeTags(rs.getString(rs.getColumnIndex('tags')))
    };
    return m;
  }

  private rowToProgress(rs: relationalStore.ResultSet): ReadProgress {
    const p: ReadProgress = {
      mangaId: rs.getString(rs.getColumnIndex('manga_id')),
      chapterId: rs.getString(rs.getColumnIndex('chapter_id')),
      page: rs.getLong(rs.getColumnIndex('page')),
      // v2 两列：列缺失（老库迁移未生效）时给空串，读取方自己有回退，不在这抛
      sourceId: this.optStr(rs, 'source_id'),
      title: this.optStr(rs, 'title'),
      updatedAt: rs.getLong(rs.getColumnIndex('updated_at'))
    };
    return p;
  }

  /**
   * 读进度表：优先带 v2 两列，列不存在（迁移失败的老库）就退到 v1 四列。
   * 不这么做的话，一次 getColumnIndex 越界会让整个阅读记录页抛错 ⇒ 又变成空白页。
   */
  private async queryProgress(orderSql: string): Promise<relationalStore.ResultSet> {
    const store: relationalStore.RdbStore = DbHelper.getInstance().getStore();
    try {
      return await store.querySql('SELECT ' + COLS_PROGRESS.join(',') + ' FROM ' + TABLE_PROGRESS + ' ' + orderSql);
    } catch (err) {
      const be = err as BusinessError;
      Logger.w('进度表 v2 列查询失败(' + be.code + ')，回退 v1 列：' + be.message);
      return await store.querySql('SELECT ' + COLS_PROGRESS_LEGACY.join(',') + ' FROM ' + TABLE_PROGRESS + ' ' + orderSql);
    }
  }

  /** 列存在才读，否则空串（v2 列在极老库上可能缺失）。 */
  private optStr(rs: relationalStore.ResultSet, col: string): string {
    try {
      const idx: number = rs.getColumnIndex(col);
      if (idx < 0) {
        return '';
      }
      return rs.getString(idx);
    } catch (err) {
      return '';
    }
  }

  /** 把 Kit 的 BusinessError 转成可直接 showToast 的中文 Error（保留 code）。 */
  private wrap(err: Object, prefix: string): Error {
    const be = err as BusinessError;
    const code: number = be.code;
    const rawMsg: string = be.message;
    const msg: string = rawMsg ? rawMsg : '未知错误';
    if (typeof code === 'number') {
      Logger.e(prefix + ' code=' + code + ' message=' + msg);
      return new Error(prefix + '(' + code + ')：' + msg);
    }
    Logger.e(prefix + ' message=' + msg);
    return new Error(prefix + '：' + msg);
  }
}