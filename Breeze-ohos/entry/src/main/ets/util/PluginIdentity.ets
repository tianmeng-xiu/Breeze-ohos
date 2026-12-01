/**
 * 职责：s57（2026-12-01）「插件身份跨版本稳定」的唯一实现 —— 算稳定落盘名 + 把旧命名遗留件迁过去。
 *
 * 要解决的问题（用户 2026-11-30 报的两条，实为同一根因的两个症状）：
 *   商店载荷 installLatest 过去按 `<索引uuid前段>-<版本>.bundle.cjs` 落盘 ⇒ 版本号进文件名
 *   ⇒ deriveLocalUuid 把版本烘进 uuid ⇒ 而 s19 起的 scoped bridge 拿「装载名(=uuid)」当插件身份
 *   带进 args[0]（breeze_qjs_ohos/src/host_bridge.rs encode_input）⇒ **一更新就换 uuid**：
 *     ① config 桶名跟着换 ⇒ 新装载读不到 auth.account/auth.password ⇒ JM init 打
 *        「skip login: no credentials」静默未登录 = 用户看到的「更新完就得重新登录」；
 *     ② scoped cache 前缀跟着换 ⇒ jwt / device / ua / runtime:endpoints 一起作废；
 *     ③ 旧文件与旧清单行没人清 ⇒ 插件页「未登记文件」分支把旧文件采纳成第二条 = 「变两条」；
 *     ④ 附带伤害：DB manga.source_id / progress.source_id、书架「原来源已不可用」、图源启用开关
 *        （PrefKeys.SOURCE_ENABLED_PREFIX + sourceId）、上次搜索/发现图源记忆 —— 全按 sourceId 存，
 *        uuid 一变就成孤儿。
 *   修法：商店载荷落盘名去版本段 ⇒ 同名覆盖写（见 rawfile/plugins/plugin_mgr.bundle.cjs 的
 *   installLatest）。bundle_load 是整体替换语义（engine.rs bundle_load），uuid 恒定的前提下
 *   「更新」天然生效，PluginSourceAdapter 那套构造期冻结的 localFile/absPath 也不用动。
 *
 * 四条硬口径：
 *  1. **util/PluginUuid.ets 的 deriveLocalUuid 本体一字不动**（它头注释写着「不得改」，改一次
 *     全存量 uuid 漂移）。本文件只算稳定文件名、只把旧命名件搬过去，不碰 uuid 派生规则。
 *  2. 迁移只认「稳定落盘名 + 多一个版本段」这一种形态，且**稳定文件必须已在盘上**（稳定名只可能
 *     由本方 installLatest 写出）。两道闸门合起来 ⇒ 用户手放的 `jmcomic-v0.1.1.bundle.cjs`（前缀
 *     不是索引 uuid 前段）、内置件、用户自行更新的第三方件全部不命中；也不会「没更新过也删现役件」。
 *  3. 搬 config 桶**只搬不删、且只在新桶缺该键时写**（实现见 util/BreezeHost.ets
 *     migrateConfigBucket）：旧桶原样留着可回滚，新桶已有的值绝不被旧桶冲掉。
 *  4. 全部公开方法不抛：调用点在启动链（PluginAutoLoader.autoLoadAll）与插件页 refresh / 更新链上。
 *
 * 分层：本文件在 util/ 但 import ../data/source/PluginSourceRegistry —— 与 ThemeStore.ets:36、
 *   UpdateChecker.ets:20 同一既有先例（util 依赖 data 层），不是新增的分层倒挂。
 * 依据系统 Kit：@kit.CoreFileKit（只用来判稳定件在不在盘）。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { bundleList, bundleUnload, pluginRemoveFile } from './PluginRuntime';
import { PluginStore, PluginRecord } from './PluginStore';
import { deriveLocalUuid } from './PluginUuid';
import { BreezeHost } from './BreezeHost';
import { PluginSourceRegistry } from '../data/source/PluginSourceRegistry';
import { Logger } from './Logger';

/** 商店落盘名后缀（与商店载荷 installLatest 用的那枚逐字一致）。 */
const SHOP_SUFFIX: string = '.bundle.cjs';

