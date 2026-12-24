/**
 * 职责：JM 系图站「水平分块混淆」的反混淆 + 内容自适应检测。
 *   真机 BUG（截图 m05809）：一张漫画页被切成约 10 个等高水平条带且**顺序倒置**（上半黑边、下半天空）。
 *   下载与解码都成功，只是块序反了；插件不做还原（bundle 里 scramble/segment/decodeImage 计数全 = 0）
 *   ⇒ 必须宿主自己做。
 *
 * 算法逐条对齐上游 Rust（**勿自创**）：
 *   - Breeze/rust/src/decode/decode.rs:9   `const SCRAMBLE_ID: i32 = 220980;`
 *   - Breeze/rust/src/decode/segmentation.rs:13  picture_name = url 末段再按 '.' 切第一段
 *   - :52 get_segmentation_num（三段阈值 + md5 十六进制串**最后一个字符的 ASCII 码**取模）
 *   - :29-41 block_size = h/num，remainder = h%num，**最后一块吃 remainder**
 *   - :81 `for &(start,end) in blocks.iter().rev()` ⇒ 源块倒序依次拷到目标顶部往下
 * 与上游三处有意差异：
 *   1. 上游重编码 quality 75 webp；我们直接改 PixelMap 像素（不重编码 ⇒ 无损、省 CPU）。
 *   2. 上游按 RgbImage（3 通道）搬；我们按 PixelMap 缓冲区（RGBA_8888，4 通道）搬，
 *      并先用 getPixelBytesNumber() 校验 stride == w*4，不等直接跳过 —— 宁花屏不崩。
 *   3. **判据**：上游 = `uuid == bf99008d… || 插件 isJm 返回裸 true`（picture.dart:42-89）。
 *      实测手里两个 JM 系 bundle（jjmhw 0.4.0 / mhg 0.1.0）**都没导出 isJm**、uuid 也不同
 *      ⇒ 上游那套对真机这批插件恒 false（上游同样不会反混淆它们）。故本方在 uuid/isJm 之外
 *      再加「内容自证」检测 + 插件设置页手动强开/强关，判据三级：手动 > uuid/isJm > 内容检测。
 * ★ 与上游一致的一处**已知不完美**（bug-compatible，勿改）：h % num ≠ 0 时，上游与本实现都把
 *   remainder 加在**源侧最后一块**，于是重排后接缝会偏移最多 remainder 行（1080 高、num=14/16 时
 *   2–8 行的错位）。要「数学正确」就得改成目标侧 tall-first，那会与上游产物不一致 ⇒ 保持原样。
 */
import { image } from '@kit.ImageKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { md5Hex } from './Md5';
import { Logger } from '../../util/Logger';

/** 与上游 decode.rs:9 同值，勿改。 */
export const SCRAMBLE_ID: number = 220980;

/** 上游 picture.dart:23 写死的 JM 插件 uuid（仅白名单用，见文件头差异 3）。 */
export const JM_PLUGIN_UUID: string = 'bf99008d-010b-4f17-ac7c-61a9b57dc3d9';

/** 反混淆模式（preferences 键 `jmDeobf:<插件 uuid>`）。 */
export class JmMode {
  static readonly AUTO: string = 'auto';
  static readonly ON: string = 'on';
  static readonly OFF: string = 'off';
}

/**
 * 分块数（逐字对应上游 get_segmentation_num）。
 * 注意上游取 **md5 十六进制串最后一个字符的 ASCII 码**再取模，不是该字符的数值。
 */
export function segmentationNum(chapterId: number, pictureName: string): number {
  if (chapterId < SCRAMBLE_ID) {
    return 0;
  }
  if (chapterId < 268850) {
    return 10;
  }
  const hex: string = md5Hex('' + chapterId + pictureName);
  if (hex.length === 0) {
    return 0;
  }
  const lastCode: number = hex.charCodeAt(hex.length - 1);
  if (chapterId > 421926) {
    return (lastCode % 8) * 2 + 2;
  }
  return (lastCode % 10) * 2 + 2;
}

/** url → picture_name（上游 rsplit('/').next().split('.').next()）。 */
export function pictureNameOf(url: string): string {
  const idx: number = url.lastIndexOf('/');
  const last: string = idx >= 0 ? url.slice(idx + 1) : url;
  const dot: number = last.indexOf('.');
  return dot >= 0 ? last.slice(0, dot) : last;
}

