/**
 * 职责：s58「缓存管理」详情页的**多目录占用清点** + 本能力的自评读数（诊断面板 25 号行）。
 * 依据系统 Kit：@kit.AbilityKit (common.UIAbilityContext / ApplicationServicesKit Context)、
 * @kit.CoreFileKit (fileIo / statfs)。
 *
 * 为什么单独一个文件、不塞进 ImageCache：
 *  - ImageCache 只管自己那一个目录（cacheDir/breeze_img），而且**不持有 context**
 *    （doInit 用完就丢，见 :410），拿不到 databaseDir / preferencesDir / filesDir。
 *    详情页要的是「整个应用可控的存储分别占多少」，必须有 context ⇒ 扫描放这里。
 *  - 依赖方向刻意单向：CacheAudit **不 import ImageCache**（图片目录的路径与图片数由调用方
 *    当参数喂进来），ImageCache 也不 import CacheAudit。清理动作仍归 ImageCache（它才持有
 *    cacheRoot 与位图释放权），本页只负责数与看。若两边互相 import 会成环（同
 *    util/UserSettings 文件头写的那条纪律）。
 *
 * 与上游的关系：上游 Breeze 的缓存页（lib/page/setting/cache/cache_setting_page.dart）只报
 * 「一个总大小」，因为它只需要跟 cacheSizeLimit 比个大小。我方多给分目录明细，是因为真机上
 * 用户问的是「缓存到底占在哪」——图片目录数不完（无上限无淘汰，见 ImageCache 文件头），
 * 只报一个总数时无法区分「图片多」还是「数据库大」。
 *
 * 三条硬口径（踩过，别再动）：
 *  1. **atime 不可用**：SDK 原文（@ohos.file.fs.d.ts :4907 上方 Note）写明 user data 分区默认
 *     noatime 挂载、atime 不更新 ⇒ 「最近访问过的文件」在这台系统上根本读不出来，只能看 mtime。
 *  2. **mtime 单位是秒**（:4919 原文「seconds elapsed since 00:00:00 on January 1, 1970」），
 *     与 Date.now() 比之前必须 *1000。
 *  3. **一切统计都是尽力而为**：软预算用尽就交部分结果并标未数完（同 ImageCache.walkUsage 的
 *     口径），绝不为了「数字好看」把主线程挂住，也绝不把没数完的数字显示成精确值。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs, statfs } from '@kit.CoreFileKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Logger } from '../../util/Logger';

/** 一条目录明细（ArkTS 严格模式不许裸对象字面量当结构体：10605038） */
export class CacheDirRow {
  /** 中文名，上屏用 */
  label: string = '';
  /** 相对路径口径（不含绝对前缀），只进日志，上屏用 label */
  path: string = '';
  files: number = 0;
  bytes: number = 0;
  /** true = 本次真的 stat 到过至少一个文件；false 时 bytes 不可信（别显示 0 B） */
  sized: boolean = false;
  /** 是否数完（软预算用尽 / 列举失败 ⇒ false，且 files 是准的、bytes 是下界） */
  complete: boolean = true;
  /** 该行的真实错因（含 code），空串 = 没出错 */
  note: string = '';
}

/** 整份清点结果 */
export class CacheAuditResult {
  /** 分目录明细，按字节从大到小排好 */
  rows: CacheDirRow[] = [];
  /** 应用可控部分合计（= 各行之和，不含系统给别的应用的额度） */
  totalBytes: number = 0;
  /** 应用可控部分文件数合计 */
  totalFiles: number = 0;
  /** 是否任何一行都没数完 */
  anyPartial: boolean = false;
  /** 分区总容量 / 剩余（statvfs 拿不到时都是 0，UI 要判 0 不显示） */
  diskTotal: number = 0;
  diskFree: number = 0;
  /** 整份结果的一句话说明（列举失败之类的头错） */
  note: string = '';
}

/** 本能力的自评读数（只写计数与结论，绝不写路径全名、更不写文件名） */
export class CacheAuditStats {
  /** 清点跑了几次 / 其中交的是部分结果几次 */
  scan: number = 0;
  scanPartial: number = 0;
  /** 启动清理跑了几次 / 手动清理点了几次 */
  trimBoot: number = 0;
  trimManual: number = 0;
  /** 最近一次清理：删了几个 / 释放多少字节 / 清理前多少字节 */
  lastDeleted: number = 0;
  lastFreed: number = 0;
  lastBefore: number = 0;
  /** 最近一次清理的一句话（空串 = 没跑过） */
  lastNote: string = '';
  /** 最近一次清点的总字节与文件数 */
  lastTotal: number = 0;
  lastFiles: number = 0;
}

