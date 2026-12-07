/**
 * 职责：三态占位视图 —— LoadingView / EmptyView / ErrorView，各页面统一复用。
 * 依赖：Theme/Type/Gap/Rad（./Theme）、Anim（./Anim）、SurfaceMaterial（./Material）。
 * 对应 Flutter：lib/page/bookshelf/widgets/bookshelf_empty_view.dart、
 *              同目录 *_loading_view.dart 以及各页面的错误重试分支。
 * 约束：只做展示，不发请求；重试动作由调用方通过 onRetry 注入。
 *
 * ===== re-ui 重做（功能零损失口径） =====
 * 旧版三态是「一行文字 + 一个按钮」，全屏留白，深色档尤其显空。本版加的是**纯装饰层**：
 *  1. 圆形托盘（radialGradient 光晕 + 系统符号），三态各一枚，视觉上有了锚点；
 *  2. 托盘落位走 Anim.keyframe（keyframeAnimateTo，官方关键帧 API）：缩放 0.9 → 1.06 → 1，
 *     比单段 animateTo 的"直接出现"更像东西落到位；未绑 UIContext 时自动退化为直接赋值；
 *  3. 卡片磨砂只在**材质不可用**的分支上出现（materialReady() 为 false 时才给
 *     backgroundColor + backgroundBlurStyle）—— systemMaterial 与 backgroundColor、
 *     backgroundBlurStyle、border*、shadow 互斥（common.d.ts 声明原话，SDK 实测 @26.0.0），
 *     两支必须 if 二选一，绝不同时给值。
 * ★ 对外契约不变：三个组件的 @Prop 名与默认值、onRetry 签名全部保留，
 *   新增的 glyph/accent 都带默认值 ⇒ 十个调用点一行都不用改。
 */

import { Theme, Dim, Type, Gap, Rad } from './Theme';
import { Anim } from './Anim';
import { SurfaceMaterial } from './Material';

/**
 * 三态托盘 / 设置行图标的统一符号表：按 glyph **键名**取字面量 $r()。
 * ★ 为什么必须写成逐名 if：$r() 的参数必须是字面量，动态拼字符串（'sys.symbol.' + name）
 *   编译期解析不出来，出包直接失败。
 * ★ 每一个 symbol 名都在 openharmony/ets/build-tools/ets-loader/sysResource.js 里按
 *   标识符（name: 1258xxxxx 无引号形态）核实过存在；写错名字 = 10903329 Unknown resource name。
 *   已核实**不存在**因而绝不能写进来的：gear、photo、photos、eye_fill、doc_fill、sparkles、menu。
 * re-ui 起改为 export：view/mine/MinePage.ets 的设置行图标托盘复用同一张表，
 *   避免同一个 symbol 名在两个文件里各抄一份、其中一份写错才在出包时炸。
 */
export function stateGlyphRes(name: string): Resource {
  if (name === 'search') {
    return $r('sys.symbol.magnifyingglass');
  }
  if (name === 'cloud') {
    return $r('sys.symbol.cloud');
  }
  if (name === 'history') {
    return $r('sys.symbol.clock');
  }
  if (name === 'plugin') {
    return $r('sys.symbol.puzzle');
  }
  if (name === 'warn') {
    return $r('sys.symbol.exclamationmark_triangle');
  }
  // ---- re-ui 新增：更多页设置行图标（键名 → 符号名）----
  if (name === 'book') {
    return $r('sys.symbol.book');
  }
  if (name === 'picture') {
    return $r('sys.symbol.rectangle_portrait');
  }
  if (name === 'storage') {
    return $r('sys.symbol.externaldrive');
  }
  if (name === 'trash') {
    return $r('sys.symbol.trash');
  }
  if (name === 'settings') {
    return $r('sys.symbol.gearshape');
  }
  if (name === 'about') {
    return $r('sys.symbol.info_circle');
  }
  // 默认档：书架/通用空态
  return $r('sys.symbol.book_pages');
}

@Component
export struct LoadingView {
  @Prop text: string = '加载中…';
  @StorageProp('isDark') isDark: boolean = false;
  /** 托盘落位缩放（关键帧动画驱动；初值 0.9 = 未起动画时的静态观感） */
  @State private trayScale: number = 0.9;
  @State private trayOpacity: number = 0;