/** 字节魔数是否 GIF（上游 num<=1 || GIF 直接原样返回）。 */
export function isGifBytes(buf: ArrayBuffer): boolean {
  if (buf.byteLength < 4) {
    return false;
  }
  const b: Uint8Array = new Uint8Array(buf, 0, 4);
  return b[0] === 0x47 && b[1] === 0x49 && b[2] === 0x46 && b[3] === 0x38; // 'GIF8'
}

// ------------------------------------------------------------------ 裁决环（dev report 面板取证）
//
// 真机反馈 2026-12-24:「把反混淆裁决直接放进 dev report 面板,我直接复制发给你」。
// 进程级环形缓冲(不落盘、不含 PII:只有章节号 / 图 URL 末段 / 计数 / 裁决),留最近 24 条。
// 判读:forced/detected = 已写回;vetoed = 重排后纵向不连续总量上升>5%(疑非倒序分块方案,
// 未写回);not-scrambled = detect 自证否决;skip-* = 未动手(原因在串里)。
const VERDICT_RING_MAX: number = 24;
const verdictRing: string[] = [];

function recordVerdict(entry: string): void {
  verdictRing.push(entry);
  if (verdictRing.length > VERDICT_RING_MAX) {
    verdictRing.splice(0, verdictRing.length - VERDICT_RING_MAX);
  }
}

/** 裁决环原文(面板 27 行 / 复制 JSON 用);空环给引导文案。 */
export function deobfVerdictHint(): string {
  if (verdictRing.length === 0) {
    return '(空:本进程还没发生过反混淆——先翻几页 JM 系图源再开面板)';
  }
  return verdictRing.join(' | ');
}

/** 判据：手动开关优先，其次 uuid 白名单，最后插件 isJm 探测结果。 */
export function shouldDeobfuscate(mode: string, uuid: string, probedIsJm: boolean): boolean {
  if (mode === JmMode.OFF) {
    return false;
  }
  if (mode === JmMode.ON) {
    return true;
  }
  if (uuid === JM_PLUGIN_UUID) {
    return true;
  }
  return probedIsJm;
}

/**
 * 把 src 的 num 个水平块**倒序**搬进 dst（上游 :79-93 的逐字实现，纯函数便于离线对拍）。
 * 返回 false = 参数越界（未完整写 dst）。
 */
export function rearrangeBlocks(
  sv: Uint8Array,
  dv: Uint8Array,
  h: number,
  num: number,
  rowBytes: number
): boolean {
  const blockRows: number = Math.floor(h / num);
  if (blockRows <= 0) {
    return false;
  }
  const blockBytes: number = blockRows * rowBytes;
  const lastBlockBytes: number = blockBytes + (h % num) * rowBytes;
  const total: number = sv.length;
  let dstY: number = 0;
  for (let i = num - 1; i >= 0; i--) {
    const len: number = i === num - 1 ? lastBlockBytes : blockBytes;
    const srcBegin: number = i * blockBytes;
    const srcEnd: number = srcBegin + len;
    const dstBegin: number = dstY * rowBytes;
    if (srcEnd > total || dstBegin + len > total) {
      return false;
    }
    // s116 性能（用户报「加载时下滑严重卡顿掉帧」）：这一段原本是**逐字节单赋值**，
    // 1080x2400 RGBA ≈ 10 MB ⇒ 每页约 1e7 次 JS 元素写，且它跑在 ArkTS 主线程上
    // （readPixelsToBuffer / writeBufferToPixels 两端都在主线程，中间这段纯 JS 也在）。
    // TypedArray.set(subarray) 是同源同布局的整块搬移（底层 memmove 语义），与逐字节
    // 赋值的落点逐像素等价：dst 布局、块序、越界判定一行都没动，只是把 1e7 次解释执行
    // 换成一次原生拷贝。subarray 是视图不拷贝，所以中间不产生第二个 10 MB 分配。
    dv.set(sv.subarray(srcBegin, srcEnd), dstBegin);
    dstY += len / rowBytes;
  }
  return true;
}

// ------------------------------------------------------------------ 内容自证检测
//
// 判据不用「块边界处是否断裂」，用**全图纵向不连续总量**：
//   设原图 O 被切成 num 块倒序存成 S。S 里「相邻两行」的集合 = O 里除 num-1 对之外全部相邻行
//   + num-1 对「跨整块」的行。⇒ Total(S) - Total(O) = Σ (大跳变 - 小相邻) > 0 几乎必然成立；
//   反过来对正常图做重排只会让总量变大。⇒ 同一指标既当检测又当自校验，无需任何绝对阈值。
//   （边界占比法在「真实图恰好每块边界都是硬边」时会误报，且无法自证，故弃用。）
// 采样：每行 12 列 × 3 通道取均值，1080 行 ≈ 3.9 万次运算，相对解码可忽略。

