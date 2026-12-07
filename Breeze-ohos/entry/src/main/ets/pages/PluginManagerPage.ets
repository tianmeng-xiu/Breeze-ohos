/**
 * 职责：插件管理路由页（二级页，S4 最小闭环）—— 公共顶栏 + PluginManagerView。
 * 依赖：view/common/BreezeTopBar、view/plugins/PluginManagerView。
 * 入口：pages/Index 底栏「更多」→ MinePage「插件管理」→ router.pushUrl('pages/PluginManagerPage')。
 */
import { router } from '@kit.ArkUI';
import { BreezeTopBar } from '../view/common/BreezeTopBar';
import { Theme } from '../view/common/Theme';
import { PluginManagerView } from '../view/plugins/PluginManagerView';
// re-ui 二轮（缺陷④）：页级转场要用 Anim.pageHero / Anim.curveEaseOut（口径同 pages/DetailPage.ets）。
import { Anim } from '../view/common/Anim';

@Entry
@Component
struct PluginManagerPage {
  @StorageProp('isDark') isDark: boolean = false;

  /**
   * re-ui 二轮（缺陷④：动画覆盖要成面）：补齐页级转场，与 pages/Index.ets（书架宿主）、
   * pages/DetailPage.ets、pages/ReaderPage.ets 已有那档**同 duration 同 curve 同构造**的交叉淡入淡出。
   * 此前本页吃 router 默认推拉，而详情页那侧是 360 ms 淡入淡出 ⇒ 两套方向感叠在一起就是「不统一」
   * （同 pages/Index.ets 那条裁定：两页四写点全同，方向感只交给封面共享元素）。
   */
  pageTransition() {
    PageTransitionEnter({ duration: Anim.pageHero, curve: Anim.curveEaseOut() })
      .opacity(0);
    PageTransitionExit({ duration: Anim.pageHero, curve: Anim.curveEaseOut() })
      .opacity(0);
  }

  build() {
    Column() {
      BreezeTopBar({
        title: '插件管理',
        showBack: true,
        // 新七条第 7 条（lead 裁定 11-12 17:00）：全站路由页统一打开 flatBackground —— 顶栏实底档与本页根容器
        // 同吃 Theme.background，消除「顶栏一块色、页面一块色」的两块皮。开关默认 false，一级页不受影响。
        flatBackground: true,
        onBack: (): void => {
          router.back();
        }
      })
      PluginManagerView()
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Theme.background(this.isDark))
  }
}
