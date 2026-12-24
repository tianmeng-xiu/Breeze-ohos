// 职责：S5h 宿主**原生** bridge 路由（对齐上游 Breeze/rust/src/qjs/mod.rs:1704 init_rust_functions）。
//
// 为什么必须在 Rust 侧、不能由 ArkTS 注册（依据见下，勿再回退）：
//   宿主回调链 `host_bridge::resolve()`（host_bridge.rs:101-118）忠实照抄上游 register_function
//   语义（mod.rs:1691-1695）——回包字符串**原样**作为 Value::String，**不解析**。
//   而上游把 cache.get 注册成 sync handler，返回的是**真 Value**（对象/布尔/数字）。
//   ⇒ 若由 ArkTS 侧注册 cache 路由，插件拿到的是 JSON 字符串，`obj.apiBaseUrl` 取不到，
//     JM 类插件的 `runtime:endpoints` 主机发现链依然失败。只有 Rust 原生 handler 能返回真对象，
//     且省一次 TSFN 往返。
//
// 上游对照（逐条）：
//   cache.get / cache.get.sync      → mod.rs:1753/1757 → handle_cache_get（:366）
//   cache.set / cache.set.sync      → mod.rs:1761/1765 → handle_cache_set（:382）
//   cache.set_if_absent             → mod.rs:1769      → handle_cache_set_if_absent（:406）
//   cache.compare_and_set           → mod.rs:1773      → handle_cache_compare_and_set（:437）
//   cache.delete                    → mod.rs:1777      → 内联 remove
//   opencc.convert                  → mod.rs:1705 blocking handler（**我方为 passthrough，见下**）
//   runtime.gc                      → mod.rs:1787      （**我方 no-op 返回 false，见下**）
//   runtime.is_task_group_cancelled → mod.rs:1793      → 恒 false（我方无任务组取消语义）
//   image.crop_by_regions           → mod.rs:1714      （**未实现**：需要 image 解码 + WebP 编码，
//                                                        上游靠 rust/src/decode 那套；缺它只影响
//                                                        禁漫类拼图插件，不阻塞搜索/详情/章节）
//
// 有意偏差（都写死在这里，别默默改）：
//   1. `opencc.convert` 返回原文（passthrough）。理由：真 opencc 要带词典数据（我方 .rodata 已 5.1MB），
//      且上游 opencc 用在**显示层**繁简转换（Breeze/lib/util/text/chinese_convert.dart），不影响取数。
//      插件只需不再抛 [BRIDGE_CALL_FAILED]。真 opencc 记 TODO。
//   2. `runtime.gc` 返回 false（未回收）。上游会 run_gc；我们在 bridge handler 内调用 run_gc 有
//      自等风险（handler 就跑在 qjs worker 线程上），GC 是 advisory，返回 false 语义安全。
//   3. 缓存条目 TTL 与上游同值 30 分钟；但我们**没有后台 GC ticker**（上游 mod.rs:469
//      ensure_host_cache_gc_started 靠 tokio::spawn）⇒ 改为**读时惰性判过期**，语义等价且无线程成本。
//   4. 存储用 `std::sync::Mutex<HashMap>`，不引入 dashmap（我方 Cargo.toml 无该依赖，值大小 ≤500KB、
//      键数量 = 插件数×几十，锁竞争可忽略）。

use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::mpsc::{Receiver, SyncSender};
use std::sync::{Arc, Condvar, Mutex, Once, OnceLock};
use std::time::{Duration, Instant};

use anyhow::anyhow;
use serde_json::{json, Value};

/// 与上游一致（mod.rs:86）。
const HOST_CACHE_VALUE_MAX_BYTES: usize = 500 * 1024;
/// 与上游 `new_host_cache_entry` 一致（mod.rs:362）：写入即 30 分钟过期。
const HOST_CACHE_TTL: Duration = Duration::from_secs(30 * 60);

struct HostCacheEntry {
    value: Value,
    expires_at: Instant,
}

// -------------------------------------------------- s57 落盘（写穿 JSON，语义与内存逐字一致）
//
// 为什么要落盘：JM 类插件把 jwt / device id / ua / `runtime:endpoints` 放在 cache 里，
// 而这枚 HashMap 是进程内的 ⇒ 杀进程重开就全空，插件必须重跑主机发现（真机约 1.2 s，
// 首页请求抢在它前面就直接 404）并重登。落盘后「同一枚 scoped 键在 TTL 内」的值能跨重启恢复，
// 剩下的冷启动仍走插件自己的自愈腿（读落盘凭据 → POST /login）。
//
// 三条硬口径（守「所有插件都要能正常正确运行」）：
//   1. **键空间与 TTL 一字不改**：盘的键仍是 `scoped_key(runtime,key)`，恢复时**仍按 30 分钟
//      判过期**（盘上存的是「还剩多少毫秒」而不是绝对时间戳，读回时换算成 expires_at）。
//      ⇒ 任何插件都不会拿到比今天更"新鲜"的值，自带过期的那几族（ehentai/bika/copy/JM resp）
//        的自愈判删逻辑一行都不受影响。
//      ⚠ 有意设计（单测 persist_round_trip_keeps_value_types_and_ttl_relative 钉住）：因为存的是
//        「剩余量」而非绝对到期，重启后一个值可越过它原本的绝对到期继续存活，复活时长 = 落盘
//        时刻的剩余量（最多再活 30 分钟）。这是相对 TTL 的固有语义，不是缺陷。
//   2. **`cache.set(key, null)` 仍是「存入 null」不是删除**（今日行为：存 null ⇒ get 返 null；
//      若改成 remove 会让 get 落到调用方的 fallback，语义漂移）。删除只有 `cache.delete` 一条路。
//   3. 落盘**尽力而为**：无 storage_root（首帧前）/ 序列化失败 / 写失败一律只 `note` 一行，
//      内存路径照常工作 ⇒ 落盘坏最多退回今天的行为，不会把取数链拖挂。
//
// 装载时机 = `engine::init()` 里 `apply_storage_root` **之后**同步一次（`load_persisted()`），
// **刻意不做惰性读盘**：惰性读盘必须"每个 cache_* 入口都调一次 + 一面 loaded 旗"，而任何一条
// 忘接的入口就会把 delete 掉的键从旧盘复活（= 数据复活缺陷）。同步装载从结构上排除这类时序。
// 也**不挂在 install() 里** —— install 早于根下发，那时 persist_path() 恒 None 会静默空转。
//
// 有界性（防盘无上限增长）：条数上限 PERSIST_MAX_KEYS，超限**整份丢弃**（下次成功写重建），
// 并给每条目算进 value 长度上限（沿用 oversized 的 500KB 口径）。
const CACHE_PERSIST_FILE: &str = "/plugins/.host_cache.json";
const PERSIST_MAX_KEYS: usize = 512;
/// 单条目 value 序列化后的字节上限（与 oversized 同口径，超它就不落盘）。
const PERSIST_MAX_VALUE_BYTES: usize = HOST_CACHE_VALUE_MAX_BYTES;

