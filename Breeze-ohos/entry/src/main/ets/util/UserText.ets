/**
 * 职责：把「机器说的话」洗成「人看的话」—— 面向用户文案的最后一道清洗。
 * 背景（s124 需求 3，用户 m00271「不要显示 {} 的技术信息，只需要显示面向用户的信息」）：
 *  插件经 flutter.showToast 送上屏的文本由宿主**原样转发**（util/BreezeHost.ets:254-294 只做了
 *  形态 A/B 拆解与 '[ERROR] ' 前缀），插件侧写法一旦不规矩，屏上就是 `{"message":"...","level":"success"}`
 *  这类 JSON 字面量；能力动作（pages/PluginSettingsPage.ets:1320 取 data.message）与用户信息
 *  （data/source/PluginSettings.ets:209 valueToString 对 object/array 走 JSON.stringify）同理。
 *  插件包是第三方产物，宿主改不了 ⇒ 清洗只能做在宿主上屏的最后一站。
 * 口径：
 *  - 剥壳不撒谎：能认出「这是一坨 JSON 对象」就先解析取 message/title/text/msg/content，取不到
 *    才做结构清洗（删 {} [] 与 "key": 式键名片段），洗到空 ⇒ 交回调用方的兜底句，绝不把空串上屏。
 *  - 只删技术残渣，不改写人话：不含结构残渣的中文句子原样返回（本 util 不是文案改写器）。
 *  - 技术残渣的判据与 util/ErrText.ets 的 looksTechnical 同源精神（花括号/键值对/URL/代码位），
 *    但这里是**洗**不是**换**：ErrText 是「太技术就换成兜底句」，这里是「把技术部分剪掉留人话」。
 *  - 上限 SCREEN_MAX：toast 一屏放不下长文，截断后原始串由调用方进日志（Logger.w）。
 */

/** 上屏文本长度上限：toast 单行约 20 字，三行封顶；超长说明这本来就不该上屏。 */
const SCREEN_MAX: number = 60;
/** 一次清洗最多剥几层 JSON 壳（防恶意嵌套把循环喂饱）。 */
const MAX_UNWRAP: number = 3;
/** 优先当「要给人看的那句」取的键，按规范程度排序。 */
const TEXT_KEYS: string[] = ['message', 'msg', 'text', 'content', 'title', 'tip', 'toast', 'notice', 'info'];
/** 明确不是文案的键：整包登录态/进度这类对象的值一律不看。 */
const NOISE_KEYS: string[] = ['level', 'duration', 'seconds', 'code', 'status', 'ok', 'success',
  'timestamp', 'time', 'id', 'uid', 'token', 'cookie', 'cookies', 'headers', 'data'];

/** 单个结构残渣（整串就是它）直接判空。 */
const EMPTY_STRUCT_RE: RegExp = new RegExp('^[\\s\\[\\]{}]*$');
/** 键值对形态的残渣："key": value / 'key': value / key=value。 */
const PAIR_RES_RE: RegExp = new RegExp('"?[A-Za-z_$][A-Za-z0-9_$]*"?\\s*[:=]\\s*(?:"[^"]*"|\'[^\']*\'|[^,;\\]\\}\\s]*)', 'g');
/** 剥完键值对后剩下的裸键名：'level': 或 level=。 */
const BARE_KEY_RES_RE: RegExp = new RegExp('"?[A-Za-z_$][A-Za-z0-9_$]*"?\\s*[:=]', 'g');
/** 残破的 JSON 前缀尾巴：{"message": 或 {message:。 */
const JSON_HEAD_RE: RegExp = new RegExp('^\\s*\\{?\'?[A-Za-z_]+\'?:?\\s*:?\\s*\\{?');
/** 裸协议 / 代码位：这些出现就说明该进日志不该上屏。 */
const RAW_TECH_RES: RegExp[] = [
  new RegExp('https?://'),
  new RegExp('\\bsys\\.symbol\\b'),
  new RegExp('\\b[A-Za-z_$][A-Za-z0-9_$.]*\\([^)]*\\)'),
  new RegExp('\\b[A-Za-z0-9_-]+\\.(ets|ts|js|cjs|json|dart)\\b'),
  new RegExp('\\b(at|Error:|Exception|stack)\\b'),
  new RegExp('[\\\\/](data|storage|vendor|usr|home|Project)[\\\\/]')
];

/** 串里是否还留着结构残渣（花括号、方括号、裸键值对）。 */
function hasDebris(raw: string): boolean {
  for (let i: number = 0; i < raw.length; i++) {
    const c: number = raw.charCodeAt(i);
    // 123 { / 125 } / 91 [ / 93 ]
    if (c === 123 || c === 125 || c === 91 || c === 93) {
      return true;
    }
  }
  const pair: RegExp = new RegExp('"?[A-Za-z_$][A-Za-z0-9_$]*"?\\s*[:=]');
  return pair.test(raw);
}

/** 是否明显「整包是一个 JSON 对象」：首尾花括号，或 `{"key":` 打头。 */
function looksLikeJsonObject(raw: string): boolean {
  const t: string = raw.trim();
  if (t.length >= 2 && t.charAt(0) === '{' && t.charAt(t.length - 1) === '}') {
    return true;
  }
  return JSON_HEAD_RE.test(t);
}

