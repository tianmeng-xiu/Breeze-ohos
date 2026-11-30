# -*- coding: utf-8 -*-
"""
Breeze HarmonyOS 图标生成脚本（可复跑）。
职责：生成 entry/src/main/resources/base/media 下的 15 张底栏页签图标（48x48，
       浅色未选中 #99182431 / 选中 #0A59F7 / 深色未选中 #99E5E5E5）、
       分层应用图标（layered_image.json + foreground.png + background.png）、
       startIcon.png、ic_app.png（封面兜底图），以及 AppScope/resources/base/media/app_icon.png。
依赖：Python 3 + Pillow（pip install pillow）
用法：python scripts/gen_icons.py

应用图标（2026-11-30 第二版：磨砂玻璃底 + 摊开的书）
    两枚源都在 scripts/icon_src/，都由本项目从同一张底图自行处理后得到，**不含第三方位图**：
      glass_bg_512.png  深色磨砂玻璃底（无书）。做法：按实测圆角半径 16.2% 定位圆角方块，
                        对净玻璃区做二阶多项式光场拟合，把书页区、内缘高光线、四角暗楔、
                        原图深色背景全部换成拟合场（右下角原有水印残痕一并被替换），
                        再叠回实测幅度的颗粒 —— 所以四角延续的是玻璃本身，不是深色背景。
      glyph_book.png    白色书本 RGBA（摊开的书 + 一道穿过的风）。做法：由
                        a = (成品 - 净玻璃) / (255 - 净玻璃) 逐通道反解出 alpha，
                        取通道均值，再做一次形态学开运算（两次 MinFilter(9) + 两次 MaxFilter(9)）
                        抹掉贴在玻璃内缘的细高光弧（宽 3~5 px），书页与风纹（宽 ≥17 px）保留。
                        ★ 不用锐化：锐化会把半透明边的白边放大，是「不够清晰」的成因。
    沿革：2026-11-30 第一版曾用 Game-icons.net 的第三方 CC BY 图形，已整体替换、
          不再随本仓库分发，故 NOTICE §2d 相应改为「本项目自有资产」口径。
    ★ 底版与图形是两枚独立文件 ⇒ 扁平档与分层档共用同一枚书；background.png 必须不透明
      （分层 background 禁止透明，构建报 11516003），所以底版四角是实色玻璃而非透明。
    安全区：分层前景按 alpha 实测最远半径缩放进 SAFE_R 安全圆（启动器圆形裁切安全圆 ——
    上限，不是设计值），扁平 app_icon / startIcon 用 FLAT_R（方形蒙版，可略大）。
    两档半径都从图形 alpha 实测算，不是手抄尺寸，换任何图形都自动适配；
    GLYPH_SHRINK 是设计缩小系数（按图形实测的墨径再缩一档，避免撑满整格）。
    本脚本是唯一事实来源：换图 = 替换 scripts/icon_src/ 下这两枚 png 再重跑本脚本，
    禁止手改 media 下的 png。（从原始底图烘焙出这两枚的处理脚本一次性用完即弃、
    不随仓库分发，来源与许可口径见仓库根 NOTICE.md 第 2d 节。）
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
GLYPH_FILE = os.path.join(ICON_SRC, 'glyph_book.png')
PLATE_FILE = os.path.join(ICON_SRC, 'glass_bg_512.png')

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

# 磨砂玻璃底版：铺满整格，不做内缩。玻璃自身的圆角高光（实测 16.2% 半径）落在最外圈，
# 会被启动器 ~24.7% 的圆角蒙版切掉 —— 而底版四角已经是延续过的玻璃（不是原图深色背景），
# 所以蒙版怎么切都切在玻璃身上，不需要抠透明（分层 background 禁止透明，构建报 11516003）。
PLATE_INSET = 1.0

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
    """扁平应用图标：磨砂玻璃底 + 白色书本（方形蒙版档）。

    底版铺满整格、书本仍叠矢量图形（与分层前景同一个源）：这样扁平档与分层档是同一枚
    图形，不会出现「启动器里是 A、启动页里是 B」。玻璃自身的圆角高光（实测 16.2% 半径）
    落在最外圈，会被启动器 ~24.7% 的圆角蒙版盖住 —— 底版四角已经是延续过的玻璃
    （不是原图的深色背景），所以蒙版怎么切都切在玻璃身上，不必抠透明
    （分层 background 禁止透明，构建报 11516003）。
    """
    img = plate_layer(size, PLATE_INSET)
    img.alpha_composite(glyph_layer(size, FLAT_R, WHITE))
    return img


def plate_layer(canvas, inset=PLATE_INSET):
    """把磨砂玻璃底版等比缩放到 inset 比例、居中，空白处铺底版四角实测色。"""
    if not os.path.exists(PLATE_FILE):
        raise SystemExit('缺少应用图标底版源文件：' + PLATE_FILE)
    plate = Image.open(PLATE_FILE).convert('RGB')
    p = plate.load()
    n = 8
    corners = [p[x, y] for x in (0, plate.width - n) for y in (0, plate.height - n)
               for dx in range(n) for dy in range(n)
               for p2 in [p[x + dx, y + dy]]]
    edge = tuple(int(round(sum(c[i] for c in corners) / len(corners))) for i in range(3))
    out = Image.new('RGBA', (canvas, canvas), edge + (255,))
    side = max(1, int(round(canvas * inset)))
    img = plate.resize((side, side), Image.LANCZOS)
    # 底版本身不透明，缩放后仍是实色方块 ⇒ 不需要蒙版，直接居中贴
    out.paste(img, ((canvas - side) // 2, (canvas - side) // 2))
    return out


def glyph_flat_icon(size=APP_SIZE):
    """旧扁平档：品牌蓝平底 + 白色书本（保留可用，换回纯色底时无需重写脚本）。"""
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

    # 分层应用图标：background(磨砂玻璃底，不透明) + foreground(白色书本，收进安全圆)
    bg = plate_layer(APP_SIZE)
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