/// 内存 + 盘的联合表。`loaded` = 是否已经把盘装载进来（只装一次，见上）。
struct HostCache {
    entries: HashMap<String, HostCacheEntry>,
    loaded: bool,
}

struct PersistEntry {
    value: Value,
    /// 落盘时刻剩余的存活毫秒数（读回时 now + 这个值 = expires_at）。
    remaining_ms: u64,
}

fn persist_path() -> Option<String> {
    let root = crate::engine::storage_root()?;
    Some(format!("{root}{CACHE_PERSIST_FILE}"))
}

/// 读盘。**盘不可读一律降级为空表**（只 note 一行）—— 文件不存在 = 正常首次启动。
fn read_persisted() -> Vec<(String, PersistEntry)> {
    match persist_path() {
        Some(p) => read_persisted_at(&p),
        None => Vec::new(),
    }
}

/// 路径参数化的一层（单测直接给临时目录，不碰进程级 storage_root）。
fn read_persisted_at(path: &str) -> Vec<(String, PersistEntry)> {
    let text = match std::fs::read_to_string(path) {
        Ok(t) => t,
        Err(_) => return Vec::new(),
    };
    let parsed: Value = match serde_json::from_str(&text) {
        Ok(v) => v,
        Err(e) => {
            crate::engine::note(&format!("cache persist parse failed: {e}"));
            return Vec::new();
        }
    };
    let Some(obj) = parsed.as_object() else {
        return Vec::new();
    };
    let mut out: Vec<(String, PersistEntry)> = Vec::with_capacity(obj.len());
    for (k, v) in obj {
        let remaining_ms = v.get("r").and_then(Value::as_u64).unwrap_or(0);
        if remaining_ms == 0 {
            continue; // 已过期：不装载（装载后读时仍会再判一次 TTL，这里只是省内存）
        }
        let Some(value) = v.get("v").cloned() else {
            continue;
        };
        out.push((k.clone(), PersistEntry { value, remaining_ms }));
    }
    out
}

/// 把盘上的条目灌进内存表（内存里已有的不覆盖）。幂等：`loaded` 已置位就直接返回 0。
/// 返回真正装载进来的条数（诊断用）。
///
/// 调用点**必须在 `engine::apply_storage_root` 之后** —— 根没落之前 `persist_path()` 恒 None，
/// 装载会静默空转（`install()` 比根更早跑，所以不能挂在 install 里）。
pub fn load_persisted() -> usize {
    {
        let guard = match cache_cell().lock() {
            Ok(g) => g,
            Err(_) => return 0,
        };
        if guard.loaded {
            return 0;
        }
    }
    let persisted = read_persisted();
    let mut guard = match cache_cell().lock() {
        Ok(g) => g,
        Err(_) => return 0,
    };
    guard.loaded = true;
    let restored = apply_persisted(&mut guard, &persisted, Instant::now());
    if restored > 0 {
        crate::engine::note(&format!("cache persist restored: {restored}"));
    }
    restored
}

/// 把盘上的条目并进内存表，**内存里已有的一律不覆盖**（那可能是本次会话更新的写，
/// 包括 `cache.delete` 之后的缺席 —— 缺席不是条目，所以删除不会被旧盘复活：delete 走的是
/// 「整份重写盘」，盘上也不再有它）。拆成纯函数是为了单测能直接喂构造的盘表，
/// 不碰进程级 cache_cell/STORAGE_ROOT（那两枚被多个测试共享，并行会互踩）。
fn apply_persisted(
    cache: &mut HostCache,
    persisted: &[(String, PersistEntry)],
    base: Instant,
) -> usize {
    let mut restored = 0usize;
    for (k, e) in persisted {
        if cache.entries.contains_key(k) {
            continue;
        }
        cache.entries.insert(
            k.clone(),
            HostCacheEntry {
                value: e.value.clone(),
                expires_at: base + Duration::from_millis(e.remaining_ms),
            },
        );
        restored += 1;
    }
    restored
}

/// 把内存表快照成待落盘 JSON（只留未过期 + 单条目大小合规的）。拆出来是为了能单测。
fn persist_snapshot(cache: &HostCache) -> serde_json::Map<String, Value> {
    let now = Instant::now();
    let mut obj: serde_json::Map<String, Value> = serde_json::Map::new();
    for (k, e) in cache.entries.iter() {
        if e.expires_at <= now {
            continue;
        }
        let bytes = match serde_json::to_vec(&e.value) {
            Ok(b) => b,
            Err(_) => continue,
        };
        if bytes.len() > PERSIST_MAX_VALUE_BYTES {
            continue;
        }
        obj.insert(
            k.clone(),
            json!({
                "v": e.value,
                "r": (e.expires_at - now).as_millis() as u64,
            }),
        );
    }
    obj
}