/** 一次目录扫描的入参（闭包要捕获的量必须显式成型：10605038） */
class WalkTarget {
  label: string;
  path: string;
  /** true = 递归子目录（插件目录可能有子层），false = 只数这一层 */
  deep: boolean;

  constructor(label: string, path: string, deep: boolean) {
    this.label = label;
    this.path = path;
    this.deep = deep;
  }
}

/** 扫描全程共享的时限与配额（数字口径与 ImageCache 的统计保持同量级） */
const AUDIT_BUDGET_MS: number = 6000;
const AUDIT_STAT_BATCH: number = 64;
/** 递归深度上限：应用私有目录本来就很浅，深了只可能是软链/异常结构 */
const AUDIT_MAX_DEPTH: number = 3;
/** 单次最多数多少个文件：超过就停并标未数完（几万个文件的应用私有目录不该有） */
const AUDIT_MAX_FILES: number = 20000;

function errBrief(e: Object): string {
  // 空值前置 + typeof 守卫：照 ImageCache:117 errBrief 的已验写法（`throw undefined` 在
  // catch 内二次抛过四次，见 data/source/PluginSourceAdapter.ets:101 注释）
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

/** 让出一次事件循环（同 ImageCache.yieldFrame 的口径，这里不需要可取消） */
function yieldFrame(): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, 0);
  });
}

function dirExists(path: string): boolean {
  if (path.length === 0) {
    return false;
  }
  try {
    return fs.accessSync(path);
  } catch (err) {
    return false;
  }
}

/** 把目录名换成中文名；认不出的一律给「其它」而不是原样吐绝对路径（避免把用户设备路径抄上屏） */
function labelOfTop(name: string): string {
  if (name.indexOf('web') >= 0 || name.indexOf('hap') >= 0) {
    return '网页与临时解包';
  }
  if (name.indexOf('image') >= 0 || name.indexOf('thumb') >= 0) {
    return '其它图片缓存';
  }
  if (name.indexOf('temp') >= 0 || name.indexOf('tmp') >= 0) {
    return '临时文件';
  }
  return '其它缓存';
}

/** 单文件体积 + 修改时间（异步，失败计数交给调用方） */
class StatOne {
  ok: boolean = false;
  bytes: number = 0;
  /** 秒（fs.Stat.mtime 的原单位），失败为 0 */
  mtimeSec: number = 0;
}

export class CacheAudit {
  private static readonly stats: CacheAuditStats = new CacheAuditStats();

  static getStats(): CacheAuditStats {
    return CacheAudit.stats;
  }

  /** 诊断面板用的一行自评（调用方是 pages/Index.ets 的 25 号行，cap 交给那边算） */
  static hint(): string {
    const s: CacheAuditStats = CacheAudit.stats;
    if (s.scan === 0 && s.trimBoot === 0 && s.trimManual === 0) {
      return 'scan=0 trim=0/0 | 未进过缓存管理页、启动清理也没跑';
    }
    let tail: string = '最近清理 = 无';
    if (s.trimBoot > 0 || s.trimManual > 0) {
      tail = '最近清理 删' + s.lastDeleted + ' 释' + CacheAudit.kb(s.lastFreed)
        + ' 清前' + CacheAudit.kb(s.lastBefore)
        + (s.lastNote.length > 0 ? ' ' + s.lastNote : '');
    }
    return 'scan=' + s.scan + (s.scanPartial > 0 ? '(未数完' + s.scanPartial + ')' : '')
      + ' trim=' + s.trimBoot + '/' + s.trimManual
      + ' | 清点 ' + CacheAudit.kb(s.lastTotal) + '/' + s.lastFiles + ' 个 | ' + tail;
  }

  /** 自评里的数字一律压成 KB/MB，避免一行被几百万字节撑爆 */
  static kb(n: number): string {
    if (!Number.isFinite(n) || n <= 0) {
      return '0B';
    }
    if (n >= 1048576) {
      return (n / 1048576).toFixed(1) + 'MB';
    }
    if (n >= 1024) {
      return (n / 1024).toFixed(0) + 'KB';
    }
    return n + 'B';
  }

