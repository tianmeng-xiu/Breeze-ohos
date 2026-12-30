/** 下载管理：展示应用私有下载目录与已保存的漫画包。 */
import { promptAction, router } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { BreezeTopBar } from '../view/common/BreezeTopBar';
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

  aboutToAppear(): void {
    this.load();
  }

  async load(): Promise<void> {
    this.loading = true;
    this.error = '';
    try {
      const ctx: common.UIAbilityContext = getContext(this) as common.UIAbilityContext;
      if (this.publicDownloadRoot.length === 0) {
        this.root = '我的手机 / Downloads / Breeze';
        this.packages = [];
      } else {
        this.root = this.publicDownloadRoot;
        // 目录读取失败不应把整个管理页变成错误页，按空目录展示即可。
        this.packages = fs.listFileSync(this.root);
      }
    } catch (e) {
      this.packages = [];
      this.error = '';
    } finally {
      this.loading = false;
    }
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