/// 序列化 + 落盘（含目录兜底）。返回 Err(错误文本) 供调用方 note。
fn write_persisted_at(path: &str, obj: &serde_json::Map<String, Value>) -> Result<(), String> {
    let text = serde_json::to_string(&Value::Object(obj.clone()))
        .map_err(|e| format!("serialize failed: {e}"))?;
    // 目录可能还没建（首次下载之前 plugins/ 不存在）；mkdir 失败交给下面的 write 报错。
    if let Some(dir) = path.rfind('/').map(|i| &path[..i]) {
        if !dir.is_empty() {
            let _ = std::fs::create_dir_all(dir);
        }
    }
    std::fs::write(path, text).map_err(|e| format!("write failed: {e}"))
}

/// 把一份快照写到 path（含条数超限整份丢弃 + 删旧盘）。返回真正写出去的条数。
/// 生产路径（writer 线程）与单测同步路径（persist_locked_at）共用这一份落盘逻辑。
fn write_snapshot_at(path: &str, obj: &serde_json::Map<String, Value>) -> usize {
    if obj.len() > PERSIST_MAX_KEYS {
        // 超限：整份丢弃（下次成功写重建）。宁可不持久化，也不无界增长。
        crate::engine::note(&format!(
            "cache persist skipped: {} keys > {PERSIST_MAX_KEYS}",
            obj.len()
        ));
        let _ = std::fs::remove_file(path);
        return 0;
    }
    match write_persisted_at(path, obj) {
        Ok(_) => obj.len(),
        Err(e) => {
            crate::engine::note(&format!("cache persist {e}"));
            0
        }
    }
}

// -------------------------------------------------- F2 落盘 writer 线程（消除写放大）
//
// 为什么必须有专职线程：cache_set 等 sync handler 跑在**唯一的 qjs worker** 上
// （vendored bridge 的 sync 路径），旧实现持 cache 锁做整表序列化 + fs::write 整文件覆盖，
// n 次 set = O(n²) 累计重写、全插件停摆。现在锁内只生成快照，落盘移交本线程。
//
// 合并语义（容量 1 + 最新者胜）：通道里至多存「最新待写快照」一份；生产者在锁内
// try_send，撞 Full 就把旧份抽出来作废（它的内容是本份的子集——本份生成更晚、含全部未过期
// 条目），再塞入本份 ⇒ 写期间的一串 set 合并成一次写，且**最终态一定落盘**（登录链收尾的
// 最后几次 cache.set 不会被节流丢掉）。被作废的旧份不 bump DONE——它由「补位的新份」补偿，
// 新份写出时 DONE 一并追平（见 flush_now）。
//
// 丢失窗口（如实注明）：进程在 set 后立刻被杀，可能丢最后一笔（快照还在队列/正在写）。
// 兜底手段已就绪（cacheFlush ⇒ flush_now 同步排空落盘队列），但 App 侧尚未在 onBackground
// 接线调用——接线涉及同步 flush 在后台窗口的耗时，需单独真机验证，故当前丢失窗口仍开放。

/// 一份待落盘快照 + 入队序号。
struct PersistJob {
    path: String,
    obj: serde_json::Map<String, Value>,
    /// 入队序号（单调）。flush_now 靠 PERSIST_DONE 追平它判断「调用时刻的快照都已落盘」。
    seq: u64,
}

/// 专职 writer 线程的全部共享状态。
struct PersistWorker {
    /// 任务通道，容量 1：只存「最新待写快照」。
    tx: SyncSender<PersistJob>,
    /// 共享收件箱：生产者 try_send 撞 Full 时在这里把旧份抽出来作废（最新者胜）。
    /// ⚠ 这把锁只给 try_recv 的短暂互斥；writer 线程**绝不持它阻塞**——否则生产者的抽干
    /// 会与下一次入队互锁（写者持锁等任务、任务只由生产者给 ⇒ 死锁）。阻塞等待改用 cv。
    rx: Mutex<Receiver<PersistJob>>,
    /// writer 睡下前的「查队列 ⇒ 睡下」临界区锁 + 任务到达/完成通知（替代阻塞 recv 的等待原语，
    /// 原因见 rx 字段注释）。生产者入队成功后也持它 notify，杜绝「查空 → 睡下」之间的丢唤醒。
    gate: Mutex<()>,
    cv: Condvar,
}

static PERSIST_WORKER: OnceLock<Arc<PersistWorker>> = OnceLock::new();
/// 已入队（含被合并作废）的快照总数；flush_now 等待 PERSIST_DONE 追平调用时刻的它。
static PERSIST_SEQ: AtomicU64 = AtomicU64::new(0);
/// writer 已完成（写出或作废）的快照总数。每个 job 的 seq 恰被追平一次 ⇒ DONE ≥ target
/// ⇔ 序号 ≤ target 的快照全部落盘（或被更新的快照覆盖落盘）。
static PERSIST_DONE: AtomicU64 = AtomicU64::new(0);

fn persist_worker() -> &'static Arc<PersistWorker> {
    PERSIST_WORKER.get_or_init(|| {
        let (tx, rx) = std::sync::mpsc::sync_channel::<PersistJob>(1);
        let worker = Arc::new(PersistWorker {
            tx,
            rx: Mutex::new(rx),
            gate: Mutex::new(()),
            cv: Condvar::new(),
        });
        let w = Arc::clone(&worker);
        if std::thread::Builder::new()
            .name("breeze-cache-persist".to_string())
            .spawn(move || persist_writer_main(&w))
            .is_err()
        {
            // 线程建不起来（病态）：通道收件端仍被 OnceLock 持有 ⇒ 不会 Disconnected，但没人消费。
            // note 一行；flush_now 的有界等待兜底防悬挂。落盘退化为「尽力而为」失败。
            crate::engine::note("cache persist: writer thread spawn failed");
        }
        worker
    })
}