  /** 记录一次清理（由调用方回报，本文件不 import ImageCache，免得成环） */
  static noteScan(partial: boolean, totalBytes: number, totalFiles: number): void {
    const s: CacheAuditStats = CacheAudit.stats;
    s.scan += 1;
    if (partial) {
      s.scanPartial += 1;
    }
    s.lastTotal = totalBytes;
    s.lastFiles = totalFiles;
  }

  static noteTrim(atBoot: boolean, deleted: number, freed: number, before: number, note: string): void {
    const s: CacheAuditStats = CacheAudit.stats;
    if (atBoot) {
      s.trimBoot += 1;
    } else {
      s.trimManual += 1;
    }
    s.lastDeleted = deleted;
    s.lastFreed = freed;
    s.lastBefore = before;
    s.lastNote = note.length > 60 ? note.slice(0, 60) : note;
  }

  /**
   * 清点应用可控的存储。软预算 AUDIT_BUDGET_MS 用尽即交部分结果。
   * imgPath/imgFiles/imgBytes = 图片目录由 ImageCache 自己数完再传进来（它那边已有
   * 单飞闸门与代数取消，这里绝不重数一遍，免得两条 walk 并发把主线程拖住）。
   */
  static async scan(context: common.Context, imgPath: string, imgFiles: number, imgBytes: number,
    imgSized: boolean, imgComplete: boolean, imgNote: string): Promise<CacheAuditResult> {
    const r: CacheAuditResult = new CacheAuditResult();
    const deadline: number = Date.now() + AUDIT_BUDGET_MS;
    const targets: WalkTarget[] = [];
    if (imgPath.length > 0) {
      const img: CacheDirRow = new CacheDirRow();
      img.label = '图片缓存';
      img.path = 'cache/breeze_img';
      img.files = imgFiles;
      img.bytes = imgBytes;
      img.sized = imgSized;
      img.complete = imgComplete;
      img.note = imgNote;
      r.rows.push(img);
    }
    const cacheRoot: string = context.cacheDir;
    const pluginRoot: string = context.filesDir + '/plugins';
    targets.push(new WalkTarget('插件文件', pluginRoot, true));
    targets.push(new WalkTarget('阅读记录数据库', context.databaseDir, false));
    targets.push(new WalkTarget('设置与配置', context.preferencesDir, false));
    // cacheDir 下除 breeze_img 之外的东西（web 解包、临时件等）
    const others: string[] = [];
    const otherNames: string[] = CacheAudit.listTop(cacheRoot);
    for (let i = 0; i < otherNames.length; i++) {
      const n: string = otherNames[i];
      if (n === 'breeze_img') {
        continue;
      }
      others.push(n);
    }
    for (let i = 0; i < others.length; i++) {
      targets.push(new WalkTarget(labelOfTop(others[i]), cacheRoot + '/' + others[i], true));
    }

    for (let i = 0; i < targets.length; i++) {
      const t: WalkTarget = targets[i];
      if (!dirExists(t.path)) {
        continue;
      }
      r.rows.push(await CacheAudit.walkOne(t, deadline));
    }
    // 缓存目录之外那份「其它」如果一条都没有，也别留空表
    let seenFiles: number = 0;
    let seenBytes: number = 0;
    for (let i = 0; i < r.rows.length; i++) {
      seenFiles += r.rows[i].files;
      seenBytes += r.rows[i].bytes;
      if (!r.rows[i].complete) {
        r.anyPartial = true;
      }
    }
    r.totalFiles = seenFiles;
    r.totalBytes = seenBytes;
    // 大的排前面，全 0 的排最后（用户先看大头）
    r.rows.sort((a: CacheDirRow, b: CacheDirRow): number => b.bytes - a.bytes);
    r.note = CacheAudit.disk(r, cacheRoot);
    CacheAudit.noteScan(r.anyPartial, r.totalBytes, r.totalFiles);
    Logger.i('缓存清点完成：合计 ' + r.totalBytes + ' B / ' + r.totalFiles + ' 个文件，行数 '
      + r.rows.length + (r.anyPartial ? '（部分未数完）' : '') + (r.note.length > 0 ? ' note=' + r.note : ''));
    return r;
  }

  /** 分区容量：拿不到就留 0，UI 判 0 不显示（statvfs 对不存在的目录会抛） */
  private static disk(r: CacheAuditResult, path: string): string {
    if (path.length === 0) {
      return '';
    }
    try {
      r.diskTotal = statfs.getTotalSizeSync(path);
      r.diskFree = statfs.getFreeSizeSync(path);
    } catch (err) {
      return '读分区容量失败 ' + errBrief(err as Object);
    }
    return '';
  }

