/**
 * 职责：动效基线 —— 动效时长/曲线 Token 的唯一来源 + 统一动效入口 Anim.to()。
 * 依赖：@kit.ArkUI curves（springMotion / cubicBezierCurve 已由 spike SPIKE-04/06 实证可编译）。
 * 规范：
 *  - Anim.disabled 恒 false：settings.ANIMATOR_DURATION_SCALE 自 API21 废弃、API26 d.ts 已不导出，
 *    全 SDK 无 reduce-motion 替代 API（spike SPIKE-09b 实证），要关动效走应用内偏好开关（本期不做）。
 *  - Anim.to() 内部走 UIContext.animateTo（禁全局 animateTo，§3）。UIContext 需在组件树里绑定：
 *    BreezeBottomTab.aboutToAppear 里 Anim.bind(this.getUIContext())（Index 禁段不动，故不在那里绑）。
 *    未绑定 / disabled / dur<=0 时直接执行 op（不动画），行为退化为改造前。
 */
import { curves } from '@kit.ArkUI';

/** §3 动效 Token */
export class Anim {
  // ---------------- 时长（ms） ----------------
  // scan-fix(动画 P0 轮): 令牌对齐官方档位 {100,150,200,300,350}(dsh 鸿蒙开发台
  // tokens.json motion 档 / R017 口径)。改值不改名 = 调用点零感知;旧值
  // 180/220/260/280/360 全不在档(R017 会一直报)。
  /** 页签切换(spring)——名义值;弹簧曲线不吃 duration(swiper.d.ts:1539 同理) */
  static readonly tabSwitch: number = 300;
  /** SymbolGlyph 弹跳动效 */
  static readonly iconBounce: number = 200;
  /** 顶栏收起 / 展开 */
  static readonly barCollapse: number = 300;
  /** 内容进场(透明度 + 上移 12vp) */
  static readonly contentIn: number = 200;
  /** 顶栏标题淡切 */
  static readonly topBarFade: number = 200;

  // ---------------- 第 6 条 / 第 7 条：跨页转场统一档（s31） ----------------
  /**
   * 页级转场 + 封面共享元素的**统一时长**。第 6 条用户要「适当放缓」，而这三处原先各吃
   * Anim.contentIn（220）：书架封面、详情页头图、详情页页级推拉 —— 三处同值但各自手抄，
   * 一改就漏 ⇒ 收敛成这一枚 Token，两页四写点共读（书架 CoverCell、DetailCover 头图、
   * DetailPage.pageTransition、ReaderPage.pageTransition）。
   * 取 350(scan-fix 动画 P0 轮:360→350 = 官方 rangeFullscreen 档,R017;观感差 10ms 不可觉)
   * = 淡入淡出 + 封面跨越两级页面（104×139 → 整屏卡片）的位移量需要比列表进场更长的
   * 落地时间；再长（400+）在返回连点上会拖手感的下限由真机复验决定。
   */
  static readonly pageHero: number = 350;
  /** 封面浮层的退场时长（浮层淡出、阅读页显影；不属于第 6 条要求的对称段，故单独一档且更短）。 */
  static readonly heroFadeOut: number = 200;
  /**
   * s32 第 1 条：共享元素飞行段的**层序**。SDK sharedTransitionOptions 的 zIndex 默认 0
   * （common.d.ts:3797），而飞行途中目标页已经铺好**不透明**根底（书架根容器有实底背景），
   * 层序为 0 时那枚正在飞的封面会被压在目标页底下 ⇒ 用户看到的是「进入有飞、返回只剩淡出」
   * = 本轮第 1 条「从详情页退出到书架动画仍不统一」的头号成因。三处同给同一个大值，
   * 让封面全程在最上层飞（NOTE common.d.ts:3715-3721：Exchange 只插值位置与尺寸，
   * 内容在动画结束时 snap 成目标页的值 ⇒ 提到高层不会带出内容错位）。
   */
  static readonly heroZ: number = 1000;
  /**
   * s32 第 2 条：退场「补一拍」的时长（ms）。共享元素要求两端节点在转场开始时**都已存在**，
   * 而退出时封面浮层早已被摘掉；重新挂回浮层后必须让它先走完一次布局，router.back() 才
   * 能在「浮层已在树上」的状态下起转场，否则退场仍是半截动画。一拍 = 32 ms（两帧），
   * 肉眼不可见，但足够把节点建出来。（R017 豁免：机制常数，非交互时长档）
   */
  static readonly heroExitBeat: number = 32;
  /**
   * 定时器安全垫：动画名义结束到收尾动作之间留的余量（掉帧 + 调度抖动）。
   * ★ 浮层的清理**只由定时器驱动**，不挂 onTransitionEnd（共享元素的 End 属组件级、跨页时不可靠），
   *   所以余量必须给足，宁多勿少 —— 早一步摘浮层 = 封面在半空被抹掉。（R017 豁免：机制常数，定时器安全垫，非交互时长档）
   */
  static readonly heroSlack: number = 90;