fn persist_writer_main(w: &PersistWorker) {
    loop {
        // 阻塞等待任务：持 gate 查队列，空则睡在 cv 上（gate 在 wait 期间释放，生产者能拿 gate 发信号）。
        let job = {
            let mut gate = match w.gate.lock() {
                Ok(g) => g,
                Err(_) => return, // gate 被毒化 = writer 线程内曾 panic；本线程使命已尽，退出。
            };
            loop {
                let taken = w.rx.lock().map(|g| g.try_recv().ok()).unwrap_or(None);
                if let Some(job) = taken {
                    break job;
                }
                // wait 返回 LockResult（携带 poison 状态）；gate 被毒化 = writer 内曾 panic ⇒ 退出。
                match w.cv.wait(gate) {
                    Ok(g) => gate = g,
                    Err(_) => return,
                }
            }
        };
        // 落盘（fs::write 在锁外）+ 追平 DONE + 通知 flush_now 等待者。
        // 失败/超限的 note 由 write_snapshot_at 内部负责（与原同步路径同一口径）。
        write_snapshot_at(&job.path, &job.obj);
        PERSIST_DONE.fetch_max(job.seq, Ordering::SeqCst);
        // scan-fix(主审补漏): notify 必须持 gate —— 不持锁时与 flush_now 的「查 DONE ⇒ 睡下」
        // 存在丢唤醒窗口(waiter 尚未入等待队列时 notify 落空),flush_now 会一路睡到 30s
        // 兜底 deadline,而它跑在 ArkTS 主线程的 onBackground 路径上 = ANR。与 enqueue_persist
        // 侧同协议:持 gate notify,waiter 的「查谓词⇒睡下」也在 gate 临界区内,二者必有一方看见另一方。
        if let Ok(_gate) = w.gate.lock() {
            w.cv.notify_all();
        }
    }
}

/// 把一份快照交给 writer 线程（调用方已持 cache 锁 ⇒ 生产者天然串行，无并发竞争）。
fn enqueue_persist(path: String, obj: serde_json::Map<String, Value>) {
    let w = persist_worker();
    let seq = PERSIST_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    let job = PersistJob { path, obj, seq };
    let mut queued = false;
    match w.tx.try_send(job) {
        Ok(()) => queued = true,
        Err(std::sync::mpsc::TrySendError::Full(job)) => {
            // 最新者胜：抽干旧份（作废，不 bump DONE——由补位的新份补偿），再塞本份。
            let _ = w.rx.lock().ok().and_then(|g| g.try_recv().ok());
            if w.tx.try_send(job).is_ok() {
                queued = true;
            } else {
                // 重试仍满（持锁串行下理论不可能；防御）：本份丢弃，但追平 DONE 防 flush 悬挂。
                PERSIST_DONE.fetch_max(seq, Ordering::SeqCst);
            }
        }
        Err(std::sync::mpsc::TrySendError::Disconnected(_)) => {
            // writer 已死（rx 被丢）：本份丢失，追平 DONE 防 flush 悬挂。
            PERSIST_DONE.fetch_max(seq, Ordering::SeqCst);
        }
    }
    if queued {
        // 持 gate notify：与 writer 的「查空 ⇒ 睡下」临界区互斥，杜绝丢唤醒。
        // ⚠ 必须把 guard 绑定到命名变量并在其作用域内 notify —— `let _ = gate` 会立刻 drop
        // （触发 let_underscore_lock lint 且 notify 脱锁）。_gate 前缀免未使用告警。
        if let Ok(_gate) = w.gate.lock() {
            w.cv.notify_all();
        }
    }
}

/// 同步等待「调用时刻已入队的全部快照」落盘完成（供 onBackground / 退出路径兜底）。
/// 返回时：序号 ≤ 调用时刻 PERSIST_SEQ 的快照全部写出（或被更新的快照覆盖写出）。
pub fn flush_now() {
    // 从未排过队 ⇒ 无东西可等（也避免为此白建 writer 线程）。SEQ 只在 enqueue_persist 里增，
    // 增之前 worker 必已建好 ⇒ SEQ==0 时提前返回不会漏掉任何在途入队。
    if PERSIST_SEQ.load(Ordering::SeqCst) == 0 {
        return;
    }
    let w = persist_worker();
    let target = PERSIST_SEQ.load(Ordering::SeqCst);
    if PERSIST_DONE.load(Ordering::SeqCst) >= target {
        return; // 已追平。
    }
    // 同步等待 DONE 追平 target。writer 每完成一份都 fetch_max(DONE)+notify_all ⇒ 必被唤醒。
    // 上限 30s 仅作「writer 线程意外死亡」的兜底（正常路径 ms 级返回），防 ArkTS 主线程悬挂。
    let deadline = Instant::now() + Duration::from_secs(30);
    let mut gate = match w.gate.lock() {
        Ok(g) => g,
        Err(_) => return,
    };
    while PERSIST_DONE.load(Ordering::SeqCst) < target {
        let remaining = deadline.saturating_duration_since(Instant::now());
        if remaining.is_zero() {
            crate::engine::note("cache flush: wait timed out (writer stuck?)");
            return;
        }
        let (g, _) = match w.cv.wait_timeout(gate, remaining) {
            Ok(pair) => pair,
            Err(_) => return,
        };
        gate = g;
    }
}

