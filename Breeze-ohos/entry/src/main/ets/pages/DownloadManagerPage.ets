/** 下载管理：展示应用私有下载目录与已保存的漫画包。 */
import { promptAction, router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BreezeTopBar } from '../view/common/BreezeTopBar';
import { ComicDownloadService } from '../data/download/ComicDownloadService';
import { Theme, Dim, Type, Gap, Rad } from '../view/common/Theme';
import { SectionTitle } from '../view/common/SettingsKit';

@Entry
@Component
struct DownloadManagerPage {
  @StorageProp('isDark') isDark: boolean = false;
  @StorageProp('downloadStatus') downloadStatus: string = '';
  @StorageProp('downloadTitle') downloadTitle: string = '';
  @StorageProp('downloadProgress') downloadProgress: number = 0;
  @StorageProp('publicDownloadRoot') publicDownloadRoot: string = '';
  @State root: string = '';
  @State packages: string[] = [];
  @State loading: boolean = true;
  @State error: string = '';
  @State missingRoot: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    this.error = '';
    this.missingRoot = false;
    try {
      let rootPath: string = this.publicDownloadRoot;
      if (rootPath.length === 0) {
        // 冷启动:AppStorage 为空。静默从 preferences 解析并复验目录可访问性
        // (resolveRootQuiet 命中即回写 AppStorage);仍取不到就展示「选择目录」入口,
        // 不再拿占位目录假装空列表(旧版「重启后下载记录消失」的根因)。
        rootPath = await ComicDownloadService.resolveRootQuiet();
        if (rootPath.length === 0) {
          this.missingRoot = true;
          this.root = '';
          this.packages = [];
          return;
        }
      }
      this.root = rootPath;
      // 目录读取失败不应把整个管理页变成错误页，按空目录展示即可。
      this.packages = fs.listFileSync(this.root);
    } catch (e) {
      this.packages = [];
      this.error = '';
    } finally {
      this.loading = false;
    }
  }

  private confirmDelete(name: string): void {
    AlertDialog.show({
      title: '删除下载',
      message: '将删除「' + name + '」的已下载文件,不可恢复。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '删除',
        fontColor: Theme.error,
        action: (): void => {
          try {
            ComicDownloadService.removeTreeSync(this.root + '/' + name);
          } catch (e) {
            promptAction.showToast({ message: '删除失败：' + (e as Error).message, duration: 2000 });
          }
          this.load();
        }
      }
    });
  }

  private confirmClearAll(): void {
    if (this.packages.length === 0) {
      promptAction.showToast({ message: '还没有可清空的下载' });
      return;
    }
    AlertDialog.show({
      title: '清空全部下载',
      message: '将删除全部 ' + this.packages.length + ' 部已下载漫画,不可恢复。',
      autoCancel: true,
      alignment: DialogAlignment.Center,
      primaryButton: { value: '取消', action: (): void => {} },
      secondaryButton: {
        value: '清空',
        fontColor: Theme.error,
        action: (): void => {
          for (const name of this.packages) {
            try {
              ComicDownloadService.removeTreeSync(this.root + '/' + name);
            } catch (e) {
              // 单个失败跳过,继续清其余。
            }
          }
          this.load();
        }
      }
    });
  }

  private async chooseRoot(): Promise<void> {
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      await ComicDownloadService.chooseRoot(ctx);
    } catch (e) {
      promptAction.showToast({ message: (e as Error).message, duration: 2000 });
      return;
    }
    this.load();
  }

  private toast(message: string): void {
    promptAction.showToast({ message: message, duration: 1800 });
  }

  build() {
    Column() {
      BreezeTopBar({
        title: '下载管理',
        showBack: true,
        flatBackground: true,
        actionText: '清空',
        onAction: (): void => { this.confirmClearAll(); },
        onBack: (): void => { router.back(); }
      })
      Scroll() {
        Column() {
          if (this.downloadStatus === 'downloading') {
            SectionTitle({ title: '正在下载' })
            Column() {
              Text(this.downloadTitle.length > 0 ? this.downloadTitle : '漫画')
                .fontSize(Type.subtitleM)
                .fontWeight(Type.subtitleMWeight)
                .fontColor(Theme.text1(this.isDark))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
              Text('正在下载中，请稍候…')
                .fontSize(Type.bodyS)
                .fontColor(Theme.text3(this.isDark))
                .margin({ top: Gap.xs })
              Progress({ value: this.downloadProgress * 100, total: 100, type: ProgressType.Linear })
                .width('100%')
                .height(4)
                .margin({ top: Gap.md })
                .color(Theme.brandOf(this.isDark))
            }
            .width('calc(100% - 32vp)')
            .alignItems(HorizontalAlign.Start)
            .padding(Dim.pagePadding)
            .backgroundColor(Theme.cardColor(this.isDark))
            .borderRadius(Rad.card)
            .borderWidth(0.5)
            .borderColor(Theme.strokeCard(this.isDark))
            .shadow({ radius: Gap.md, color: Theme.shadowCard(this.isDark), offsetY: 2, offsetX: 0 })
            .margin({ left: Dim.pagePadding, right: Dim.pagePadding })
          }
          if (this.missingRoot) {
            SectionTitle({ title: '下载位置' })
            Column() {
              Text('未设置下载目录')
                .fontSize(Type.subtitleM)
                .fontWeight(Type.subtitleMWeight)
                .fontColor(Theme.text1(this.isDark))
                .width('100%')
                .textAlign(TextAlign.Start)
              Text('之前选定的下载目录不可用或未持久化。点下方按钮重选；已下载的漫画不会丢(仍在原目录)。')
                .fontSize(Type.bodyS)
                .fontColor(Theme.text3(this.isDark))
                .margin({ top: Gap.xs })
                .width('100%')
                .textAlign(TextAlign.Start)
              Button('选择下载目录')
                .fontSize(Type.bodyS)
                .height(36)
                .backgroundColor(Theme.brandOf(this.isDark))
                .fontColor(Color.White)
                .borderRadius(Rad.card)
                .margin({ top: Gap.md })
                .onClick((): void => { this.chooseRoot(); })
            }
            .width('calc(100% - 32vp)')
            .padding(Dim.pagePadding)
            .backgroundColor(Theme.cardColor(this.isDark))
            .borderRadius(Rad.card)
            .borderWidth(0.5)
            .borderColor(Theme.strokeCard(this.isDark))
            .shadow({ radius: Gap.md, color: Theme.shadowCard(this.isDark), offsetY: 2, offsetX: 0 })
            .margin({ left: Dim.pagePadding, right: Dim.pagePadding })
          } else {
          SectionTitle({ title: '下载位置' })
          Column() {
            Text('默认下载目录')
              .fontSize(Type.subtitleM)
              .fontWeight(Type.subtitleMWeight)
              .fontColor(Theme.text1(this.isDark))
              .width('100%')
              .textAlign(TextAlign.Start)
            Text(this.root.length > 0 ? this.root : '正在读取…')
              .fontSize(Type.bodyS)
              .fontColor(Theme.text3(this.isDark))
              .margin({ top: Gap.xs })
              .width('100%')
              .textAlign(TextAlign.Start)
              .maxLines(3)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
          }
          .width('calc(100% - 32vp)')
          .padding(Dim.pagePadding)
          .backgroundColor(Theme.cardColor(this.isDark))
          .borderRadius(Rad.card)
          .borderWidth(0.5)
          .borderColor(Theme.strokeCard(this.isDark))
          .shadow({ radius: Gap.md, color: Theme.shadowCard(this.isDark), offsetY: 2, offsetX: 0 })
          .margin({ left: Dim.pagePadding, right: Dim.pagePadding })
          }

          SectionTitle({ title: '已下载漫画' })
          if (this.loading) {
            Text('正在读取下载记录…')
              .fontSize(Type.bodyM)
              .fontColor(Theme.text3(this.isDark))
              .width('100%')
              .textAlign(TextAlign.Start)
              .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: 20, bottom: 20 })
          } else if (this.error.length > 0) {
            Text(this.error + '，点击重试')
              .fontSize(Type.bodyM)
              .fontColor(Theme.brandOf(this.isDark))
              .width('100%')
              .textAlign(TextAlign.Start)
              .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: 20, bottom: 20 })
              .onClick(() => { this.load(); })
          } else if (this.packages.length === 0) {
            Column() {
              Text('还没有下载漫画')
                .fontSize(Type.bodyM)
                .fontColor(Theme.text2(this.isDark))
                .width('100%')
                .textAlign(TextAlign.Start)
              Text('从漫画详情页点击“下载”，完成后会出现在这里。')
                .fontSize(Type.bodyS)
                .fontColor(Theme.text3(this.isDark))
                .width('100%')
                .textAlign(TextAlign.Start)
                .margin({ top: Gap.xs })
            }
            .width('100%')
            .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: 18, bottom: 18 })
          } else {
            Column() {
              ForEach(this.packages, (name: string) => {
                Row() {
                  Column() {
                    Text(name)
                      .fontSize(Type.subtitleM)
                      .fontColor(Theme.text1(this.isDark))
                      .maxLines(1)
                      .textOverflow({ overflow: TextOverflow.Ellipsis })
                    Text('章节目录 · 页码已按漫画顺序编号')
                      .fontSize(Type.bodyS)
                      .fontColor(Theme.text3(this.isDark))
                      .margin({ top: Gap.xs })
                  }
                  .layoutWeight(1)
                  Text('删除')
                    .fontSize(Type.bodyS)
                    .fontColor(Theme.error)
                    .padding({ left: Gap.md, top: 8, bottom: 8 })
                    .onClick(() => { this.confirmDelete(name); })
                }
                .width('100%')
                .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: Gap.md, bottom: Gap.md })
              }, (name: string) => name)
            }
            .width('calc(100% - 32vp)')
            .backgroundColor(Theme.cardColor(this.isDark))
            .borderRadius(Rad.card)
            .borderWidth(0.5)
            .borderColor(Theme.strokeCard(this.isDark))
            .margin({ left: Dim.pagePadding, right: Dim.pagePadding })
          }
          Text('下载文件保存在“我的手机 / Downloads / 应用文件夹”中，漫画详情页的“下载”按钮会自动创建章节文件夹和 manifest.json。')
            .fontSize(Type.bodyS)
            .fontColor(Theme.text3(this.isDark))
            .lineHeight(19)
            .width('100%')
            .padding({ left: Dim.pagePadding, right: Dim.pagePadding, top: 16, bottom: Dim.contentBottomReserve })
        }
        .width('100%')
        // Scroll 的子内容短于视口时整块会被垂直居中(顶底留白均分);内层 Column 高度 auto
        // 不被拉伸,单靠 justifyContent(Start)  pin 不住。minHeight 100% 把 Column 撑到视口
        // 高,Start 才真正顶对齐;内容超视口时 minHeight 不生效,滚动照常。
        .constraintSize({ minHeight: '100%' })
        .justifyContent(FlexAlign.Start)
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .backgroundColor(Theme.background(this.isDark))
  }
}
