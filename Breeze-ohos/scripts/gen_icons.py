# -*- coding: utf-8 -*-
"""
Breeze HarmonyOS 图标生成脚本（可复跑）。
职责：生成 entry/src/main/resources/base/media 下的 15 张底栏页签图标（48x48，
       浅色未选中 #99182431 / 选中 #0A59F7 / 深色未选中 #99E5E5E5）、
       分层应用图标（layered_image.json + foreground.png + background.png）、
       startIcon.png、ic_app.png（封面兜底图），以及 AppScope/resources/base/media/app_icon.png。
依赖：Python 3 + Pillow（pip install pillow）
用法：python scripts/gen_icons.py

应用图标图形（2026-11-30 起）
    来自 scripts/icon_src/glyph_white_512.png —— 白色透明底前景，由
    scripts/icon_src/book-cover.orig.svg 经 Edge headless 光栅 + 亮度转 alpha +
    按长边占比居中缩放得到。
    该图形 = Game-icons.net 的 `book-cover`，作者 **Lorc**（lorcblog.blogspot.com），
    **CC BY 3.0**（creativecommons.org/licenses/by/3.0/）。
    ★ 归属取证（2026-11-30 实测，别照抄任何会话的二手结论）：game-icons.net 上
      `book-cover` 有**两枚同名不同作者**的图形 = Lorc 与 Delapouite，而 Iconify 的
      collections 接口只给**集合级**许可、不给作者。定作者用的是像素判据：三枚 svg
      各强制 fill=#fff 后 Edge headless 光栅 256px —— 入库件与 **Lorc** 逐字节相同
      （12,826 B / sha 前缀 66D20455），与 Delapouite 不同（7,728 B / 2F1DAAF0）。
      与 Lorc 原站那份字节级不同只因 Iconify 重排了路径命令（d 段 291 个数值 vs
      Lorc 原站 297 个），几何与 viewBox 完全一致。
    署名写进仓库根 NOTICE.md §2d；删这个图形要同步撤署名，加别的 CC-BY 图形要同步补署名。
    换图必须回到 scripts/icon_src/ 换源文件并重跑 _tmp 里的烘焙脚本，
    禁止手改 media 下的 png（本脚本是唯一事实来源）。
    底版仍是品牌蓝 #0A59F7 平底（与旧版一致，未改配色）。
    安全区：分层前景按 alpha 实测最远半径缩放进 SAFE_R 安全圆（等比 0.81 直径），
    避免启动器圆形裁剪切边；扁平 app_icon / startIcon 用 FLAT_R（方形蒙版可略大）。
    两档半径都从图形 alpha 实测算，不是手抄尺寸，换任何图形都自动适配。
页签图标（15 张）仍用下方 24x24 逻辑坐标程序化绘制，图形未变，逐字节不得漂移。
"""
import json
import os

from PIL import Image, ImageDraw

# ---------------------------------------------------------------- 路径

HERE = os.path.dirname(os.path.abspath(__file__))
PROJECT = os.path.dirname(HERE)                      # .../Breeze-ohos
ENTRY_MEDIA = os.path.join(PROJECT, 'entry', 'src', 'main', 'resources', 'base', 'media')
APPSCOPE_MEDIA = os.path.join(PROJECT, 'AppScope', 'resources', 'base', 'media')
ICON_SRC = os.path.join(HERE, 'icon_src')
GLYPH_FILE = os.path.join(ICON_SRC, 'glyph_white_512.png')

# ---------------------------------------------------------------- 调色

OFF = (0x18, 0x24, 0x31, 0x99)    # #99182431 浅色未选中（主文字 60%）
SEL = (0x0A, 0x59, 0xF7, 0xFF)    # #0A59F7  选中品牌蓝
DARK = (0xE5, 0xE5, 0xE5, 0x99)   # #99E5E5E5 深色未选中
BRAND = (0x0A, 0x59, 0xF7, 0xFF)
WHITE = (255, 255, 255, 255)
COVER_BG = (0xE5, 0xE8, 0xEA, 0xFF)   # 封面兜底图底色

TAB_SIZE = 48      # 24vp @2x
APP_SIZE = 288     # 应用图标
COVER_W, COVER_H = 192, 256
SS = 8             # 超采样倍数，抗锯齿

SAFE_R = 0.4053    # 分层前景安全半径占画布比（= 415/1024，启动器圆形裁切安全圆 —— 上限，不是设计值）
FLAT_R = 0.4600    # 扁平 app_icon / startIcon 的最远墨径占画布比（方形蒙版，可略大）
COVER_R = 0.3000   # 封面兜底图上的图形最远墨径占宽比

