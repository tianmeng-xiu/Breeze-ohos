/**
 * 职责：并发治理的三个最小件 —— 让出一帧、超时包裹、分批并发（带下标对齐）。
 * s125 性能轮从性能扫描报告的判据 R-B / R-E 落地的公共件，此前这几段逻辑各抄一份：
 *   让帧   = data/image/ImageCache.ets:82 yieldFrame、util/PluginInit.ets:58、CacheAudit:129
 *   超时   = data/image/ImageCache.ets:98 withTimeout（含两条 settled 路径的 clearTimeout）
 *   分批   = data/db/MangaRepository.ets removeManyFromBookshelf 的 BATCH=8 手写循环
 * 集中一份的目的不是少写几行，是让「并发闸门 + 超时 + 让帧」这三件套变成默认动作
 * （判据 R-B：任何 Promise.all 不得既无上限又无超时）。
 *
 * ★ 为什么单独一个文件而不再往任何一页里加 private：这三件套现在被搜索页（并发聚合）、
 *   数据层（批量写）、图片层三处共用，写在任何一处都会诱导第四处再抄一份。
 * ★ 依赖：无（只用全局 setTimeout/clearTimeout，与 util/PluginInit.ets:24 同口径）。
 */

/**
 * 让出一帧：setTimeout(0) 排到下一轮宏任务，让 UI 有机会绘制与响应输入。
 * 分批并发批间必须过它一次 —— 否则「分批」只是把一串请求换个排法，整批仍挤在同一段帧里
 * （判据 R-B 三件套里的「让帧」就是这一句，不是可选项）。
 */
export function yieldFrame(): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, 0);
  });
}

/** 让出若干毫秒（与 view/bookshelf/BookshelfPage.ets:51 sleepMs 同型，收一份到公共件）。 */
export function sleepMs(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void): void => {
    setTimeout((): void => {
      resolve();
    }, ms);
  });
}

/**
 * 超时包裹：写法同 data/image/ImageCache.ets:98（两条 settled 路径都 clearTimeout）。
 * ★ 超时 ≠ 取消（判据 R-E）：被超时的那条 promise 会继续在它自己的链上跑完，
 *   本函数只是让调用方先走开。所以调用方必须有「代数 / stopped 标志」收尾，
 *   否则每次重试都再叠一条在途链路（ImageCache 那边真机踩过的原话：
 *   「点重试反而更没反应」）。搜索页用的代数就是 SearchPage.searchSeq。
 * ★ 别改用 Promise.race 而不 clear 计时器：那是本仓已经否掉的写法（理由见上）。
 */
export function withTimeout<T>(p: Promise<T>, ms: number, tag: string): Promise<T> {
  return new Promise<T>((resolve: (v: T) => void, reject: (err: Error) => void): void => {
    const timer: number = setTimeout((): void => {
      reject(new Error(tag + ' 超时 ' + ms + 'ms'));
    }, ms);
    p.then((v: T): void => {
      clearTimeout(timer);
      resolve(v);
    }, (err: Object): void => {
      clearTimeout(timer);
      reject(err as Error);
    });
  });
}

/**
 * 分批并发：一次最多 limit 条在途，批内 Promise.all、批间让出一帧，**下标对齐**返回。
 *
 * ★ 为什么按下标而不是让调用方 push：调用方普遍要把出参和入参数组对齐消费
 *   （SearchPage.doSearch 就是 outs[i] ↔ targets[i]）。Promise.all 的返回顺序
 *   本来就与 jobs 的入队顺序一致，按批拼接即整体对齐 —— 但只有「按批 await」成立，
 *   所以这里刻意每批单独 await，而不是攒一条长 jobs 一次性 all（那样就没有闸门了）。
 * ★ task 自己负责不吃错（内部 try/catch）：任一 task 抛出会让整池 reject，
 *   这与「单源失败不拖垮整页」的口径相反 ⇒ 调用方把 catch 写在 task 里，
 *   或干脆把 task 写成永不抛出的形态（搜索页就是这么做的）。
 * ★ 批与批之间没有并行：第 2 批在第 1 批全部 settle 后才发。这是闸门的代价，
 *   换来的是「在途总量 ≤ limit」—— 判据 R-A 说的就是拥塞在途总量，不是单发快慢。
 */
export async function mapPool<R>(count: number, limit: number, task: (index: number) => Promise<R>): Promise<R[]> {
  const out: R[] = [];
  if (count <= 0) {
    return out;
  }
  const n: number = limit > 0 ? limit : 1;
  for (let start: number = 0; start < count; start += n) {
    const stop: number = start + n < count ? start + n : count;
    const jobs: Promise<R>[] = [];
    for (let i: number = start; i < stop; i++) {
      jobs.push(task(i));
    }
    const got: R[] = await Promise.all(jobs);
    for (let k: number = 0; k < got.length; k++) {
      out.push(got[k]);
    }
    if (stop < count) {
      await yieldFrame();
    }
  }
  return out;
}

/**
 * 剩余预算（毫秒）：给「整批一条时间线 + 单条各一条时间线」用。
 * 用法 = 起跑前记 deadline，每条 task 的超时取 min(单条上限, 剩余预算)；
 * 剩余 ≤ floor 时调用方应当**不再发起**这一条（发了也来不及），直接判超时。
 * 这样整批最坏耗时被 deadline 钉死，而不是「批数 × 单条上限」相乘。
 */
export function budgetLeft(deadlineAt: number, floorMs: number): number {
  const left: number = deadlineAt - Date.now();
  return left > floorMs ? left : 0;
}