/// 把当前**未过期**条目写穿到盘：锁内只生成快照，落盘移交 writer 线程（见上 F2 区块）。
/// 调用方必须已持 cache 锁。
///
/// **`loaded` 闸门（必须已读过盘才允许写）**：这条同时挡掉两类危害 ——
///   ① 顺序危害：万一有 cache 写发生在装载之前，那一次写会把旧盘整份覆盖掉（装载没读到、
///      盘上却被清空）；闸门让"读"恒在"写"之前。
///   ② 测试危害：宿主 `cargo test --lib` 不跑 `engine::init`，装载永不发生 ⇒ 既有 cache 单测
///      不会真往盘上写（否则会以 STORAGE_ROOT 那个 `/data/storage/...` 路径在宿主机盘根建目录）。
fn persist_locked(cache: &HostCache) {
    if !cache.loaded {
        return;
    }
    let Some(path) = persist_path() else {
        return; // 无根 = 首帧前，静默跳过（不算异常，避免刷屏）
    };
    // 锁内只做快照（O(条目) 的逐条序列化 + 大小过滤），整表再序列化 + fs::write 全部移出锁外。
    let obj = persist_snapshot(cache);
    enqueue_persist(path, obj);
}

/// 路径参数化的一层（单测直接给临时路径，不碰进程级 storage_root / writer 线程）。
/// 返回真正写出去的条数（超限丢弃时返回 0）。生产路径已改走 writer 线程，这里只服务单测。
fn persist_locked_at(cache: &HostCache, path: &str) -> usize {
    let obj = persist_snapshot(cache);
    write_snapshot_at(path, &obj)
}

fn cache_cell() -> &'static Mutex<HostCache> {
    static CACHE: OnceLock<Mutex<HostCache>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HostCache {
        entries: HashMap::new(),
        loaded: false,
    }))
}

/// 与上游 `scoped_route_key` 逐字一致（mod.rs:337）：`{runtime}::{key}`。
fn scoped_key(runtime: &str, key: &str) -> String {
    format!("{runtime}::{key}")
}

fn oversized(value: &Value) -> bool {
    serde_json::to_vec(value)
        .map(|bytes| bytes.len() > HOST_CACHE_VALUE_MAX_BYTES)
        .unwrap_or(true)
}

fn fresh(value: Value) -> HostCacheEntry {
    HostCacheEntry {
        value,
        expires_at: Instant::now() + HOST_CACHE_TTL,
    }
}

/// 上游 handle_cache_get（mod.rs:366-380）：命中返原值，未命中返 args[1] 兜底（缺省 null）。
/// 偏差 3：命中前先判 TTL（上游靠 ticker，我们惰性清）。
/// 读路径**不写盘**（含清过期条目）：盘的收敛交给下一次写，读保持零 IO 成本。
fn cache_get(runtime: &str, args: &[Value]) -> Result<Value, anyhow::Error> {
    let key = args
        .first()
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("cache.get 参数无效: 缺少 key"))?;
    let fallback = args.get(1).cloned().unwrap_or(Value::Null);
    let scoped = scoped_key(runtime, key);
    let mut guard = cache_cell()
        .lock()
        .map_err(|_| anyhow!("cache lock poisoned"))?;
    let now = Instant::now();
    match guard.entries.get_mut(&scoped) {
        Some(entry) if entry.expires_at > now => Ok(entry.value.clone()),
        Some(_) => {
            // 已过期：清掉并走 fallback（与上游 ticker 收敛后的行为一致）
            guard.entries.remove(&scoped);
            Ok(fallback)
        }
        None => Ok(fallback),
    }
}

/// 上游 handle_cache_set（mod.rs:382-404）：超限**静默 false**（只 warn，不抛）。
/// s57：成功写入后写穿到盘（`null` 也照存，见文件头口径 2）。
fn cache_set(runtime: &str, args: &[Value]) -> Result<Value, anyhow::Error> {
    let key = args
        .first()
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("cache.set 参数无效: 缺少 key"))?;
    let value = args.get(1).cloned().unwrap_or(Value::Null);
    if oversized(&value) {
        crate::engine::note(&format!(
            "cache.set skipped oversized: {key} (>{} bytes)",
            HOST_CACHE_VALUE_MAX_BYTES
        ));
        return Ok(json!(false));
    }
    let mut guard = cache_cell()
        .lock()
        .map_err(|_| anyhow!("cache lock poisoned"))?;
    guard
        .entries
        .insert(scoped_key(runtime, key), fresh(value));
    persist_locked(&guard);
    Ok(json!(true))
}

/// 上游 handle_cache_set_if_absent（mod.rs:406-435）。
fn cache_set_if_absent(runtime: &str, args: &[Value]) -> Result<Value, anyhow::Error> {
    let key = args
        .first()
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("cache.set_if_absent 参数无效: 缺少 key"))?;
    let value = args.get(1).cloned().unwrap_or(Value::Null);
    if oversized(&value) {
        return Ok(json!(false));
    }
    let scoped = scoped_key(runtime, key);
    let mut guard = cache_cell()
        .lock()
        .map_err(|_| anyhow!("cache lock poisoned"))?;
    let expired = guard
        .entries
        .get(&scoped)
        .map(|e| e.expires_at <= Instant::now())
        .unwrap_or(false);
    if expired {
        guard.entries.remove(&scoped);
    }
    let updated = match guard.entries.entry(scoped) {
        std::collections::hash_map::Entry::Vacant(e) => {
            e.insert(fresh(value));
            true
        }
        std::collections::hash_map::Entry::Occupied(_) => false,
    };
    if updated {
        persist_locked(&guard);
    }
    Ok(json!(updated))
}