# 真机反馈「书太大、四边贴边」⇒ 三档共用一个设计缩小系数。
# 上面三枚常量是「允许的上限」，GLYPH_SHRINK 才是实际落地的视觉重量；
# 换任何图形都自动按同一比例落位，不必逐档重算。x0.82 实测：扁平长边 57%、
# 分层 50%、24px 下轮廓仍认得出（对比档见 _tmp/s54icon/compare_size.png）。
GLYPH_SHRINK = 0.82


def unit(size):
    """返回 (超采样画布边长, 单位换算函数)。"""
    side = size * SS

    def u(v):
        return int(round(v * side / 24.0))

    return side, u


def render_icon(size, color, draw_fn):
    """用 24x24 逻辑坐标绘制，超采样后缩放，最后用 color 上色。"""
    side, u = unit(size)
    mask = Image.new('L', (side, side), 0)
    draw_fn(ImageDraw.Draw(mask), u)
    mask = mask.resize((size, size), Image.LANCZOS)
    out = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    out.paste(Image.new('RGBA', (size, size), color), (0, 0), mask)
    return out


# ---------------------------------------------------------------- 5 个页签图形

def draw_home(d, u):
    """首页：实心房子 + 门洞。"""
    d.polygon([(u(12), u(2.4)), (u(21.4), u(10.4)), (u(21.4), u(21.4)),
               (u(2.6), u(21.4)), (u(2.6), u(10.4))], fill=255)
    d.rounded_rectangle([u(9.4), u(13.0), u(14.6), u(21.6)], radius=u(0.9), fill=0)


def draw_cloud(d, u):
    """云收藏：三圆 + 平底圆角的云朵剪影。"""
    d.ellipse([u(2.6), u(9.0), u(12.4), u(18.8)], fill=255)
    d.ellipse([u(9.0), u(5.0), u(20.0), u(16.0)], fill=255)
    d.ellipse([u(6.0), u(7.0), u(15.6), u(16.6)], fill=255)
    d.rounded_rectangle([u(3.2), u(11.6), u(20.6), u(18.4)], radius=u(3.4), fill=255)


def draw_shelf(d, u):
    """书架：三本书脊。"""
    d.rounded_rectangle([u(3.6), u(3.4), u(8.2), u(20.6)], radius=u(0.9), fill=255)
    d.rounded_rectangle([u(9.6), u(3.4), u(14.2), u(20.6)], radius=u(0.9), fill=255)
    d.rounded_rectangle([u(15.6), u(6.2), u(20.2), u(20.6)], radius=u(0.9), fill=255)


def draw_discover(d, u):
    """发现：放大镜（空心圆 + 手柄）。"""
    d.ellipse([u(3.0), u(3.0), u(16.6), u(16.6)], fill=255)
    d.ellipse([u(6.2), u(6.2), u(13.4), u(13.4)], fill=0)
    d.line([(u(15.0), u(15.0)), (u(21.2), u(21.2))], fill=255, width=u(2.4))


def draw_more(d, u):
    """更多：四宫格。"""
    r = u(2.0)
    d.rounded_rectangle([u(3.6), u(3.6), u(10.6), u(10.6)], radius=r, fill=255)
    d.rounded_rectangle([u(13.4), u(3.6), u(20.4), u(10.6)], radius=r, fill=255)
    d.rounded_rectangle([u(3.6), u(13.4), u(10.6), u(20.4)], radius=r, fill=255)
    d.rounded_rectangle([u(13.4), u(13.4), u(20.4), u(20.4)], radius=r, fill=255)


TAB_ICONS = [
    ('home', draw_home),
    ('cloud', draw_cloud),
    ('shelf', draw_shelf),
    ('discover', draw_discover),
    ('more', draw_more),
]


# ---------------------------------------------------------------- 应用图标图形

_GLYPH = None


def glyph_alpha():
    """读入白色前景 png 的 alpha 通道，裁到墨迹包围盒，返回 (L 图, 墨心到最远墨点距离)。

    最远半径按实测算（不是手抄算术），所以换任何图形 SAFE_R / FLAT_R 两档都自动适配。
    """
    global _GLYPH
    if _GLYPH is None:
        if not os.path.exists(GLYPH_FILE):
            raise SystemExit('缺少应用图标图形源文件：' + GLYPH_FILE)
        a = Image.open(GLYPH_FILE).convert('RGBA').split()[3]
        bb = a.getbbox()
        if not bb:
            raise SystemExit('图形源 alpha 为空：' + GLYPH_FILE)
        g = a.crop(bb)
        w, h = g.size
        cx, cy = (w - 1) / 2.0, (h - 1) / 2.0
        px = g.load()
        r2 = 0
        for y in range(h):
            for x in range(w):
                if px[x, y] > 128:
                    dx, dy = x - cx, y - cy
                    v = dx * dx + dy * dy
                    if v > r2:
                        r2 = v
        _GLYPH = (g, r2 ** 0.5)
    return _GLYPH