/** 采样列数（12 列足够分辨，又对单列噪声不敏感）。 */
const SAMPLE_COLS: number = 12;

/** 相邻两行在采样列上的平均绝对差（RGB 三通道）。 */
function rowDiff(v: Uint8Array, w: number, rowBytes: number, y0: number, y1: number): number {
  const p0: number = y0 * rowBytes;
  const p1: number = y1 * rowBytes;
  let sum: number = 0;
  for (let c = 0; c < SAMPLE_COLS; c++) {
    const x: number = Math.floor((w * (c + 0.5)) / SAMPLE_COLS);
    const o: number = x * 4;
    for (let ch = 0; ch < 3; ch++) {
      const a: number = v[p0 + o + ch];
      const b: number = v[p1 + o + ch];
      sum += a > b ? a - b : b - a;
    }
  }
  return sum / (SAMPLE_COLS * 3);
}

/** 全图纵向不连续总量（越小 = 上下衔接越自然）。 */
export function totalRowDiff(v: Uint8Array, w: number, h: number, rowBytes: number): number {
  if (h < 2 || w < SAMPLE_COLS * 2) {
    return 0;
  }
  let t: number = 0;
  for (let y = 1; y < h; y++) {
    t += rowDiff(v, w, rowBytes, y - 1, y);
  }
  return t;
}

/**
 * 是否保留重排结果。
 * ★ s129 判据修订(真机裁决环证据 2026-12-24):旧判据「严格下降 + 0.5% 相对地板」漏报了
 *   低增益真混淆页(环里 1220363/00008:gain 0.46% < 0.5% ⇒ 被地板拒 ⇒ 屏幕上仍是花屏 =
 *   用户报的「部分 jm 反混淆错误」头号嫌疑)。而符号论证表明地板只制造漏报、从不挡正常图:
 *   倒序重排保留全部条内邻接、只替换跨条接缝;正常页的跨条邻接是自然延续(小跳变),
 *   换上去的是非邻接内容(大跳变)⇒ Total(重排) > Total(原图) 恒成立 ⇒ 正常图永远过不了
 *   「下降」这道门,地板挡的只会是增益偏小的真混淆页。
 * ★ 新判据 = 严格下降 + 绝对退化闸:before <= 100(纯黑/纯白/均匀纹理页,重排与否肉眼无别)
 *   直接不动;其余任何正增益都接受。
 * ★ 残留风险(如实记):严格下降也会接受「正常页意外负增益 <=0.5%」——该风险旧判据对
 *   >0.5% 的意外负增益本就存在,现扩到 <=0.5% 一档;意外负增益意味着原图条边界跳变与
 *   重排后接缝跳变近乎抵消,内容结构条对称性强,重排观感变化小。真机若再报花屏,环里
 *   的 b/a 值可直接判读是哪一类。
 */
export function keepRearranged(totalBefore: number, totalAfter: number): boolean {
  if (totalBefore <= 100) {
    return false;
  }
  return totalAfter < totalBefore;
}

/**
 * 像素缓冲是否全零（等距抽样 4096 个字节）。**只做「绝不能把全零写回 PixelMap」这一件事**：
 * 全零写回 = 整页涂黑，而一张真黑页与一次失败的读像素在屏上无法区分，只能靠这条日志分辨。
 * 抽样而非全扫：判定对象是「整幅都没读进来」，任何一段非零就足以否证。
 */
function allZero(v: Uint8Array): boolean {
  const n: number = v.length;
  if (n === 0) {
    return true;
  }
  const step: number = Math.max(1, Math.floor(n / 4096));
  for (let i = 0; i < n; i += step) {
    if (v[i] !== 0) {
      return false;
    }
  }
  return true;
}

/**
 * 就地反混淆。intent：
 *   'force'  无条件重排（uuid 白名单 / isJm=true / 用户手动强开）
 *   'detect' 由内容自证决定，不通过就不动
 *   其它     直接返回 ''（调用方已判过，这里再兜一层）
 * 返回状态串（写日志/诊断，别只回 bool —— 真机排障要知道为什么没动）：
 *   '' | 'forced' | 'detected' | 'not-scrambled'
 * 任何异常都吞掉返回 ''（调用方继续显示原图 = 最多花屏，不崩）。
 */