  // ---------------- 官方动效档位别名（dsh tokens.json motion 档,R017 口径） ----------------
  /** 语义别名：新代码直接用,不再手抄数值(现有令牌已按此对齐) */
  static readonly D_SIMPLE: number = 100;
  static readonly D_RANGE_SMALL: number = 150;
  static readonly D_RANGE_LOCAL: number = 200;
  static readonly D_COMPLEX: number = 300;
  static readonly D_RANGE_FULLSCREEN: number = 350;

  // ---------------- 曲线 ----------------
  /** 页签切换曲线：springMotion(response=0.34, damping=0.85)（§3，与 spike 一致） */
  static curveTabSwitch(): curves.ICurve {
    return curves.springMotion(0.34, 0.85);
  }

  /** 顶栏收起/展开曲线：EaseInOut（cubicBezier 0.4,0,0.2,1） */
  static curveBarCollapse(): curves.ICurve {
    return curves.cubicBezierCurve(0.4, 0, 0.2, 1);
  }

  /** 内容进场 / 标题淡切曲线：EaseOut（cubicBezier 0.33,1,0.68,1） */
  static curveEaseOut(): curves.ICurve {
    return curves.cubicBezierCurve(0.33, 1, 0.68, 1);
  }

  // ---------------- re-ui 新增曲线 ----------------
  /**
   * 柔和弹簧（re-ui：卡片/托盘进场与按压回弹）。比 curveTabSwitch 更松（response 0.42 /
   * damping 0.72）⇒ 有轻微过冲，用于"东西落位"的观感；页签仍用更紧的那档，避免连点发飘。
   */
  static curveSoftSpring(): curves.ICurve {
    return curves.springMotion(0.42, 0.72);
  }

  /** 快出曲线（re-ui：顶栏实底/透明切换、折叠展开）：cubicBezier(0.2,0,0,1) */
  static curveSnappy(): curves.ICurve {
    return curves.cubicBezierCurve(0.2, 0, 0, 1);
  }

  /** 减速曲线（re-ui：进场尾段，位移收得住）：cubicBezier(0.16,1,0.3,1) */
  static curveDecel(): curves.ICurve {
    return curves.cubicBezierCurve(0.16, 1, 0.3, 1);
  }

  // ---------------- re-ui 新增：错峰进场 ----------------
  /**
   * 错峰步长（ms）：列表项按序号乘这个值作 delay。上限见 Anim.staggerCap。
   * 取 26 = 一屏 12 项落在 ~300 ms 内，比整屏同帧进场柔和但不会让人觉得卡。（R017 豁免：机制常数）
   */
  static readonly staggerStep: number = 26;
  /** 错峰封顶项数：超过这一项不再累加 delay（长列表尾部不该等半秒才出现） */
  static readonly staggerCap: number = 12;