/**
 * 本进程是否已经完整扫过一轮清单。refresh 是高频入口（进插件页、每次装载、每次更新后都会跑），
 * 而清单一旦收敛就恒收敛（旧命名件不会自己长回来），所以只扫一轮；三处 installLatest 调用点
 * 不走这里（它们当场就知道旧身份，直接调 migrateOne）。
 */
let swept: boolean = false;

/**
 * 与 plugin_mgr.bundle.cjs 里 safeName() 同源的清洗。
 * 为什么手写循环而不用正则：入参恒为 36 位小写 UUID 的首段（8 位 hex），规则实际只会走
 * 「原样保留」那一支，手写更容易逐条自证；正则 + 全局标记是另一处可漂移点。
 * 规则 = 小写；非 [a-z0-9._-] 换连字符；折叠连续连字符；去首尾连字符与点；截 64。
 */
function safeShopName(s: string): string {
  let out: string = '';
  for (let i = 0; i < s.length; i++) {
    const c: string = s.charAt(i).toLowerCase();
    const ok: boolean = (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')
      || c === '.' || c === '_' || c === '-';
    out += ok ? c : '-';
  }
  while (out.indexOf('--') >= 0) {
    out = out.split('--').join('-');
  }
  while (out.startsWith('-') || out.startsWith('.')) {
    out = out.slice(1);
  }
  while (out.endsWith('-') || out.endsWith('.')) {
    out = out.slice(0, out.length - 1);
  }
  return out.slice(0, 64);
}

export class PluginIdentity {
  /** 索引 uuid → 落盘名固定前段（与商店载荷 installLatest 同源 ⇒ 两边算出的文件名必然相同）。 */
  static shopPrefix(indexUuid: string): string {
    const cut: number = indexUuid.indexOf('-');
    const head: string = cut < 0 ? indexUuid : indexUuid.slice(0, cut);
    return safeShopName(head);
  }

  /** 索引 uuid → 稳定落盘名（无版本段 ⇒ 同插件每次更新覆盖同一个文件）。 */
  static stableShopFile(indexUuid: string): string {
    const p: string = PluginIdentity.shopPrefix(indexUuid);
    return p.length === 0 ? '' : p + SHOP_SUFFIX;
  }

  /** 索引 uuid → 稳定装载名（= deriveLocalUuid(稳定落盘名)，不另起一套规则）。 */
  static stableShopUuid(indexUuid: string): string {
    const f: string = PluginIdentity.stableShopFile(indexUuid);
    return f.length === 0 ? '' : deriveLocalUuid(f);
  }

  /**
   * 一条清单记录是否是「旧命名的商店件」（落盘名 = `<前段>-<版本>.bundle.cjs`）。
   * 只按 indexUuid 现算稳定名比对 ⇒ 与版本号几位、有没有 v 前缀都无关，也不猜版本格式。
   * 任何一点不吻合就返回 false（宁可不迁，也不误删现役件）。
   */
  static isLegacyShopRecord(rec: PluginRecord): boolean {
    if (rec.indexUuid.length === 0 || rec.localFile.length === 0 || rec.uuid.length === 0) {
      return false;
    }
    if (!rec.localFile.endsWith(SHOP_SUFFIX)) {
      return false;
    }
    if (rec.localFile.indexOf('/') >= 0 || rec.localFile.indexOf('\\') >= 0) {
      return false;
    }
    const stableFile: string = PluginIdentity.stableShopFile(rec.indexUuid);
    if (stableFile.length === 0 || rec.localFile === stableFile) {
      return false;
    }
    const stem: string = rec.localFile.slice(0, rec.localFile.length - SHOP_SUFFIX.length);
    const stableStem: string = stableFile.slice(0, stableFile.length - SHOP_SUFFIX.length);
    // 必须正好是「稳定名 + '-' + 非空版本段」：多一个字符少一个字符都算不命中。
    if (!stem.startsWith(stableStem + '-')) {
      return false;
    }
    return stem.length > stableStem.length + 1;
  }

  /**
   * 清单全量收敛（PluginAutoLoader.autoLoadAll 起手调 ⇒ 启动链与插件页 refresh 两条路都覆盖到）。
   * 迁成的那条**就地改写 rec**（uuid/localFile），调用方后续注册与装载直接用新身份。
   * 不抛。返回迁移条数。
   */
  static async sweepRecords(context: common.Context, recs: PluginRecord[]): Promise<number> {
    if (swept) {
      return 0;
    }
    let moved: number = 0;
    try {
      let hit: boolean = false;
      for (let i = 0; i < recs.length; i++) {
        if (PluginIdentity.isLegacyShopRecord(recs[i])) {
          hit = true;
          break;
        }
      }
      if (hit) {
        Logger.i('插件身份收敛：发现 ' + recs.length + ' 条清单里有旧命名件，开始迁移');
        for (let i = 0; i < recs.length; i++) {
          if (await PluginIdentity.migrateOne(context, recs[i], recs)) {
            moved++;
          }
        }
      }
      swept = true;
    } catch (e) {
      Logger.w('插件身份收敛整体失败（忽略）：' + PluginIdentity.brief(e as Object));
    }
    return moved;
  }

  /**
   * 三处 installLatest 调用点的入口：刚把新字节写在稳定名上 ⇒ 此刻「旧命名记录 + 稳定件在盘」
   * 这个组合第一次成立，当场把它迁掉（不等下一轮 refresh，用户下载完立刻就是干净的一条）。
   * 不走 swept 闸门：这一轮可能正是「稳定件首次出现」那一轮，全量扫那时闸门还不放行。不抛。
   */
  static async convergeShopFile(context: common.Context, indexUuid: string): Promise<number> {
    if (indexUuid.length === 0) {
      return 0;
    }
    let moved: number = 0;
    try {
      const recs: PluginRecord[] = await PluginStore.loadAll(context);
      for (let i = 0; i < recs.length; i++) {
        if (recs[i].indexUuid !== indexUuid) {
          continue;
        }
        if (await PluginIdentity.migrateOne(context, recs[i], recs)) {
          moved++;
        }
      }
    } catch (e) {
      Logger.w('插件身份收敛（单插件）失败（忽略）：' + PluginIdentity.brief(e as Object));
    }
    return moved;
  }

  /**
   * 单条迁移：把一条旧命名记录改成稳定身份（落盘名 / uuid / 图源登记 / config 桶一起换），
   * 并卸掉旧装载、删掉旧文件与旧清单行。`all` = 同一批记录（用于判「稳定身份已被别的行占着」）。
   * 不满足迁移条件、或稳定文件还没落盘（还没更新过）⇒ 原样返回 false，什么都不动。
   * 三处 installLatest 调用点在「新字节已写在稳定名上」之后当场调它；不抛。
   */
  static async migrateOne(context: common.Context, rec: PluginRecord, all: PluginRecord[]): Promise<boolean> {
    if (!PluginIdentity.isLegacyShopRecord(rec)) {
      return false;
    }
    const stableFile: string = PluginIdentity.stableShopFile(rec.indexUuid);
    const stableUuid: string = deriveLocalUuid(stableFile);
    if (stableFile.length === 0 || stableUuid.length === 0) {
      return false;
    }
    const oldUuid: string = rec.uuid;
    const oldFile: string = rec.localFile;
    try {
      // 闸门（文件头硬口径 2）：稳定件不在盘上 ⇒ 这条记录还是现役件，绝不能删。
      if (!PluginIdentity.fileExists(context, stableFile)) {
        return false;
      }
      // 稳定身份已被另一行占着（refresh 把稳定文件采纳成了未登记行）⇒ 本行只是重复记录：
      // 先把凭据并进那个桶，再把本行连旧文件一起清掉，不改写（否则会撞 uuid 重复）。
      let holder: PluginRecord | null = null;
      for (let i = 0; i < all.length; i++) {
        if (all[i] !== rec && all[i].uuid === stableUuid) {
          holder = all[i];
          break;
        }
      }
      if (holder !== null) {
        await BreezeHost.migrateConfigBucket(context, oldUuid, stableUuid);
        await PluginIdentity.retire(context, oldUuid, oldFile);
        Logger.i('插件身份收敛：清掉重复旧件 ' + oldFile + '（现役 = ' + stableFile + '）');
        return true;
      }
      // 凭据/设置并进稳定桶（只搬不删、只补新桶缺的键）。失败也继续迁移：
      // 最坏退化成今天的行为（要重新登录一次），不会比现在更坏。
      await BreezeHost.migrateConfigBucket(context, oldUuid, stableUuid);
      // 先摘旧图源 → 改记录落盘 → 挂新图源 → 清旧件。中途失败只可能是「两条并存」，
      // 而那正是今天一直有的状态，不是新增缺陷。
      PluginSourceRegistry.unregisterOne(oldUuid);
      rec.uuid = stableUuid;
      rec.localFile = stableFile;
      await PluginStore.save(context, rec);
      PluginSourceRegistry.registerOne(context, stableUuid, rec.name, stableFile);
      await PluginIdentity.retire(context, oldUuid, oldFile);
      Logger.i('插件身份收敛：' + oldFile + ' -> ' + stableFile + '（' + oldUuid + ' -> ' + stableUuid + '）');
      return true;
    } catch (e) {
      Logger.w('插件身份收敛单条失败（忽略）' + oldFile + '：' + PluginIdentity.brief(e as Object));
      return false;
    }
  }

  /** 内存里是否有该装载名（失败按没有处理）。 */
  static async inMemory(uuid: string): Promise<boolean> {
    if (uuid.length === 0) {
      return false;
    }
    try {
      const lst: string[] = await bundleList();
      for (let i = 0; i < lst.length; i++) {
        if (lst[i] === uuid) {
          return true;
        }
      }
    } catch (e) {
      // bundleList 失败按未装载处理
    }
    return false;
  }

  /**
   * 清一条旧记录：卸内存（忽略失败）→ 摘图源 → 删文件 → 删清单行。
   * 顺序照 deleteRow / doDelete 那套既有动作序（先卸内存再删文件，防内存挂着已删文件）。不抛。
   */
  private static async retire(context: common.Context, uuid: string, file: string): Promise<void> {
    if (uuid.length > 0) {
      try {
        await bundleUnload(uuid);
      } catch (e) {
        Logger.i('插件身份收敛 bundleUnload 忽略 ' + uuid + '：' + PluginIdentity.brief(e as Object));
      }
      PluginSourceRegistry.unregisterOne(uuid);
    }
    if (file.length > 0) {
      try {
        await pluginRemoveFile(context.filesDir + '/plugins/' + file);
      } catch (e) {
        Logger.w('插件身份收敛删旧文件失败 ' + file + '：' + PluginIdentity.brief(e as Object));
      }
    }
    if (uuid.length > 0) {
      try {
        await PluginStore.remove(context, uuid);
      } catch (e) {
        Logger.w('插件身份收敛删清单行失败 ' + uuid + '：' + PluginIdentity.brief(e as Object));
      }
    }
  }

  /** 稳定件是否在盘。fs.accessSync 无 mode 参数时对不存在路径返回 false 且不抛（ImageCache 同款用法）。 */
  private static fileExists(context: common.Context, fileName: string): boolean {
    try {
      return fs.accessSync(context.filesDir + '/plugins/' + fileName) === true;
    } catch (e) {
      return false;
    }
  }

  private static brief(e: Object): string {
    const x = e as Error;
    const m: string = x.message;
    return (typeof m === 'string' && m.length > 0) ? m : String(e);
  }
}