/// 上游 handle_cache_compare_and_set（mod.rs:437-467）：值全等才替换。
fn cache_compare_and_set(runtime: &str, args: &[Value]) -> Result<Value, anyhow::Error> {
    let key = args
        .first()
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("cache.compare_and_set 参数无效: 缺少 key"))?;
    let expected = args.get(1).cloned().unwrap_or(Value::Null);
    let next = args.get(2).cloned().unwrap_or(Value::Null);
    if oversized(&next) {
        return Ok(json!(false));
    }
    let scoped = scoped_key(runtime, key);
    let mut guard = cache_cell()
        .lock()
        .map_err(|_| anyhow!("cache lock poisoned"))?;
    let updated = match guard.entries.get_mut(&scoped) {
        Some(entry) if entry.value == expected && entry.expires_at > Instant::now() => {
            *entry = fresh(next);
            true
        }
        _ => false,
    };
    if updated {
        persist_locked(&guard);
    }
    Ok(json!(updated))
}

/// s57：删除同时落盘（否则冷启会被旧盘复活 —— 这是登出/清缓存的正确性关键）。
fn cache_delete(runtime: &str, args: &[Value]) -> Result<Value, anyhow::Error> {
    let key = args
        .first()
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("cache.delete 参数无效: 缺少 key"))?;
    let mut guard = cache_cell()
        .lock()
        .map_err(|_| anyhow!("cache lock poisoned"))?;
    let removed = guard.entries.remove(&scoped_key(runtime, key));
    if removed.is_some() {
        persist_locked(&guard);
    }
    Ok(json!(removed.is_some()))
}

/// opencc.convert：args[0] 必须是 `{text, config}`（上游 opencc_convert_with_json_arg，mod.rs:138）。
/// **有意偏差 1**：校验形状后原样返回 text（不做繁简转换）。形状校验必须保留 —— 插件传错形状时
/// 应该像上游一样报错，否则我们掩盖的是插件 bug 而不是我们的缺口。
fn opencc_passthrough(_runtime: &str, args: &[Value]) -> Result<Value, anyhow::Error> {
    let arg = args
        .first()
        .ok_or_else(|| anyhow!("opencc 需要一个 JSON 参数"))?;
    let obj = arg
        .as_object()
        .ok_or_else(|| anyhow!("opencc.convert 参数必须是 JSON 对象"))?;
    let text = obj
        .get("text")
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("opencc.convert 缺少 text 字段"))?;
    obj.get("config")
        .and_then(Value::as_str)
        .ok_or_else(|| anyhow!("opencc.convert 缺少 config 字段（如 t2s.json）"))?;
    Ok(json!(text))
}

static ROUTES_INSTALLED: Once = Once::new();
static NATIVE_CALLS: AtomicUsize = AtomicUsize::new(0);

/// 已注册的原生路由名（诊断面板可读，装包后一眼确认这批改动的确进了 .so）。
pub const NATIVE_ROUTE_NAMES: [&str; 10] = [
    "cache.get",
    "cache.get.sync",
    "cache.set",
    "cache.set.sync",
    "cache.set_if_absent",
    "cache.compare_and_set",
    "cache.delete",
    "opencc.convert",
    "runtime.gc",
    "runtime.is_task_group_cancelled",
];

/// 路由名是否被原生路由占用。host_bridge::register 的入口防护用：防止 ArkTS 侧注册同名路由
/// 静默顶掉原生路由（原生路由是 cache/runtime 族的根，被顶掉 = 缓存/运行时全失效）。
/// ⚠ 比对的是**已 trim** 的名字：vendored 的 normalize_bridge_route_name 会 trim，
/// " cache.get " 注册后就是 "cache.get"，同样构成冲突。
pub fn is_native_route(name: &str) -> bool {
    NATIVE_ROUTE_NAMES.contains(&name)
}

/// 由 `engine::init()` 首次建运行时时调用（幂等：Once）。
/// 注意顺序：必须在 AsyncHostRuntime 建好之前或之后都安全 —— 这三族路由只碰本模块的
/// HashMap 与 engine::note，不碰运行时句柄，因此不存在初始化环。
pub fn install() {
    ROUTES_INSTALLED.call_once(|| {
        let mut failed: Vec<String> = Vec::new();

        let mut sync: Vec<(&str, fn(&str, &[Value]) -> Result<Value, anyhow::Error>)> = Vec::new();
        sync.push(("cache.get", cache_get));
        sync.push(("cache.get.sync", cache_get));
        sync.push(("cache.set", cache_set));
        sync.push(("cache.set.sync", cache_set));
        sync.push(("cache.set_if_absent", cache_set_if_absent));
        sync.push(("cache.compare_and_set", cache_compare_and_set));
        sync.push(("cache.delete", cache_delete));
        sync.push(("opencc.convert", opencc_passthrough));

        for (name, f) in sync {
            let handler: fn(&str, &[Value]) -> Result<Value, anyhow::Error> = f;
            let result = rquickjs_playground::register_bridge_route_sync_handler(
                name.to_string(),
                move |runtime, args| {
                    NATIVE_CALLS.fetch_add(1, Ordering::Relaxed);
                    handler(&runtime, &args)
                },
            );
            if let Err(e) = result {
                failed.push(format!("{name}: {e}"));
            }
        }

        // runtime.gc ⇒ 有意偏差 2：no-op 返回 false（未回收），不冒自等风险。
        if let Err(e) = rquickjs_playground::register_bridge_route_sync_handler(
            "runtime.gc",
            move |_, _| {
                NATIVE_CALLS.fetch_add(1, Ordering::Relaxed);
                Ok(json!(false))
            },
        ) {
            failed.push(format!("runtime.gc: {e}"));
        }

        // runtime.is_task_group_cancelled ⇒ 恒 false：我方没有任务组取消语义（上游靠
        // CANCELLED_TASK_GROUPS + 120s TTL，取消源是 Dart 侧下拉刷新打断，我们没有）。
        if let Err(e) = rquickjs_playground::register_bridge_route_sync_handler(
            "runtime.is_task_group_cancelled",
            move |_, _| {
                NATIVE_CALLS.fetch_add(1, Ordering::Relaxed);
                Ok(json!(false))
            },
        ) {
            failed.push(format!("runtime.is_task_group_cancelled: {e}"));
        }

        let msg = if failed.is_empty() {
            format!("host_routes installed: {}/10", NATIVE_ROUTE_NAMES.len())
        } else {
            format!(
                "host_routes PARTIAL ({}/10) 失败: {}",
                NATIVE_ROUTE_NAMES.len() - failed.len(),
                failed.join(" | ")
            )
        };
        crate::engine::note(&msg);
    });
}

