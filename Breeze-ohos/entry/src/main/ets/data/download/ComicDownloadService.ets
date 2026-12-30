/**
 * 章节下载与导出。
 *
 * 下载顺序由源返回的 index 决定，页文件使用固定宽度编号，避免文件管理器按字典序
 * 把第 10 页排到第 2 页前面。每一页都经过 ImageCache，因此插件的 Cookie、Referer
 * 和反混淆逻辑与在线阅读保持一致。
 */
import { common } from '@kit.AbilityKit';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { ChapterInfo, PageImage } from '../model/Models';
import { SourceManager } from '../source/SourceManager';
import { ImageCache } from '../image/ImageCache';
import { PreferenceStore, PrefKeys } from '../kv/PreferenceStore';

export interface DownloadProgress {
  chapter: number;
  chapters: number;
  page: number;
  pages: number;
  file: string;
}

function paddedNumber(value: number): string {
  return value < 10 ? '000' + value : (value < 100 ? '00' + value : (value < 1000 ? '0' + value : '' + value));
}

function safeFileName(value: string): string {
  let out: string = value.trim();
  if (out.length === 0) {
    out = 'comic';
  }
  out = out.replace(/[\\/:*?"<>|]/g, '_');
  return out.length > 64 ? out.slice(0, 64) : out;
}

/** 目录是否仍存在且可访问(目录被删/权限丢失后 statSync 抛 ⇒ 视为不可访问)。 */
function isDirAccessible(path: string): boolean {
  try {
    return fs.statSync(path).isDirectory();
  } catch (e) {
    return false;
  }
}

/** 冷启动静默解析:AppStorage → preferences → 目录可访问性复验;取不到/复验失败返回 ''(不弹 picker)。 */
async function readSavedRoot(): Promise<string> {
  const saved: string = AppStorage.get<string>('publicDownloadRoot') ?? '';
  if (saved.length > 0) {
    return saved;
  }
  const pref: string = PreferenceStore.getInstance().getString(PrefKeys.PUBLIC_DOWNLOAD_ROOT, '');
  if (pref.length > 0 && isDirAccessible(pref)) {
    AppStorage.setOrCreate<string>('publicDownloadRoot', pref);
    return pref;
  }
  return '';
}

/** 系统 picker 选下载目录并双写(AppStorage + preferences);冷启动由 readSavedRoot 回读。 */
async function pickRoot(ctx: common.UIAbilityContext): Promise<string> {
  const viewPicker: picker.DocumentViewPicker = new picker.DocumentViewPicker(ctx);
  const options: picker.DocumentSaveOptions = new picker.DocumentSaveOptions();
  options.pickerMode = picker.DocumentPickerMode.DOWNLOAD;
  const result: string[] = await viewPicker.save(options);
  if (result.length === 0 || result[0].length === 0) {
    throw new Error('用户下载目录不可用');
  }
  const path: string = new fileUri.FileUri(result[0]).path;
  if (path.length === 0) {
    throw new Error('无法解析用户下载目录');
  }
  AppStorage.setOrCreate<string>('publicDownloadRoot', path);
  try {
    await PreferenceStore.getInstance().putString(PrefKeys.PUBLIC_DOWNLOAD_ROOT, path);
  } catch (e) {
    // 持久化尽力而为:偏好未就绪/写失败时至少 AppStorage 保本次会话可用。
  }
  return path;
}

async function publicDownloadRoot(ctx: common.UIAbilityContext): Promise<string> {
  const found: string = await readSavedRoot();
  if (found.length > 0) {
    return found;
  }
  return await pickRoot(ctx);
}

export class ComicDownloadService {
  /** 冷启动静默解析下载目录(不弹 picker):未持久化或目录不可访问返回 ''。 */
  static async resolveRootQuiet(): Promise<string> {
    return await readSavedRoot();
  }

  /** 交互式重选下载目录并持久化(下载管理页「选择下载目录」入口用)。 */
  static async chooseRoot(ctx: common.UIAbilityContext): Promise<string> {
    return await pickRoot(ctx);
  }

  /**
   * 递归删除目录树。HarmonyOS fileIo 没有 rmSync(本 SDK 实测编译报错),只有
   * unlink(文件)+ rmdir(仅空目录),递归删除必须自行后序遍历。路径不存在视为成功(幂等)。
   */
  static removeTreeSync(path: string): void {
    let st: fs.Stat;
    try {
      st = fs.statSync(path);
    } catch (e) {
      return;
    }
    if (!st.isDirectory()) {
      fs.unlinkSync(path);
      return;
    }
    const names: string[] = fs.listFileSync(path);
    for (const name of names) {
      ComicDownloadService.removeTreeSync(path + '/' + name);
    }
    fs.rmdirSync(path);
  }

  /** 下载到用户选定的公共下载目录/<漫画名>/(目录来源与持久化见 readSavedRoot/pickRoot)。 */
  static async downloadComic(ctx: common.UIAbilityContext, sourceId: string, title: string,
    chapters: ChapterInfo[], onProgress: (p: DownloadProgress) => void): Promise<string> {
    AppStorage.setOrCreate<string>('downloadStatus', 'downloading');
    AppStorage.setOrCreate<string>('downloadTitle', title);
    AppStorage.setOrCreate<number>('downloadProgress', 0);
    const source = SourceManager.getInstance().get(sourceId);
    if (source === null) {
      throw new Error('图源不可用');
    }
    const ordered: ChapterInfo[] = chapters.slice().sort((a: ChapterInfo, b: ChapterInfo) => {
      return a.index - b.index;
    });
    const publicRoot: string = await publicDownloadRoot(ctx);
    const root: string = publicRoot + '/' + safeFileName(title);
    fs.mkdirSync(root, true);
    let completed: number = 0;
    for (let i = 0; i < ordered.length; i++) {
      const chapter: ChapterInfo = ordered[i];
      const pages: PageImage[] = (await source.fetchPages(chapter.id)).slice().sort((a: PageImage, b: PageImage) => {
        return a.index - b.index;
      });
      const chapterDir: string = root + '/' + paddedNumber(i + 1) + '_' + safeFileName(chapter.title);
      fs.mkdirSync(chapterDir, true);
      for (let j = 0; j < pages.length; j++) {
        const page: PageImage = pages[j];
        const map: image.PixelMap = await ImageCache.getInstance().loadPage(page.url, sourceId, chapter.id, page.ext);
        const packer: ESObject = image.createImagePacker() as ESObject;
        const options: ESObject = { format: 'image/jpeg', quality: 92 };
        const bytes: ArrayBuffer = await packer.packToData(map, options) as ArrayBuffer;
        const fileName: string = chapterDir + '/' + paddedNumber(j + 1) + '.jpg';
        const file: fs.File = await fs.open(fileName, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
        try {
          await fs.write(file.fd, bytes);
        } finally {
          await fs.close(file);
        }
        completed++;
        AppStorage.setOrCreate<number>('downloadProgress', (i + 1) / (ordered.length > 0 ? ordered.length : 1));
        onProgress({ chapter: i + 1, chapters: ordered.length, page: j + 1, pages: pages.length, file: fileName });
      }
    }
    const manifest: string = root + '/manifest.json';
    const mf: fs.File = await fs.open(manifest, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      const text: string = JSON.stringify({ title: title, chapters: ordered.length, files: completed,
        ordering: 'chapter.index asc, page.index asc' });
      await fs.write(mf.fd, text);
    } finally {
      await fs.close(mf);
    }
    AppStorage.setOrCreate<string>('downloadStatus', '');
    AppStorage.setOrCreate<number>('downloadProgress', 1);
    return root;
  }

}