export async function deobfuscatePixelMap(
  pm: image.PixelMap,
  chapterIdStr: string,
  url: string,
  intent: string
): Promise<string> {
  if (intent !== 'force' && intent !== 'detect') {
    return '';
  }
  try {
    const epsId: number = parseInt(chapterIdStr, 10);
    if (!isFinite(epsId)) {
      return '';
    }
    const pic: string = pictureNameOf(url);
    const num: number = segmentationNum(epsId, pic);
    const tag: string = chapterIdStr + '/' + pic.slice(Math.max(0, pic.length - 12));
    if (num <= 1) {
      recordVerdict(tag + ' - - - => skip-num<=1');
      return '';
    }
    const info: image.ImageInfo = pm.getImageInfoSync();
    const w: number = info.size.width;
    const h: number = info.size.height;
    if (w <= 0 || h <= 0) {
      return '';
    }
    const rowBytes: number = w * 4;
    const totalBytes: number = pm.getPixelBytesNumber();
    // stride 假设：RGBA_8888 无行填充。不等就不动（上游 RgbImage 一定无填充，PixelMap 不保证）。
    if (totalBytes !== rowBytes * h) {
      Logger.w('反混淆跳过：stride 非 w*4（bytes=' + totalBytes + ' w=' + w + ' h=' + h + '）');
      recordVerdict(tag + ' ' + intent + ' n=' + num + ' - - => skip-stride');
      return '';
    }
    const src: ArrayBuffer = new ArrayBuffer(totalBytes);
    await pm.readPixelsToBuffer(src);
    const sv: Uint8Array = new Uint8Array(src);
    // s14 第 5 条闸门：readPixelsToBuffer 递进未填充的缓冲时不会抛错（异步返回 undefined），
    // 而 force 档是**无条件写回**的 —— 一旦读出来是全零，写回就等于把这一页涂成全黑。真机回传那张
    // 「两图之间一大片纯黑」的截图，黑区宽高比 = 1252/1858 = 0.674（正常竖页比例），行高确实按真实
    // 图比算出来了 ⇒ 黑不是布局间隙，是**一张纯黑图**。detect 档天然安全（全零 ⇒ totalRowDiff=0 ⇒
    // keepRearranged 直接否），只有 force 档会把全零写回去，所以这里两档一律先自证再动手。
    if (allZero(sv)) {
      Logger.w('反混淆跳过：像素读回全零（不写回，避免造出纯黑页）');
      recordVerdict(tag + ' ' + intent + ' n=' + num + ' - - => skip-zero');
      return '';
    }

    let before: number = totalRowDiff(sv, w, h, rowBytes);

    const dst: ArrayBuffer = new ArrayBuffer(totalBytes);
    const dv: Uint8Array = new Uint8Array(dst);
    if (!rearrangeBlocks(sv, dv, h, num, rowBytes)) {
      Logger.w('反混淆跳过：块越界');
      recordVerdict(tag + ' ' + intent + ' n=' + num + ' - - => skip-bounds');
      return '';
    }
    const after: number = totalRowDiff(dv, w, h, rowBytes);

    const ba: string = ' n=' + num + ' b=' + before.toFixed(1) + ' a=' + after.toFixed(1);
    if (intent === 'detect') {
      if (!keepRearranged(before, after)) {
        recordVerdict(tag + ' ' + intent + ba + ' => not-scrambled');
        return 'not-scrambled';
      }
      await pm.writeBufferToPixels(dst);
      recordVerdict(tag + ' ' + intent + ba + ' => detected');
      return 'detected';
    }
    // scan-fix(真机反馈 2026-12-24「部分 jm 反混淆错误」):force 档原先无条件写回 —— 若该插件的图
    // 用的不是「水平分块倒序」这套混淆(不同分块方案/未混淆/竖向分块),倒序重排只会把正常图
    // 重排成花屏。加自证否决:重排后纵向不连续总量显著上升(>5%)说明本图根本不是该方案混淆的
    // 产物(对称性:真混淆图重排必下降,见 keepRearranged 注释),此时写回=造花屏,弃。
    // 真混淆图走 force 必是下降或持平(均匀页重排与否肉眼无别),不受否决影响。
    if (after > before * 1.05) {
      recordVerdict(tag + ' ' + intent + ba + ' => vetoed（重排变差,疑非倒序分块方案,不写回）');
      return '';
    }
    await pm.writeBufferToPixels(dst);
    recordVerdict(tag + ' ' + intent + ba + ' => forced');
    return 'forced';
  } catch (err) {
    const be = err as BusinessError;
    Logger.w('反混淆失败 code=' + be.code + ' message=' + be.message);
    recordVerdict(chapterIdStr + ' - - - => skip-err:' + String(be.message ?? '').slice(0, 40));
    return '';
  }
}