/// 诊断用：已注册的原生路由被调用过多少次（证明「通到了」而不只是「注册了」）。
pub fn native_call_count() -> usize {
    NATIVE_CALLS.load(Ordering::Relaxed)
}

// ---------------------------------------------------------------- 单元测试（宿主 cargo test --lib）

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cache_get_returns_real_object_not_string() {
        // 这条测试钉住「必须在 Rust 侧注册」的**根因**：handler 返回的必须是 Value::Object。
        let v = cache_set(
            "rt1",
            &[
                json!("runtime:endpoints"),
                json!({"apiBaseUrl": "https://jm.test", "updatedAt": 1}),
            ],
        )
        .unwrap();
        assert_eq!(v, json!(true));
        let got = cache_get("rt1", &[json!("runtime:endpoints"), json!(null)]).unwrap();
        assert!(
            got.is_object(),
            "cache.get 必须返回真对象；返回字符串 ⇒ 插件 obj.apiBaseUrl 取不到（got {got:?}）"
        );
        assert_eq!(got["apiBaseUrl"].as_str(), Some("https://jm.test"));
    }

    #[test]
    fn cache_get_scopes_by_runtime_and_falls_back() {
        cache_set("rtA", &[json!("k"), json!("va")]).unwrap();
        assert_eq!(
            cache_get("rtB", &[json!("k"), json!("fb")]).unwrap(),
            json!("fb"),
            "键必须按 runtime 作用域隔离（上游 scoped_route_key）"
        );
        assert_eq!(
            cache_get("rtA", &[json!("k")]).unwrap(),
            json!("va"),
            "兜底参数缺省时不得影响命中"
        );
        assert_eq!(
            cache_get("rtA", &[json!("nope"), json!(null)]).unwrap(),
            Value::Null
        );
    }

    #[test]
    fn cache_if_absent_and_cas_semantics() {
        cache_set("rt2", &[json!("n"), json!(1)]).unwrap();
        assert_eq!(
            cache_set_if_absent("rt2", &[json!("n"), json!(2)]).unwrap(),
            json!(false),
            "已存在时 set_if_absent 必须 false 且不覆盖"
        );
        assert_eq!(cache_get("rt2", &[json!("n")]).unwrap(), json!(1));
        assert_eq!(
            cache_compare_and_set("rt2", &[json!("n"), json!(9), json!(3)]).unwrap(),
            json!(false),
            "expected 不符必须拒绝"
        );
        assert_eq!(
            cache_compare_and_set("rt2", &[json!("n"), json!(1), json!(3)]).unwrap(),
            json!(true)
        );
        assert_eq!(cache_get("rt2", &[json!("n")]).unwrap(), json!(3));
        assert_eq!(cache_delete("rt2", &[json!("n")]).unwrap(), json!(true));
        assert_eq!(cache_delete("rt2", &[json!("n")]).unwrap(), json!(false));
    }

    #[test]
    fn cache_set_rejects_oversized_silently() {
        let big = json!("x".repeat(HOST_CACHE_VALUE_MAX_BYTES + 8));
        assert_eq!(cache_set("rt3", &[json!("big"), big]).unwrap(), json!(false));
        assert_eq!(
            cache_get("rt3", &[json!("big"), json!("none")]).unwrap(),
            json!("none")
        );
    }

    #[test]
    fn cache_requires_key_argument() {
        assert!(cache_get("rt4", &[]).is_err());
        assert!(cache_set("rt4", &[json!(123)]).is_err());
        assert!(cache_delete("rt4", &[]).is_err());
    }

    // ------------------------------------------------ s57 落盘层单测
    // 口径：**只测纯函数 + 临时路径**，绝不碰进程级 cache_cell / STORAGE_ROOT（那两枚被上面
    // 几枚测试共享，cargo 默认并行会互踩；engine.rs 那三枚 jail 测试已经因此顺序相关）。

    fn s57_cache() -> HostCache {
        HostCache { entries: HashMap::new(), loaded: true }
    }

    /// 宿主临时目录下的独立路径（正斜杠 ⇒ 顺带覆盖 write 侧的目录兜底分支）。
    fn s57_path(tag: &str) -> String {
        let base = std::env::temp_dir().to_string_lossy().replace('\\', "/");
        format!("{base}/breeze-ohos-s57-{tag}-{}/plugins/.host_cache.json", crate::engine::next_id())
    }

    #[test]
    fn persist_round_trip_keeps_value_types_and_ttl_relative() {
        let path = s57_path("roundtrip");
        let mut cache = s57_cache();
        cache.entries.insert("rt::runtime:endpoints".to_string(), HostCacheEntry {
            value: json!({ "apiBaseUrl": "https://jm.test", "updatedAt": 1 }),
            expires_at: Instant::now() + Duration::from_secs(600),
        });
        cache.entries.insert("rt::auth.jwt".to_string(), HostCacheEntry {
            value: json!("tok"),
            expires_at: Instant::now() + Duration::from_secs(60),
        });
        // 已过期条目不得落盘（否则过期值会在每次重启后复活一次）
        cache.entries.insert("rt::dead".to_string(), HostCacheEntry {
            value: json!("gone"),
            expires_at: Instant::now() - Duration::from_secs(1),
        });
        assert_eq!(persist_locked_at(&cache, &path), 2, "过期条目不得落盘");

        let read = read_persisted_at(&path);
        assert_eq!(read.len(), 2);
        let mut restored = s57_cache();
        assert_eq!(apply_persisted(&mut restored, &read, Instant::now()), 2);
        let v = &restored.entries["rt::runtime:endpoints"].value;
        assert!(v.is_object(), "对象值必须原样恢复成对象（插件 obj.xxx 才取得到）");
        assert_eq!(v["apiBaseUrl"].as_str(), Some("https://jm.test"));
        assert_eq!(restored.entries["rt::auth.jwt"].value, json!("tok"));
        // 盘上存的必须是「还剩多少毫秒」而不是绝对时间戳 ⇒ 喂一个过去的 base 就该得到已过期条目
        let past = Instant::now() - Duration::from_secs(3600);
        let mut stale = s57_cache();
        apply_persisted(&mut stale, &read, past);
        let now = Instant::now();
        assert!(
            stale.entries.values().all(|e| e.expires_at <= now),
            "TTL 必须相对装载时刻起算（存绝对时间戳会一次不过期、一次秒过期两种错法）"
        );
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn persist_keeps_null_value_semantics_and_memory_wins_over_disk() {
        let path = s57_path("null-and-precedence");
        let mut cache = s57_cache();
        // example 插件 clearPluginCache 走的就是 cache.set(key, null) ⇒ null 必须能落盘并原样回来
        cache.entries.insert("rt::resp:/x".to_string(), HostCacheEntry {
            value: Value::Null,
            expires_at: Instant::now() + Duration::from_secs(300),
        });
        cache.entries.insert("rt::keep".to_string(), fresh(json!("from_disk")));
        assert_eq!(persist_locked_at(&cache, &path), 2);
        let read = read_persisted_at(&path);
        let nulls: Vec<&String> = read.iter()
            .filter(|(_, e)| e.value.is_null())
            .map(|(k, _)| k)
            .collect();
        assert_eq!(nulls, vec!["rt::resp:/x"], "null 不得被当成缺失丢掉（= 删除语义漂移）");

        // 内存优先：本次会话已写过/改过的键，盘不得覆盖
        let mut mem = s57_cache();
        mem.entries.insert("rt::keep".to_string(), fresh(json!("from_memory")));
        assert_eq!(apply_persisted(&mut mem, &read, Instant::now()), 1);
        assert_eq!(mem.entries["rt::keep"].value, json!("from_memory"), "盘不得覆盖内存里更新的写");
        assert!(mem.entries.contains_key("rt::resp:/x"));
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn persist_bounds_keys_and_drops_oversized_value() {
        let path = s57_path("bounds");
        let mut cache = s57_cache();
        cache.entries.insert("rt::big".to_string(), HostCacheEntry {
            value: json!("x".repeat(PERSIST_MAX_VALUE_BYTES + 8)),
            expires_at: Instant::now() + Duration::from_secs(300),
        });
        // 单条目超上限：整份仍要写出（只丢这一条），因为 cache_set 那层已拦 oversized，
        // 这条只是兜底（防止未来有人绕过 cache_set 直接塞表）。
        assert_eq!(persist_locked_at(&cache, &path), 0, "超上限的单条目不得落盘");
        assert_eq!(read_persisted_at(&path).len(), 0);

        let mut many = s57_cache();
        for i in 0..=PERSIST_MAX_KEYS {
            many.entries.insert(format!("rt::k{i}"), fresh(json!(i)));
        }
        assert_eq!(
            persist_locked_at(&many, &path),
            0,
            "条数超 PERSIST_MAX_KEYS 必须整份丢弃（宁可不持久化，也不让盘无上限增长）"
        );
        assert!(!std::path::Path::new(&path).exists(), "整份丢弃时必须把旧盘一起删掉，避免半新半旧");
    }

    #[test]
    fn persist_unreadable_or_corrupt_file_degrades_to_empty() {
        let path = s57_path("corrupt");
        std::fs::create_dir_all(path.rsplit_once('/').unwrap().0).unwrap();
        std::fs::write(&path, b"{not json").unwrap();
        assert_eq!(read_persisted_at(&path).len(), 0, "坏盘必须降级为空表，不得让 init 失败");
        std::fs::write(&path, b"[1,2,3]").unwrap();
        assert_eq!(read_persisted_at(&path).len(), 0, "顶层不是对象一律忽略");
        let _ = std::fs::remove_file(&path);
    }

    #[test]
    fn opencc_passthrough_validates_shape_but_skips_conversion() {
        let out = opencc_passthrough("rt5", &[json!({"text": "問答", "config": "t2s.json"})]).unwrap();
        assert_eq!(out, json!("問答"), "有意偏差 1：passthrough，不改字");
        assert!(opencc_passthrough("rt5", &[]).is_err(), "缺参数必须像上游一样报错");
        assert!(opencc_passthrough("rt5", &[json!("問答")]).is_err(), "非对象必须报错");
        assert!(
            opencc_passthrough("rt5", &[json!({"text": "x"})]).is_err(),
            "缺 config 必须报错（上游同样拒）"
        );
    }

    #[test]
    fn route_names_match_upstream_literals_exactly() {
        // 上游常量原文抄自 Breeze/rust/src/qjs/mod.rs:75-85；一个字符都不能差。
        let expect = [
            "cache.get",
            "cache.get.sync",
            "cache.set",
            "cache.set.sync",
            "cache.set_if_absent",
            "cache.compare_and_set",
            "cache.delete",
            "opencc.convert",
            "runtime.gc",
            "runtime.is_task_group_cancelled",
        ];
        assert_eq!(NATIVE_ROUTE_NAMES, expect);
    }
}