  /**
   * 列表项进场（透明度 + 上移 12vp + 按序号错峰 delay）。
   * ★ delay 只作用于**首次挂载**的进场；离场也用同一个 effect 时会带 delay，
   *   所以删除动画的场合（移出书架）交给调用方自己选不带 delay 的档位。
   */
  static staggerIn(index: number, dur?: number): TransitionEffect {
    const d: number = Math.max(0, index);
    const capped: number = d > Anim.staggerCap ? Anim.staggerCap : d;
    return TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 12 }))
      .animation({
        duration: dur ?? Anim.contentIn,
        curve: Anim.curveDecel(),
        delay: capped * Anim.staggerStep
      });
  }

  /** 不带 delay 的进场（用于会被反复增删的项，避免离场拖 delay） */
  static plainIn(dur?: number): TransitionEffect {
    return TransitionEffect.OPACITY
      .combine(TransitionEffect.translate({ y: 12 }))
      .animation({ duration: dur ?? Anim.contentIn, curve: Anim.curveDecel() });
  }

  // ---------------- 闸门与入口 ----------------
  /** 动效总闸：恒 false（见文件头说明 —— 系统缩放 API 已废弃不可读，无替代） */
  static readonly disabled: boolean = false;

  /** UIContext 绑定（组件 aboutToAppear 里调；未绑定时 to() 直接执行） */
  private static ctx: UIContext | null = null;

  static bind(ctx: UIContext): void {
    Anim.ctx = ctx;
  }

  /**
   * 统一动效入口：dur<=0 / disabled / 未绑定 UIContext ⇒ 直接执行 op（等价旧行为）。
   * curve 不传默认 EaseOut。
   */
  static to(op: () => void, dur: number, curve?: curves.ICurve): void {
    const c: UIContext | null = Anim.ctx;
    if (Anim.disabled || c === null || dur <= 0) {
      op();
      return;
    }
    c.animateTo({ duration: dur, curve: curve ?? Anim.curveEaseOut() }, () => {
      op();
    });
  }

  /**
   * re-ui 关键帧入口：走 UIContext.keyframeAnimateTo（@since 11，UIContext.d.ts:4926）。
   * 未绑定 UIContext / dur 全 0 ⇒ 逐帧直接执行各 keyframe 的 event（不动画），与 to() 同口径。
   * 用途：三态视图的托盘"落位一拍"（缩放 0.92 → 1.04 → 1），单靠 animateTo 的两段做不出来。
   */
  static keyframe(param: KeyframeAnimateParam, keyframes: KeyframeState[]): void {
    const c: UIContext | null = Anim.ctx;
    if (Anim.disabled || c === null) {
      for (let i = 0; i < keyframes.length; i++) {
        keyframes[i].event();
      }
      return;
    }
    c.keyframeAnimateTo(param, keyframes);
  }

  // ---------------- 顶栏滚动进度（C6-① → C5 消费） ----------------
  /** 斜坡高度：内容从 0 滚到 80vp，顶栏由全透明渐变到全实底（§7 A5） */
  static readonly topBarRampVp: number = 80;

  /**
   * 把滚动偏移折算成 0–1 进度写入 AppStorage 'topBarProgress'（AppKeys.topBarProgress）。
   * 各页滚动容器的 onDidScroll 直接调它，禁在页面里写斜坡常量。
   */
  static reportTopBar(offsetVp: number): void {
    let p: number = 0;
    if (offsetVp >= Anim.topBarRampVp) {
      p = 1;
    } else if (offsetVp > 0) {
      p = offsetVp / Anim.topBarRampVp;
    }
    // s125 性能 P08：值没变就不写。AppStorage.setOrCreate 无条件写 = 每帧一次属性级刷新
    // 通知，pages/Index.ets:231 那枚 @StorageProp('topBarProgress') 会跟着重算顶栏样式；
    // 而斜坡只有 80vp ⇒ 滚到顶之后 p 恒为 1，**继续滚的每一帧都在写同一个 1**（滚到底
    // 几百帧全是白写，手指一停还得再来一次）。六个页面都在调它（书架/发现/搜索/首页/
    // 更多/云收藏），所以这一处判等就是全应用的收益。
    // ★ 刻意用「实例字段记上次值」而不是回读 AppStorage.get：get 也是一次跨对象查询，
    //   判等就没意义了；字段与 AppStorage 的一致性靠「只有本方法写这个键」保证 ——
    //   唯一的另一个写点是 pages/Index.ets:1409（换页签归零），它走 resetTopBar 一起改。
    if (p === Anim.reportedTopBar) {
      return;
    }
    Anim.reportedTopBar = p;
    AppStorage.setOrCreate<number>('topBarProgress', p);
  }

  /** 上一次真正写进 AppStorage 的顶栏进度（P08 判等基准；初值 0 = 与 AppStorage 初始态一致）。 */
  private static reportedTopBar: number = 0;

  /**
   * 顶栏进度归零（换页签时调）。★ 必须走这里而不是页面里直接 setOrCreate：
   * 绕过它会让 reportedTopBar 与实际值脱节，之后从 0 滚起的第一个非零帧就会被判等吞掉，
   * 表现为「新页签顶栏不跟着变实底」。
   */
  static resetTopBar(): void {
    if (Anim.reportedTopBar === 0) {
      return;
    }
    Anim.reportedTopBar = 0;
    AppStorage.setOrCreate<number>('topBarProgress', 0);
  }
}