/** 递归摘出对象里第一句能给人看的话；找不到回空串。 */
function firstText(value: ESObject, depth: number): string {
  if (depth > MAX_UNWRAP) {
    return '';
  }
  if (typeof value === 'string') {
    return value as string;
  }
  if (typeof value === 'number' || typeof value === 'boolean') {
    return String(value);
  }
  if (value === null || value === undefined || typeof value !== 'object') {
    return '';
  }
  if (Array.isArray(value)) {
    const arr: ESObject[] = value as ESObject[];
    for (let i: number = 0; i < arr.length; i++) {
      const one: string = firstText(arr[i], depth + 1);
      if (one.length > 0) {
        return one;
      }
    }
    return '';
  }
  const obj: ESObject = value;
  for (let i: number = 0; i < TEXT_KEYS.length; i++) {
    const v: ESObject = obj[TEXT_KEYS[i]];
    if (v === undefined || v === null) {
      continue;
    }
    if (typeof v === 'string' || typeof v === 'number' || typeof v === 'boolean') {
      const s: string = String(v).trim();
      if (s.length > 0) {
        return s;
      }
    }
  }
  const keys: string[] = Object.keys(obj);
  for (let i: number = 0; i < keys.length; i++) {
    const k: string = keys[i].toLowerCase();
    if (NOISE_KEYS.indexOf(k) >= 0) {
      continue;
    }
    const one: string = firstText(obj[keys[i]], depth + 1);
    if (one.length > 0) {
      return one;
    }
  }
  return '';
}

/** 收行内空白，并去掉首尾多余的标点残渣。 */
function tidy(raw: string): string {
  let s: string = raw.replace(/\s+/g, ' ').trim();
  s = s.replace(new RegExp('^[,;:.\\s]+'), '').trim();
  s = s.replace(new RegExp('[,;\\s]+$'), '').trim();
  return s;
}

/** 最后一道：截断 + 裸技术串判空。 */
function finish(raw: string, fallback: string): string {
  let s: string = tidy(raw);
  if (s.length === 0) {
    return fallback;
  }
  if (EMPTY_STRUCT_RE.test(s)) {
    return fallback;
  }
  for (let i: number = 0; i < RAW_TECH_RES.length; i++) {
    if (RAW_TECH_RES[i].test(s)) {
      return fallback;
    }
  }
  if (s.length > SCREEN_MAX) {
    s = s.substring(0, SCREEN_MAX) + '…';
  }
  return s;
}

/**
 * 清洗一句要上屏的文本（toast / 提示 / 行尾值通用）。
 * @param raw 插件或运行时给的原文（可能是 JSON 字面量、键值对、带引号字面量）
 * @param fallback 洗空了上什么（必须非空；空 ⇒ 本函数回一句通用兜底，绝不回空串）
 */
export function toUserText(raw: string, fallback: string): string {
  const fb: string = fallback.length > 0 ? fallback : '操作已完成';
  if (raw === undefined || raw === null) {
    return fb;
  }
  let s: string = raw;
  // 1) 整包 JSON：能解析就摘出该给人看的那句；解不了（残破 JSON）不抛，直接落结构清洗
  for (let round: number = 0; round < MAX_UNWRAP && looksLikeJsonObject(s); round++) {
    let parsed: ESObject = null;
    try {
      parsed = JSON.parse(s) as ESObject;
    } catch (err) {
      parsed = null;
    }
    if (parsed === null) {
      break;
    }
    const got: string = tidy(firstText(parsed, 0));
    if (got.length === 0) {
      break;
    }
    s = got;
    // 摘出来的还可能被再包一层壳，下一轮继续看
  }
  // 2) 剥成对引号字面量（"\"禁漫自动签到成功!\"" 这类，同 util/DisplayValue.ets 的口径）
  for (let round: number = 0; round < MAX_UNWRAP; round++) {
    if (s.length >= 2 && ((s.charAt(0) === '"' && s.charAt(s.length - 1) === '"')
      || (s.charAt(0) === "'" && s.charAt(s.length - 1) === "'"))) {
      s = s.substring(1, s.length - 1);
      continue;
    }
    break;
  }
  // 3) 仍留结构残渣 ⇒ 剪掉键名与括号，只留能读的部分
  if (hasDebris(s)) {
    s = s.replace(PAIR_RES_RE, ' ');
    s = s.replace(BARE_KEY_RES_RE, ' ');
    s = s.replace(/[{}\[\]]/g, ' ');
  }
  return finish(s, fb);
}

/**
 * 清洗一个任意类型的值（用户信息行 / 能力动作 message 这类拿到 ESObject 的场合）。
 * 对象与数组走 firstText 摘句子 —— 替代 data/source/PluginSettings.ets:209 valueToString
 * 那条 JSON.stringify 上屏的路。
 */
export function valueToUserText(value: ESObject, fallback: string): string {
  const fb: string = fallback.length > 0 ? fallback : '未设置';
  if (value === undefined || value === null) {
    return fb;
  }
  if (typeof value === 'string') {
    return toUserText(value, fb);
  }
  if (typeof value === 'number' || typeof value === 'boolean') {
    return String(value);
  }
  const got: string = tidy(firstText(value, 0));
  if (got.length === 0) {
    return fb;
  }
  return toUserText(got, fb);
}