def glyph_layer(canvas, radius_frac, color, factor=None):
    """把图形等比缩放到「最远墨径 = radius_frac * canvas * factor」，居中贴到 canvas×canvas 透明画布。

    radius_frac 是该档允许的上限，factor 缺省取 GLYPH_SHRINK（设计缩小系数）。
    最远墨径按 alpha 实测算，所以换任何图形都自动按同一比例落位。
    """
    g, r_max = glyph_alpha()
    if factor is None:
        factor = GLYPH_SHRINK
    side = canvas * SS
    k = (radius_frac * factor * side) / r_max
    w, h = g.size
    tw, th = max(1, int(round(w * k))), max(1, int(round(h * k)))
    m = g.resize((tw, th), Image.LANCZOS)
    big = Image.new('L', (side, side), 0)
    big.paste(m, ((side - tw) // 2, (side - th) // 2))
    big = big.resize((canvas, canvas), Image.LANCZOS)
    out = Image.new('RGBA', (canvas, canvas), (0, 0, 0, 0))
    out.paste(Image.new('RGBA', (canvas, canvas), color), (0, 0), big)
    return out


def app_icon(size=APP_SIZE):
    """扁平应用图标：品牌蓝平底 + 白色书本（方形蒙版档）。"""
    img = Image.new('RGBA', (size, size), BRAND)
    ImageDraw.Draw(img).rounded_rectangle([0, 0, size - 1, size - 1],
                                          radius=int(size * 0.22), fill=BRAND)
    img.alpha_composite(glyph_layer(size, FLAT_R, WHITE))
    return img


# ---------------------------------------------------------------- 主流程

def main():
    for d in (ENTRY_MEDIA, APPSCOPE_MEDIA):
        os.makedirs(d, exist_ok=True)

    # 15 张页签图标（图形未变，逐字节不得漂移）
    variants = [('', OFF), ('_sel', SEL), ('_d', DARK)]
    for name, fn in TAB_ICONS:
        for suffix, color in variants:
            path = os.path.join(ENTRY_MEDIA, 'ic_tab_' + name + suffix + '.png')
            render_icon(TAB_SIZE, color, fn).save(path)
            print('wrote', path)

    # 分层应用图标：background(纯色不透明) + foreground(书本，收进安全圆)
    bg = Image.new('RGBA', (APP_SIZE, APP_SIZE), BRAND)
    bg.save(os.path.join(ENTRY_MEDIA, 'background.png'))
    glyph_layer(APP_SIZE, SAFE_R, WHITE).save(os.path.join(ENTRY_MEDIA, 'foreground.png'))
    with open(os.path.join(ENTRY_MEDIA, 'layered_image.json'), 'w', encoding='utf-8') as f:
        json.dump({'layered-image': {'background': '$media:background',
                                     'foreground': '$media:foreground'}}, f, ensure_ascii=False, indent=2)
    print('wrote layered_image.json / foreground.png / background.png')

    # 启动页图标 + 应用图标
    icon = app_icon()
    icon.save(os.path.join(ENTRY_MEDIA, 'startIcon.png'))
    icon.save(os.path.join(ENTRY_MEDIA, 'app_icon.png'))
    icon.save(os.path.join(APPSCOPE_MEDIA, 'app_icon.png'))
    print('wrote startIcon.png / app_icon.png (entry + AppScope)')

    # 封面兜底图：浅灰底 + 品牌蓝书本，加载失败时避免空白
    # factor=1.0：这是封面占位场景不是启动器图标，原本长边只占宽 45.6%（不存在贴边问题），
    # 跟着启动器那四档一起缩会显得空，所以显式取原尺寸、不吃 GLYPH_SHRINK。
    cover = Image.new('RGBA', (COVER_W, COVER_H), COVER_BG)
    book = glyph_layer(COVER_W, COVER_R, BRAND, factor=1.0)
    cover.alpha_composite(book, (0, int((COVER_H - COVER_W) / 2)))
    cover.save(os.path.join(ENTRY_MEDIA, 'ic_app.png'))
    print('wrote ic_app.png')


if __name__ == '__main__':
    main()