  /** 托盘落位一拍：官方关键帧动画（UIContext.keyframeAnimateTo） */
  private playTray(): void {
    const ks: KeyframeState[] = [
      {
        duration: 0,
        event: (): void => {
          this.trayOpacity = 1;
          this.trayScale = 0.9;
        }
      },
      {
        duration: 170,
        curve: Anim.curveDecel(),
        event: (): void => {
          this.trayScale = 1.06;
        }
      },
      {
        duration: 150,
        curve: Anim.curveSoftSpring(),
        event: (): void => {
          this.trayScale = 1;
        }
      }
    ];
    Anim.keyframe({ iterations: 1 }, ks);
  }

  build() {
    Column() {
      Stack() {
        // 光晕层：radialGradient（全仓旧版零使用），中心品牌蓝向外收到全透明
        Column()
          .width(116)
          .height(116)
          .borderRadius(Rad.pill)
          .radialGradient({
            center: ['50%', '50%'],
            radius: 58,
            colors: [[Theme.haloBrand(this.isDark), 0.0], [Theme.haloBrandOut(), 1.0]] as Array<[ResourceColor, number]>
          })
        LoadingProgress()
          .width(40)
          .height(40)
          .color(Theme.brandOf(this.isDark))
      }
      .width(88)
      .height(88)
      .scale({ x: this.trayScale, y: this.trayScale })
      .opacity(this.trayOpacity)

      Text(this.text)
        .fontSize(Type.bodyM)
        .fontColor(Theme.text2(this.isDark))
        .margin({ top: Gap.md })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .onAppear((): void => {
      this.playTray();
    })
  }
}

@Component
export struct EmptyView {
  @Prop text: string = '暂无内容';
  @Prop hint: string = '';
  /** 托盘符号键（search/cloud/history/plugin/warn，默认书架符号）；只影响图形，不影响行为 */
  @Prop glyph: string = 'book';
  @StorageProp('isDark') isDark: boolean = false;
  @State private trayScale: number = 0.92;
  @State private trayOpacity: number = 0;

  private playTray(): void {
    const ks: KeyframeState[] = [
      {
        duration: 0,
        event: (): void => {
          this.trayOpacity = 1;
          this.trayScale = 0.92;
        }
      },
      {
        duration: 180,
        curve: Anim.curveDecel(),
        event: (): void => {
          this.trayScale = 1.05;
        }
      },
      {
        duration: 170,
        curve: Anim.curveSoftSpring(),
        event: (): void => {
          this.trayScale = 1;
        }
      }
    ];
    Anim.keyframe({ iterations: 1 }, ks);
  }