  private static listTop(dir: string): string[] {
    if (dir.length === 0) {
      return [];
    }
    try {
      return fs.listFileSync(dir);
    } catch (err) {
      Logger.w('列举缓存根目录失败（忽略）' + errBrief(err as Object));
      return [];
    }
  }

  /** 扫一个目标目录（deep=true 递归，深度与文件数双上限） */
  private static async walkOne(t: WalkTarget, deadline: number): Promise<CacheDirRow> {
    const row: CacheDirRow = new CacheDirRow();
    row.label = t.label;
    row.path = t.deep ? t.path + '/…' : t.path;
    let paths: string[] = [];
    try {
      paths = CacheAudit.collect(t.path, t.deep ? 1 : 0, deadline);
    } catch (err) {
      row.complete = false;
      row.note = '列举失败 ' + errBrief(err as Object);
      return row;
    }
    row.files = paths.length;
    if (paths.length === 0) {
      row.sized = true;
      return row;
    }
    let i: number = 0;
    while (i < paths.length) {
      if (Date.now() >= deadline) {
        row.complete = false;
        row.note = '文件较多，已数 ' + i + '/' + paths.length;
        break;
      }
      const end: number = Math.min(i + AUDIT_STAT_BATCH, paths.length);
      const jobs: Promise<void>[] = [];
      for (let k = i; k < end; k++) {
        jobs.push(CacheAudit.addOne(paths[k], row));
      }
      await Promise.all(jobs);
      i = end;
      await yieldFrame();
    }
    if (row.files > 0 && !row.sized) {
      row.note = '读不到文件大小' + (row.note.length > 0 ? '（' + row.note + '）' : '');
    }
    return row;
  }

  /** 同步收集文件全路径（递归时同步 list 是可接受的：应用私有目录浅且文件少，且必须一次定集合） */
  private static collect(dir: string, depth: number, deadline: number): string[] {
    const out: string[] = [];
    if (depth > AUDIT_MAX_DEPTH || Date.now() >= deadline) {
      return out;
    }
    let names: string[] = [];
    names = fs.listFileSync(dir);
    for (let i = 0; i < names.length; i++) {
      // scan-fix(P3-10): 旧写法 deadline 只在目录入口判,单个超大目录(至多 2 万文件)会把
      // 同步 statSync 全部跑完才回头,6s 预算可被击穿 ⇒ UI 冻结数秒。逐文件判,超预算即断。
      if (out.length >= AUDIT_MAX_FILES || Date.now() >= deadline) {
        return out;
      }
      const p: string = dir + '/' + names[i];
      let st: fs.Stat | null = null;
      try {
        st = fs.statSync(p);
      } catch (err) {
        st = null;
      }
      if (st === null) {
        continue;
      }
      if (st.isDirectory()) {
        if (depth + 1 <= AUDIT_MAX_DEPTH) {
          const sub: string[] = CacheAudit.collect(p, depth + 1, deadline);
          for (let j = 0; j < sub.length; j++) {
            out.push(sub[j]);
          }
        }
        continue;
      }
      out.push(p);
    }
    return out;
  }

  private static async addOne(path: string, row: CacheDirRow): Promise<void> {
    const one: StatOne = new StatOne();
    try {
      const info: fs.Stat = await fs.stat(path);
      one.ok = true;
      one.bytes = info.size;
      one.mtimeSec = info.mtime;
    } catch (err) {
      one.ok = false;
      if (row.note.length === 0) {
        row.note = errBrief(err as Object);
      }
    }
    if (!one.ok) {
      return;
    }
    row.bytes += one.bytes;
    row.sized = true;
  }

  /** 秒 → 上屏日期（详情页显示「最早/最近写入」用） */
  static dateOf(secSinceEpoch: number): string {
    if (!Number.isFinite(secSinceEpoch) || secSinceEpoch <= 0) {
      return '未知';
    }
    const d: Date = new Date(secSinceEpoch * 1000);
    const m: number = d.getMonth() + 1;
    const day: number = d.getDate();
    const mm: string = m < 10 ? '0' + m : String(m);
    const dd: string = day < 10 ? '0' + day : String(day);
    return d.getFullYear() + '-' + mm + '-' + dd;
  }
}
