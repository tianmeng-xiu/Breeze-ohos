/**
 * 职责：把「跟随系统语言」这个抽象档位算成引擎真正认识的实档。纯函数，无状态、无 IO。
 *      为什么单独一个文件而塞进 util/UserSettings 或 util/TextConvert：
 *      ① UserSettings 是偏好读写层，头注释立着一条「刻意不 import TextConvert，依赖方向
 *         只能单向 TextConvert → UserSettings」；这里再往里塞 i18n 判定，等于把系统 Kit 的
 *         依赖压进读写层，以后想挪档名就得连 i18n 一起搬。
 *      ② TextConvert 只认 off / simplified / traditional 三档（词典按方向装、cvt 按 currentMode
 *         选表，见 util/TextConvert 的 setMode 与 cvt）。'auto' 必须在**进引擎之前**被解掉，
 *         否则要么引擎多出一档无意义分支，要么 mode 字段再也对不上词典方向。
 *      ③ 语言判定的口径（哪些 region 算简、哪些算繁、第三者语言怎么办）是一处需要被三边
 *         共用的规则：冷启动预热（pages/Index）、设置页摘要与切档（pages/SettingPage）都要读它，
 *         写在页面里必然漂成两套。
 *      ⚠ 这条依赖不许反向：本文件不 import UserSettings，入参是已读好的档位串 ——
 *      UserSettings 里那条「依赖方向单向」的约定不得被绕过。
 * 依据系统 Kit：@kit.LocalizationKit (i18n)。
 * 口径来源：Breeze-ohos/docs/PLUGIN_PORT.md §106（功能轮：简繁转换加自动档）。
 */
import { i18n } from '@kit.LocalizationKit';
import { Logger } from './Logger';

/** 自动档的存库值。刻意**不进** ChineseConvertMode（那个类的取值域与上游 global_setting.dart 的 enum 成员名逐字对齐、且被词典方向读），auto 只是**我方存档侧**的一个档位。 */
export const CONVERT_AUTO: string = 'auto';

/**
 * 解档结果。具名类而不是元组/对象字面量：ArkTS 严格模式 10605038 不许裸字面量当结构体用。
 * 必须把「依据」带出来：自动档是**推断**出来的，界面上要能说清它凭什么这么转，
 * 否则用户看到的是「我什么都没选，字却变了」。
 */
export class ConvertResolve {
  /** 进 TextConvert.setMode 的实档：off / simplified / traditional */
  mode: string = 'off';
  /** 是否走了自动判定（假 = 存档本身就是实档，直接透传） */
  auto: boolean = false;
  /** 自动判定读到的系统语言原值（如 'zh-Hans-CN' / 'en-US'）；非自动档时为空串 */
  lang: string = '';
  /** 人话依据，直接上屏（如「系统语言为简体中文，转为简体中文」） */
  reason: string = '';
}

/** 语言码 → 是否中文（取 '-'/'_' 之前的主语言子标签，zh）。i18n 给的是 BCP-47 形态，可能带文字段也可能不带。 */
function isChinese(lang: string): boolean {
  const lower: string = lang.toLowerCase();
  return lower === 'zh' || lower.indexOf('zh-') === 0;
}

/**
 * 主语言 + 区域两个字段判简繁。区域缺失或不认识时退一步看文字段（Hans / Hant）；
 * 再判不出就算「第三者语言」⇒ 关。
 * ⚠ 为什么必须带文字段这条腿：`i18n.System.getSystemLanguage()` 在部分设备/部分版本上返回的
 * 形态带文字码而不带国家码（zh-Hant / zh-Hans 两形态都在 SDK 注释里出现过），只按国家码判
 * 会把「繁体但没给区域」误判成关，而这正是最需要转的一档。
 */
function judgeZh(lower: string): string {
  // 国家/地区段：取最后一段且长度为 2 的字母串
  const dash: number = lower.lastIndexOf('-');
  const region: string = dash > 0 ? lower.substring(dash + 1) : '';
  if (region === 'tw' || region === 'hk' || region === 'mo') {
    return 'traditional';
  }
  if (region === 'cn' || region === 'sg' || region === 'my') {
    return 'simplified';
  }
  // 区域不认识或缺失 ⇒ 看文字段
  if (lower.indexOf('hant') >= 0 || lower.indexOf('hk') >= 0
    || lower.indexOf('tw') >= 0 || lower.indexOf('mo') >= 0) {
    return 'traditional';
  }
  if (lower.indexOf('hans') >= 0 || lower.indexOf('cn') >= 0) {
    return 'simplified';
  }
  // 只给了 zh（zh / zh-Hans 都没区分出来）⇒ 按大陆用户多数派走简体，与系统未设区域时的直觉一致
  return 'simplified';
}

/**
 * 读系统语言。用 i18n.System（顶层 i18n.getSystemLanguage 自 API 9 起废弃）；
 * 取不到就返回空串 ⇒ 判定按「第三者语言」走关闭，宁可不转也不乱转。
 */
function systemLang(): string {
  try {
    return i18n.System.getSystemLanguage();
  } catch (err) {
    Logger.w('读系统语言失败，自动档按关闭处理：' + ((err as Error).message ?? String(err)));
    return '';
  }
}

/** 读一次系统语言并算出实档（存档本身就是实档时原样透传，不白读一次 i18n）。 */
export function resolveConvert(saved: string): ConvertResolve {
  const r: ConvertResolve = new ConvertResolve();
  if (saved !== CONVERT_AUTO) {
    r.mode = saved;
    return r;
  }
  const lang: string = systemLang();
  r.auto = true;
  r.lang = lang;
  const lower: string = lang.toLowerCase();
  if (lang.length === 0 || !isChinese(lang)) {
    r.mode = 'off';
    r.reason = lang.length === 0
      ? '读不到系统语言，自动不转换'
      : ('系统语言不是中文（' + lang + '），自动关闭');
    return r;
  }
  const mode: string = judgeZh(lower);
  r.mode = mode;
  // 依据里不再尾随原始 BCP-47 形态（zh-Hans / zh-Hant）：它技术上没错（Hans = Han + 简体中文，
  // zh-CN 是「中文(中国)」这个地区标签、不是文字标签），但那是**机器码**——大陆用户对简体中文
  // 的常识缩写是 zh-CN，界面这里显示 zh-Hans 反而像「缩写写错了」，且把系统语言机器码搬上人话界面本就多余。
  // 判定依据（真机 lang 原值）仍留在 ConvertResolve.lang 字段，要取错就去诊断报告看，不上设置页。
  r.reason = mode === 'simplified' ? '系统语言为简体中文，转为简体中文' : '系统语言为繁体中文，转为繁体中文';
  return r;
}