  build() {
    Column() {
      Stack() {
        Column()
          .width(132)
          .height(132)
          .borderRadius(Rad.pill)
          .radialGradient({
            center: ['50%', '50%'],
            radius: 66,
            colors: [[Theme.haloBrand(this.isDark), 0.0], [Theme.haloBrandOut(), 1.0]] as Array<[ResourceColor, number]>
          })
        // 托盘本体：材质档给 systemMaterial，无材质档给等价底色 + 描边（互斥，两支分开）
        // ★ 互斥铁律：材质激活那一支**完全不给** backgroundColor / border*（官方原文
        //   "You are advised not to use this API together with the aforementioned APIs"，
        //   common.d.ts systemMaterial @26.0.0 的注释里点名的就是背景色、边框色、边框宽、阴影）
        //   ⇒ 用 if/else 分成两个节点，而不是同一节点上条件取值。
        if (SurfaceMaterial.hasMaterial()) {
          Stack() {
            SymbolGlyph(stateGlyphRes(this.glyph))
              .fontSize(Dim.iconTray)
              .fontColor([Theme.brandOf(this.isDark)])
          }
          .width(76)
          .height(76)
          .borderRadius(Rad.pill)
          .systemMaterial(SurfaceMaterial.cardMaterialLight(this.isDark))
        } else {
          Stack() {
            SymbolGlyph(stateGlyphRes(this.glyph))
              .fontSize(Dim.iconTray)
              .fontColor([Theme.brandOf(this.isDark)])
          }
          .width(76)
          .height(76)
          .borderRadius(Rad.pill)
          .backgroundColor(Theme.trayColor(this.isDark))
          .borderWidth(0.5)
          .borderColor(Theme.strokeCard(this.isDark))
        }
      }
      .scale({ x: this.trayScale, y: this.trayScale })
      .opacity(this.trayOpacity)

      Text(this.text)
        .fontSize(Type.subtitleM)
        .fontWeight(Type.subtitleMWeight)
        .fontColor(Theme.text2(this.isDark))
        .textAlign(TextAlign.Center)
        .margin({ top: Gap.lg })
      if (this.hint.length > 0) {
        Text(this.hint)
          .fontSize(Type.captionL)
          .fontColor(Theme.text3(this.isDark))
          .textAlign(TextAlign.Center)
          .margin({ top: Gap.sm })
          .padding({ left: 32, right: 32 })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .onAppear((): void => {
      this.playTray();
    })
  }
}

@Component
export struct ErrorView {
  @Prop msg: string = '加载失败，请稍后重试';
  @StorageProp('isDark') isDark: boolean = false;
  onRetry: () => void = () => {};
  @State private trayScale: number = 0.92;
  @State private trayOpacity: number = 0;

  private playTray(): void {
    const ks: KeyframeState[] = [
      {
        duration: 0,
        event: (): void => {
          this.trayOpacity = 1;
          this.trayScale = 0.92;
        }
      },
      {
        duration: 180,
        curve: Anim.curveDecel(),
        event: (): void => {
          this.trayScale = 1.05;
        }
      },
      {
        duration: 170,
        curve: Anim.curveSoftSpring(),
        event: (): void => {
          this.trayScale = 1;
        }
      }
    ];
    Anim.keyframe({ iterations: 1 }, ks);
  }

  build() {
    Column() {
      Stack() {
        Column()
          .width(128)
          .height(128)
          .borderRadius(Rad.pill)
          .radialGradient({
            center: ['50%', '50%'],
            radius: 64,
            colors: [[Theme.haloWarm(this.isDark), 0.0], [Theme.haloWarmOut(), 1.0]] as Array<[ResourceColor, number]>
          })
        // ★ 同上：材质与背景色/边框互斥 ⇒ if/else 两支节点
        if (SurfaceMaterial.hasMaterial()) {
          Stack() {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(Dim.iconTray)
              .fontColor([Theme.warning])
          }
          .width(72)
          .height(72)
          .borderRadius(Rad.pill)
          .systemMaterial(SurfaceMaterial.cardMaterialLight(this.isDark))
        } else {
          Stack() {
            SymbolGlyph($r('sys.symbol.exclamationmark_circle'))
              .fontSize(Dim.iconTray)
              .fontColor([Theme.warning])
          }
          .width(72)
          .height(72)
          .borderRadius(Rad.pill)
          .backgroundColor(Theme.chipBg(this.isDark))
          .borderWidth(0.5)
          .borderColor(Theme.strokeCard(this.isDark))
        }
      }
      .scale({ x: this.trayScale, y: this.trayScale })
      .opacity(this.trayOpacity)

      Text(this.msg)
        .fontSize(Type.bodyM)
        .fontColor(Theme.text2(this.isDark))
        .textAlign(TextAlign.Center)
        .padding({ left: 32, right: 32 })
        .margin({ top: Gap.lg })
        // s39 需求 1：这里原先没有任何行数上限，聚合出来的长报错会把整屏铺满、把「重试」
        // 按钮顶出可视区（用户截图那种形态）。四行 = 一句定死文案（最长 21 字）外加两三组
        // 原因绰绰有余，再多就是没用的重复，超出部分省略号收尾。
        .maxLines(4)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      Button('重试')
        .fontSize(Type.subtitleS)
        .fontWeight(Type.subtitleSWeight)
        .fontColor(Theme.white)
        .backgroundColor(Theme.brandOf(this.isDark))
        .height(44)
        .padding({ left: Gap.xl, right: Gap.xl })
        .borderRadius(Rad.circle)
        .margin({ top: Gap.xl })
        .clickEffect({ level: ClickEffectLevel.LIGHT })
        .onClick(() => {
          this.onRetry();
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .onAppear((): void => {
      this.playTray();
    })
  }
}
