#!/usr/bin/env python3
"""
Pixel-exact ESP32-C6 480x480 AMOLED self-check simulator.
Reads the ACTUAL LittleFS binary (storage_littlefs.bin) to be flashed to 0xC20000,
executes the EXACT C++ RGB565_BE / blendBE / BF4 / C6S1 pixel math, renders all 5 screens
(Portal, Home, Detail, Settings, Voice), checks for missing glyphs / overlap / clipping,
and writes a combined visual inspection PNG.
"""
import math
import os
import struct
import sys
from PIL import Image, ImageDraw
from littlefs import LittleFS

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJ_DIR = os.path.dirname(SCRIPT_DIR)
LFS_BIN = os.path.join(PROJ_DIR, ".pio", "build", "esp32_c6_amoled_216", "storage_littlefs.bin")
OUT_DIR = sys.argv[1] if len(sys.argv) > 1 else os.path.join(PROJ_DIR, ".pio", "selfcheck")

SCREEN_W = 480
SCREEN_H = 480
BLOCK_SIZE = 4096
PARTITION_SIZE = 0x300000
BLOCK_COUNT = PARTITION_SIZE // BLOCK_SIZE


def swap16(v: int) -> int:
    return ((v >> 8) | ((v & 0xFF) << 8)) & 0xFFFF


def rgb565_be(r: int, g: int, b: int) -> int:
    c = ((r & 0xF8) << 8) | ((g & 0xFC) << 3) | (b >> 3)
    return swap16(c)


def be_to_rgb888(c_be: int) -> tuple[int, int, int]:
    c = swap16(c_be)
    r5 = (c >> 11) & 0x1F
    g6 = (c >> 5) & 0x3F
    b5 = c & 0x1F
    return ((r5 << 3) | (r5 >> 2), (g6 << 2) | (g6 >> 4), (b5 << 3) | (b5 >> 2))


def blend_be(dst_be: int, src_be: int, a: int) -> int:
    if a == 0:
        return dst_be
    if a >= 250:
        return src_be
    d = swap16(dst_be)
    s = swap16(src_be)
    ia = 255 - a
    r = (((s >> 11) & 0x1F) * a + ((d >> 11) & 0x1F) * ia + 127) // 255
    g = (((s >> 5) & 0x3F) * a + ((d >> 5) & 0x3F) * ia + 127) // 255
    b = ((s & 0x1F) * a + (d & 0x1F) * ia + 127) // 255
    return swap16((r << 11) | (g << 5) | b)


class SimBF4:
    def __init__(self, blob: bytes, name: str):
        assert blob[:4] == b"BF4\0", f"Bad BF4 magic in {name}"
        self.name = name
        self.blob = blob
        self.count, self.line_height, self.ascent = struct.unpack_from("<HBB", blob, 4)
        self.index = {}
        for i in range(self.count):
            cp, off = struct.unpack_from("<II", blob, 8 + i * 8)
            self.index[cp] = off
        self.missing: list[str] = []

    def get_glyph(self, cp: int):
        off = self.index.get(cp)
        if off is None:
            self.missing.append(chr(cp))
            return None
        w, h, adv, x_off, y_off = struct.unpack_from("<BBBbb", self.blob, off)
        plen = (w * h + 1) // 2
        bm = self.blob[off + 5 : off + 5 + plen]
        return (w, h, adv, x_off, y_off, bm)

    def measure_width(self, text: str) -> int:
        w = 0
        for ch in text:
            g = self.get_glyph(ord(ch))
            w += g[2] if g else self.line_height // 2
        return w


class SimCanvas:
    def __init__(self):
        self.buf = [0] * (SCREEN_W * SCREEN_H)
        self.overflows: list[str] = []

    def fill_rect(self, x, y, w, h, c_be, alpha=255):
        y0, y1 = max(0, y), min(SCREEN_H, y + h)
        x0, x1 = max(0, x), min(SCREEN_W, x + w)
        for py in range(y0, y1):
            row = py * SCREEN_W
            if alpha >= 250:
                for px in range(x0, x1):
                    self.buf[row + px] = c_be
            else:
                for px in range(x0, x1):
                    self.buf[row + px] = blend_be(self.buf[row + px], c_be, alpha)

    def fill_round_rect(self, x, y, w, h, r, c_be, alpha=255):
        if w <= 0 or h <= 0:
            return
        r = min(r, min(w // 2, h // 2))
        r2 = r * r
        for py in range(max(0, y), min(SCREEN_H, y + h)):
            inset = 0
            if py < y + r:
                dy = (y + r) - py
                inset = r - int(math.sqrt(max(0, r2 - dy * dy)))
            elif py >= y + h - r:
                dy = py - (y + h - 1 - r)
                inset = r - int(math.sqrt(max(0, r2 - dy * dy)))
            x0, x1 = max(0, x + inset), min(SCREEN_W, x + w - inset)
            row = py * SCREEN_W
            for px in range(x0, x1):
                self.buf[row + px] = c_be if alpha >= 250 else blend_be(self.buf[row + px], c_be, alpha)

    def draw_round_rect_border(self, x, y, w, h, r, thickness, c_be, alpha=255):
        r = min(r, min(w // 2, h // 2))
        r_out2 = r * r
        r_in = max(0, r - thickness)
        r_in2 = r_in * r_in
        for py in range(max(0, y), min(SCREEN_H, y + h)):
            out_inset = 0
            in_inset = thickness
            in_tb = py < y + thickness or py >= y + h - thickness
            if py < y + r:
                dy = (y + r) - py
                out_inset = r - int(math.sqrt(max(0, r_out2 - dy * dy)))
                if not in_tb:
                    in_inset = (r - int(math.sqrt(max(0, r_in2 - dy * dy)))) if dy <= r_in else r
            elif py >= y + h - r:
                dy = py - (y + h - 1 - r)
                out_inset = r - int(math.sqrt(max(0, r_out2 - dy * dy)))
                if not in_tb:
                    in_inset = (r - int(math.sqrt(max(0, r_in2 - dy * dy)))) if dy <= r_in else r
            row = py * SCREEN_W
            x0, x1 = max(0, x + out_inset), min(SCREEN_W, x + w - out_inset)
            if in_tb:
                for px in range(x0, x1):
                    self.buf[row + px] = blend_be(self.buf[row + px], c_be, alpha)
            else:
                lx1 = min(SCREEN_W, x + in_inset)
                rx0 = max(0, x + w - in_inset)
                for px in range(x0, lx1):
                    self.buf[row + px] = blend_be(self.buf[row + px], c_be, alpha)
                for px in range(rx0, x1):
                    self.buf[row + px] = blend_be(self.buf[row + px], c_be, alpha)

    def fill_circle(self, cx, cy, r, c_be, alpha=255):
        r2 = r * r
        for py in range(max(0, cy - r), min(SCREEN_H, cy + r + 1)):
            dy = py - cy
            dx = int(math.sqrt(max(0, r2 - dy * dy)))
            row = py * SCREEN_W
            for px in range(max(0, cx - dx), min(SCREEN_W, cx + dx + 1)):
                self.buf[row + px] = c_be if alpha >= 250 else blend_be(self.buf[row + px], c_be, alpha)

    def draw_circle_ring(self, cx, cy, r, thickness, c_be, alpha=255):
        r_out2 = float(r * r)
        r_in2 = float((r - thickness) * (r - thickness))
        for py in range(max(0, cy - r - 1), min(SCREEN_H, cy + r + 2)):
            dy = float(py - cy)
            row = py * SCREEN_W
            for px in range(max(0, cx - r - 1), min(SCREEN_W, cx + r + 2)):
                dx = float(px - cx)
                d2 = dx * dx + dy * dy
                if r_in2 <= d2 <= r_out2:
                    self.buf[row + px] = c_be if alpha >= 250 else blend_be(self.buf[row + px], c_be, alpha)

    def draw_minimal_mic(self, cx, cy):
        self.draw_circle_ring(cx, cy, 26, 2, rgb565_be(92, 102, 120))
        w = rgb565_be(242, 246, 255)
        self.fill_round_rect(cx - 5, cy - 12, 10, 14, 5, w)
        self.fill_rect(cx - 1, cy + 5, 2, 6, w)
        self.fill_round_rect(cx - 5, cy + 10, 10, 2, 1, w)
        for py in range(max(0, cy - 2), min(SCREEN_H, cy + 8)):
            dy = float(py - (cy - 2))
            row = py * SCREEN_W
            for px in range(cx - 10, cx + 11):
                dx = float(px - cx)
                d2 = dx * dx + dy * dy
                if 52.0 <= d2 <= 86.0:
                    self.buf[row + px] = w

    def draw_sprite_c6s(self, blob: bytes, dst_x: int, dst_y: int):
        assert blob[:4] == b"C6S1"
        sw, sh = struct.unpack_from("<HH", blob, 4)
        row_offs = struct.unpack_from(f"<{sh}I", blob, 8)
        payload = blob[8 + sh * 4 :]
        for sy in range(sh):
            py = dst_y + sy
            if py < 0 or py >= SCREEN_H:
                continue
            p = row_offs[sy]
            row = py * SCREEN_W
            sx = 0
            while sx < sw:
                tag = payload[p]
                p += 1
                cnt = (tag & 0x7F) + 1
                if (tag & 0x80) == 0:
                    sx += cnt
                else:
                    for _ in range(cnt):
                        lo, hi, a = payload[p], payload[p + 1], payload[p + 2]
                        p += 3
                        dx = dst_x + sx
                        if 0 <= dx < SCREEN_W:
                            c_be = (lo << 8) | hi
                            if a >= 250:
                                self.buf[row + dx] = c_be
                            elif a > 6:
                                self.buf[row + dx] = blend_be(self.buf[row + dx], c_be, a)
                        sx += 1

    def draw_text(self, font: SimBF4, text: str, x: int, y: int, c_be: int, align: int = 0) -> tuple[int, int]:
        tw = font.measure_width(text)
        cur_x = x if align == 0 else (x - tw // 2 if align == 1 else x - tw)
        start_x = cur_x
        if start_x < 0 or start_x + tw > SCREEN_W:
            self.overflows.append(f"{text!r} x={start_x}..{start_x + tw}")
        for ch in text:
            g = font.get_glyph(ord(ch))
            if g is None:
                # Draw bright red box so missing glyph is impossible to miss visually!
                self.fill_rect(cur_x + 2, y + 2, font.line_height // 2 - 2, font.line_height - 4, rgb565_be(255, 0, 0))
                cur_x += font.line_height // 2
                continue
            gw, gh, adv, x_off, y_off, bm = g
            gx0 = cur_x + x_off
            gy0 = y + y_off
            for iy in range(gh):
                py = gy0 + iy
                if py < 0 or py >= SCREEN_H:
                    continue
                row = py * SCREEN_W
                r_idx = iy * gw
                for ix in range(gw):
                    dx = gx0 + ix
                    if dx < 0 or dx >= SCREEN_W:
                        continue
                    idx = r_idx + ix
                    nib = (bm[idx >> 1] & 0x0F) if (idx & 1) else (bm[idx >> 1] >> 4)
                    if nib > 0:
                        a = nib * 17
                        self.buf[row + dx] = c_be if a >= 250 else blend_be(self.buf[row + dx], c_be, a)
            cur_x += adv
        return (start_x, cur_x)

    def draw_wrapped(self, font: SimBF4, text: str, x: int, y: int, max_w: int, max_lines: int, c_be: int):
        lh = font.line_height + 5
        lines = []
        cur = ""
        cur_w = 0
        for ch in text:
            if ch == "\n":
                lines.append(cur)
                cur, cur_w = "", 0
                if len(lines) >= max_lines:
                    break
                continue
            g = font.get_glyph(ord(ch))
            adv = g[2] if g else font.line_height // 2
            if cur_w + adv > max_w and cur:
                lines.append(cur)
                if len(lines) >= max_lines:
                    lines[-1] = lines[-1] + ".."
                    cur = ""
                    break
                cur, cur_w = ch, adv
            else:
                cur += ch
                cur_w += adv
        if cur and len(lines) < max_lines:
            lines.append(cur)
        for i, ln in enumerate(lines[:max_lines]):
            self.draw_text(font, ln, x, y + i * lh, c_be, 0)

    def draw_page_dots(self, active: int):
        bx = 240 - 20
        for i in range(3):
            sel = i == active
            w = 16 if sel else 5
            self.fill_round_rect(bx, 464, w, 4, 2, rgb565_be(235, 240, 250) if sel else rgb565_be(56, 64, 78))
            bx += w + 8

    def to_image(self, show_bezel: bool = True) -> Image.Image:
        im = Image.new("RGB", (SCREEN_W, SCREEN_H))
        im.putdata([be_to_rgb888(c) for c in self.buf])
        if show_bezel:
            d = ImageDraw.Draw(im)
            d.rounded_rectangle([1, 1, SCREEN_W - 2, SCREEN_H - 2], radius=60, outline=(36, 42, 54), width=1)
        return im


def main():
    if not os.path.exists(LFS_BIN):
        print(f"ERROR: {LFS_BIN} not found. Run build_c6_assets.py first.", file=sys.stderr)
        sys.exit(1)

    fs = LittleFS(
        block_size=BLOCK_SIZE,
        block_count=BLOCK_COUNT,
        read_size=128,
        prog_size=128,
        cache_size=512,
        lookahead_size=128,
        block_cycles=512,
        name_max=64,
        disk_version=0x00020000,
        mount=False,
    )
    fs.context.buffer = bytearray(open(LFS_BIN, "rb").read())
    fs.mount()

    def read_lfs(p: str) -> bytes:
        with fs.open(p, "rb") as f:
            return f.read()

    f20 = SimBF4(read_lfs("/font20.bf4"), "font20.bf4")
    n32 = SimBF4(read_lfs("/num32.bf4"), "num32.bf4")
    n44 = SimBF4(read_lfs("/num44.bf4"), "num44.bf4")
    n56 = SimBF4(read_lfs("/num56.bf4"), "num56.bf4")
    pet = read_lfs("/sprites/coffee_working_1.c6s")
    for required_coffee in (
        "/sprites/coffee_idle.c6s",
        "/sprites/coffee_working_1.c6s",
        "/sprites/coffee_attention_1.c6s",
        "/sprites/coffee_done_1.c6s",
        "/sprites/sc_dance_1.c6s",
        "/sprites/sc_think_1.c6s",
        "/sprites/sc_pour_1.c6s",
        "/sprites/sc_code_1.c6s",
        "/sprites/sc_music_1.c6s",
        "/sprites/sc_stretch_1.c6s",
        "/sprites/sc_nap_1.c6s",
    ):
        assert read_lfs(required_coffee)[:4] == b"C6S1", f"Missing/corrupt {required_coffee}"
    icons = [read_lfs(f"/icons/{p}.c6s") for p in ("duoduo", "gpt", "gemini", "claude", "whale", "sc")]

    os.makedirs(OUT_DIR, exist_ok=True)
    issues: list[str] = []

    # 1. Mac-First Pairing Overlay screen
    c_portal = SimCanvas()
    c_portal.draw_text(f20, "MAC 配对 · PAIRING", 240, 56, rgb565_be(125, 211, 252), 1)
    c_portal.fill_rect(68, 94, 344, 1, rgb565_be(34, 40, 54))
    c_portal.draw_text(f20, "1. USB 连接 Mac 打开 AI 灵动岛", 58, 134, rgb565_be(242, 246, 252), 0)
    c_portal.draw_text(f20, "2. 菜单栏点「通过 USB 配网配对」", 58, 186, rgb565_be(242, 246, 252), 0)
    c_portal.draw_text(f20, "配对码  A3F9  ·  插线即自动同步", 58, 238, rgb565_be(110, 231, 183), 0)
    c_portal.draw_text(f20, "备用热点  AINotch-A3F9 (192.168.4.1)", 58, 296, rgb565_be(138, 150, 172), 0)
    c_portal.draw_round_rect_border(96, 384, 288, 48, 24, 1, rgb565_be(104, 118, 142))
    c_portal.draw_text(f20, "先离线查看方屏主界面", 240, 396, rgb565_be(240, 246, 255), 1)

    # 2. Home screen (Page 0 — Scheme B Bento Modular Dashboard)
    c_home = SimCanvas()
    card_bg = rgb565_be(14, 18, 26)
    card_bd = rgb565_be(30, 38, 54)
    lbl_col = rgb565_be(126, 139, 163)
    mood_col = rgb565_be(251, 191, 36)

    # Top capsule
    c_home.fill_round_rect(64, 22, 352, 36, 18, rgb565_be(14, 17, 24))
    c_home.draw_round_rect_border(64, 22, 352, 36, 18, 1, rgb565_be(29, 36, 50))
    c_home.fill_circle(82, 40, 5, mood_col)
    l0, l1 = c_home.draw_text(f20, "冲泡", 94, 29, mood_col, 0)
    r0, r1 = c_home.draw_text(n32, "11:05", 240, 25, rgb565_be(241, 245, 249), 1)
    b0, b1 = c_home.draw_text(f20, "100%", 370, 29, rgb565_be(52, 211, 153), 2)
    c_home.draw_round_rect_border(376, 34, 26, 13, 3, 1, rgb565_be(52, 211, 153))
    c_home.fill_rect(402, 38, 2, 5, rgb565_be(52, 211, 153))
    c_home.fill_rect(379, 37, 20, 7, rgb565_be(52, 211, 153))
    if l1 + 10 > r0:
        issues.append(f"Home top capsule collision: mood ends {l1} vs clock starts {r0}")
    if r1 + 10 > b0:
        issues.append(f"Home top capsule collision: clock ends {r1} vs battery starts {b0}")

    # Card 1: Hero Tokens
    c_home.fill_round_rect(28, 70, 244, 188, 26, card_bg)
    c_home.draw_round_rect_border(28, 70, 244, 188, 26, 1, card_bd)
    c_home.draw_text(f20, "今日 TOKEN", 46, 86, lbl_col, 0)
    h0, h1 = c_home.draw_text(n56, "78.7M", 44, 124, rgb565_be(255, 255, 255), 0)
    if h1 > 260:
        issues.append(f"Card 1 Token hero overflows card right edge: {h1} > 260")
    c_home.fill_round_rect(46, 198, 120, 7, 3, rgb565_be(129, 140, 248))
    c_home.fill_round_rect(170, 198, 56, 7, 3, rgb565_be(56, 189, 248))
    c_home.fill_round_rect(230, 198, 24, 7, 3, rgb565_be(251, 146, 60))
    lx = 46
    for lbl, col in [("GEM60%", rgb565_be(129, 140, 248)), ("CDX28%", rgb565_be(56, 189, 248)), ("CLD12%", rgb565_be(251, 146, 60))]:
        iw = f20.measure_width(lbl)
        if lx + iw <= 260:
            c_home.draw_text(f20, lbl, lx, 218, col, 0)
            lx += iw + 10

    # Card 2: Coffee Cup Stage
    c_home.fill_round_rect(284, 70, 168, 188, 26, card_bg)
    c_home.draw_round_rect_border(284, 70, 168, 188, 26, 2, mood_col, 150)
    pw_s, ph_s = struct.unpack_from("<HH", pet, 4)
    c_home.draw_sprite_c6s(pet, 368 - pw_s // 2, 148 - ph_s // 2)
    c_home.draw_text(f20, "冲泡中", 368, 218, mood_col, 1)

    # Card 3: Cost + I/O
    c_home.fill_round_rect(28, 270, 214, 164, 26, card_bg)
    c_home.draw_round_rect_border(28, 270, 214, 164, 26, 1, card_bd)
    c_home.draw_text(f20, "今日花费", 46, 286, lbl_col, 0)
    c0, c1 = c_home.draw_text(n44, "$29.91", 44, 328, rgb565_be(110, 231, 183), 0)
    if c1 > 232:
        issues.append(f"Card 3 Cost overflows card right edge: {c1} > 232")
    io0, io1 = c_home.draw_text(f20, "入52M 出27M", 46, 394, rgb565_be(100, 116, 139), 0)
    if io1 > 232:
        issues.append(f"Card 3 IO line overflows card right edge: {io1} > 232")

    # Card 4: AI Signal Tiles + Voice Pill
    c_home.fill_round_rect(254, 270, 198, 164, 26, card_bg)
    c_home.draw_round_rect_border(254, 270, 198, 164, 26, 1, card_bd)
    c_home.draw_text(f20, "AI 任务灯", 272, 286, lbl_col, 0)
    tile_specs = [
        (0, rgb565_be(251, 113, 133), rgb565_be(43, 18, 25)),
        (2, rgb565_be(251, 191, 36), rgb565_be(42, 33, 13)),
        (1, rgb565_be(52, 211, 153), rgb565_be(13, 38, 31)),
    ]
    for i, (cnt, col, bg) in enumerate(tile_specs):
        tx = 270 + i * 58
        on = cnt > 0
        c_home.fill_round_rect(tx, 314, 50, 52, 14, bg if on else rgb565_be(19, 23, 34))
        dc = col if on else rgb565_be(58, 68, 88)
        c_home.fill_circle(tx + 25, 324, 4, dc)
        c_home.draw_text(n32, str(cnt), tx + 25, 333, dc, 1)
    c_home.fill_round_rect(270, 380, 166, 38, 19, rgb565_be(23, 30, 44))
    c_home.draw_round_rect_border(270, 380, 166, 38, 19, 1, rgb565_be(56, 70, 94))
    c_home.fill_round_rect(295, 391, 6, 9, 3, rgb565_be(226, 232, 240))
    c_home.fill_rect(297, 403, 2, 4, rgb565_be(226, 232, 240))
    c_home.fill_round_rect(294, 406, 8, 2, 1, rgb565_be(226, 232, 240))
    c_home.draw_text(f20, "语音提问", 316, 388, rgb565_be(226, 232, 240), 0)
    c_home.draw_page_dots(0)

    # 3. Detail screen (Page 1 — Scheme B Bento Detail & Tasks)
    c_det = SimCanvas()
    c_det.fill_round_rect(40, 26, 194, 76, 20, card_bg)
    c_det.draw_round_rect_border(40, 26, 194, 76, 20, 1, card_bd)
    c_det.draw_text(f20, "入 / 出", 56, 34, lbl_col, 0)
    dl0, dl1 = c_det.draw_text(f20, "52M / 27M", 56, 66, rgb565_be(238, 244, 252), 0)
    if dl1 > 226:
        issues.append(f"Detail KPI left value overflows: {dl1} > 226")

    c_det.fill_round_rect(246, 26, 194, 76, 20, rgb565_be(10, 43, 34))
    c_det.draw_round_rect_border(246, 26, 194, 76, 20, 1, rgb565_be(52, 211, 153))
    c_det.draw_text(f20, "✓ 点此已读", 262, 34, rgb565_be(110, 231, 183), 0)
    c_det.draw_text(f20, "1 项已完成", 262, 66, rgb565_be(255, 255, 255), 0)

    c_det.fill_round_rect(28, 114, 424, 148, 24, card_bg)
    c_det.draw_round_rect_border(28, 114, 424, 148, 24, 1, card_bd)
    cols = [rgb565_be(129, 140, 248), rgb565_be(56, 189, 248), rgb565_be(251, 146, 60), rgb565_be(52, 211, 153)]
    apps = [("Gemini", "47.2M · 60% · $17.90", 60), ("Codex", "22.0M · 28% · $8.40", 28), ("Claude", "9.5M · 12% · $3.61", 12)]
    for i, (nm, rt, pct) in enumerate(apps):
        ry = 126 + i * 44
        c_det.fill_circle(50, ry + 11, 4, cols[i])
        al0, al1 = c_det.draw_text(f20, nm, 62, ry, rgb565_be(241, 245, 249), 0)
        ar0, ar1 = c_det.draw_text(f20, rt, 432, ry, cols[i], 2)
        if al1 + 8 > ar0:
            issues.append(f"Detail app row {i} collision: {al1} vs {ar0}")
        c_det.fill_round_rect(46, ry + 28, 386, 5, 2, rgb565_be(26, 32, 46))
        c_det.fill_round_rect(46, ry + 28, 386 * pct // 100, 5, 2, cols[i])

    c_det.fill_round_rect(28, 274, 424, 168, 24, card_bg)
    c_det.draw_round_rect_border(28, 274, 424, 168, 24, 1, card_bd)
    tasks = [("Antigravity", rgb565_be(251, 191, 36), "重新设计 2.16 寸 AMOLED 第一二页 Bento 模块布局", 42),
             ("Claude Code", rgb565_be(52, 211, 153), "已完成 Mac 菜单栏多机 409 自动让权与热键联调", 18)]
    for i, (app, dc, title, ctx) in enumerate(tasks):
        ty = 288 + i * 74
        if i > 0:
            c_det.fill_rect(46, 354, 388, 1, rgb565_be(27, 34, 48))
        c_det.fill_circle(52, ty + 11, 5, dc)
        c_det.draw_text(f20, app, 66, ty, dc, 0)
        c_det.fill_round_rect(312, ty + 8, 58, 7, 3, rgb565_be(29, 36, 52))
        c_det.fill_round_rect(312, ty + 8, 58 * ctx // 100, 7, 3, dc)
        cx0, cx1 = c_det.draw_text(f20, f"{ctx}%", 432, ty, rgb565_be(148, 163, 184), 2)
        if 370 + 6 > cx0:
            issues.append(f"Detail task {i} ctx bar/text collision: 370 vs {cx0}")
        c_det.draw_wrapped(f20, title, 66, ty + 28, 360, 1, rgb565_be(220, 228, 240))
    c_det.draw_page_dots(1)

    # 4. Settings screen (Page 2 — worst-case longest charging + voltage header)
    c_set = SimCanvas()
    sl0, sl1 = c_set.draw_text(f20, "PIN A3F9", 68, 30, rgb565_be(104, 210, 255), 0)
    sr0, sr1 = c_set.draw_text(f20, "充电中 100% · 4.20V", 412, 30, rgb565_be(52, 211, 153), 2)
    if sl1 + 8 > sr0:
        issues.append(f"Settings header collision: PIN ends {sl1} vs battery starts {sr0}")
    names = ["多多", "银龙娘", "星狐娘", "焦糖妹", "鲸鱼娘", "银咖君"]
    for i in range(6):
        bx = 42 + (i % 3) * 134
        by = 68 + (i // 3) * 84
        sel = i == 5
        c_set.draw_round_rect_border(bx, by, 124, 76, 16, 2 if sel else 1, rgb565_be(245, 248, 255) if sel else rgb565_be(34, 40, 52))
        c_set.draw_sprite_c6s(icons[i], bx + 38, by + 2)
        c_set.draw_text(f20, names[i], bx + 62, by + 49, rgb565_be(255, 255, 255) if sel else rgb565_be(145, 156, 176), 1)
    c_set.draw_text(f20, "亮度", 46, 260, rgb565_be(145, 156, 176), 0)
    c_set.fill_round_rect(102, 268, 276, 6, 3, rgb565_be(32, 38, 50))
    c_set.fill_round_rect(102, 268, 248, 6, 3, rgb565_be(245, 248, 255))
    c_set.fill_circle(350, 271, 9, rgb565_be(255, 255, 255))
    c_set.draw_text(f20, "90%", 434, 260, rgb565_be(190, 200, 218), 2)
    c_set.draw_round_rect_border(44, 308, 124, 42, 21, 1, rgb565_be(46, 54, 68))
    c_set.draw_text(f20, "180° 关", 106, 317, rgb565_be(155, 166, 184), 1)
    c_set.draw_round_rect_border(178, 308, 134, 42, 21, 1, rgb565_be(245, 248, 255))
    c_set.draw_text(f20, "摇一摇 开", 245, 317, rgb565_be(255, 255, 255), 1)
    c_set.draw_round_rect_border(322, 308, 114, 42, 21, 1, rgb565_be(46, 54, 68))
    c_set.draw_text(f20, "配网", 379, 317, rgb565_be(155, 166, 184), 1)
    c_set.draw_round_rect_border(64, 370, 352, 46, 23, 1, rgb565_be(168, 118, 255))
    c_set.draw_text(f20, "切换到原版小智 AI（双系统）", 240, 381, rgb565_be(216, 184, 255), 1)
    c_set.draw_text(f20, "USB 已直连 Mac · 点「配网」启无线", 240, 426, rgb565_be(110, 231, 183), 1)
    c_set.draw_page_dots(2)

    # 5. Voice Overlay on top of Home
    c_voice = SimCanvas()
    c_voice.buf = list(c_home.buf)
    c_voice.fill_rect(0, 168, SCREEN_W, 312, rgb565_be(0, 0, 0), 232)
    c_voice.draw_round_rect_border(3, 3, 474, 474, 54, 3, rgb565_be(56, 189, 248), 175)
    wcols = [rgb565_be(34, 211, 238), rgb565_be(56, 189, 248), rgb565_be(99, 102, 241),
             rgb565_be(168, 85, 247), rgb565_be(99, 102, 241), rgb565_be(56, 189, 248), rgb565_be(34, 211, 238)]
    for i, bh in enumerate([16, 28, 38, 42, 34, 24, 16]):
        c_voice.fill_round_rect(186 + i * 17, 224 - bh // 2, 7, bh, 3, wcols[i])
    c_voice.draw_wrapped(f20, "「我今天用了多少 Token？」", 48, 266, 384, 1, rgb565_be(125, 211, 252))
    c_voice.draw_wrapped(f20, "你今天一共用了 2870 万 Token，约 14.2 美元。其中 Gemini 占比最高，用了 60%。", 48, 304, 384, 4, rgb565_be(248, 250, 255))

    # 6. Red-Light Approval Modal overlay on top of Home
    c_appr = SimCanvas()
    c_appr.buf = list(c_home.buf)
    c_appr.fill_rect(0, 0, SCREEN_W, SCREEN_H, rgb565_be(0, 0, 0), 236)
    c_appr.fill_round_rect(32, 64, 416, 352, 28, rgb565_be(14, 18, 26))
    c_appr.draw_round_rect_border(32, 64, 416, 352, 28, 2, rgb565_be(251, 113, 133))
    c_appr.fill_circle(54, 95, 6, rgb565_be(251, 113, 133))
    c_appr.draw_text(f20, "Claude Code", 68, 84, rgb565_be(251, 113, 133), 0)
    c_appr.fill_round_rect(346, 80, 84, 28, 14, rgb565_be(56, 18, 28))
    c_appr.draw_text(f20, "待确认", 388, 83, rgb565_be(253, 164, 175), 1)
    c_appr.draw_wrapped(f20, "等待权限审批 (Bash: git push origin main)", 52, 120, 376, 1, rgb565_be(253, 224, 71))
    c_appr.fill_rect(52, 152, 376, 1, rgb565_be(30, 38, 54))
    c_appr.draw_wrapped(f20, "重构自动化发布脚本并同步推送到 GitHub 主分支", 52, 164, 376, 2, rgb565_be(241, 245, 249))
    c_appr.fill_round_rect(50, 244, 380, 58, 20, rgb565_be(16, 148, 102))
    c_appr.draw_round_rect_border(50, 244, 380, 58, 20, 1, rgb565_be(110, 231, 183))
    c_appr.draw_text(f20, "✓ 允许 / 确认执行", 240, 261, rgb565_be(255, 255, 255), 1)
    c_appr.fill_round_rect(50, 318, 182, 50, 18, rgb565_be(56, 18, 28))
    c_appr.draw_round_rect_border(50, 318, 182, 50, 18, 1, rgb565_be(251, 113, 133))
    c_appr.draw_text(f20, "✕ 拒绝", 141, 331, rgb565_be(253, 164, 175), 1)
    c_appr.fill_round_rect(248, 318, 182, 50, 18, rgb565_be(23, 30, 44))
    c_appr.draw_round_rect_border(248, 318, 182, 50, 18, 1, rgb565_be(78, 92, 116))
    c_appr.draw_text(f20, "切到 Mac", 339, 331, rgb565_be(226, 232, 240), 1)
    c_appr.draw_text(f20, "点空白处可先收起", 240, 384, rgb565_be(100, 116, 139), 1)

    screens = [
        ("1_Portal", c_portal),
        ("2_Home", c_home),
        ("3_Detail", c_det),
        ("4_Settings", c_set),
        ("5_Voice", c_voice),
        ("6_Approval", c_appr),
    ]

    sheet = Image.new("RGB", (480 * 3 + 40, 480 * 2 + 30), (14, 16, 22))
    for idx, (name, cv) in enumerate(screens):
        im = cv.to_image(show_bezel=True)
        im.save(os.path.join(OUT_DIR, f"selfcheck_{name}.png"))
        col, row = idx % 3, idx // 3
        sheet.paste(im, (10 + col * 490, 10 + row * 490))
        if cv.overflows:
            issues.extend([f"{name} overflow: {o}" for o in cv.overflows])

    sheet_path = os.path.join(OUT_DIR, "selfcheck_all.png")
    sheet.save(sheet_path)
    print(f"[SelfCheck] Rendered 5 pixel-exact 480x480 screens -> {sheet_path}")

    for f in (f20, n32, n44, n56):
        if f.missing:
            issues.append(f"Missing glyphs in {f.name}: {sorted(set(f.missing))}")

    if issues:
        print("[SelfCheck] FAILED with issues:", file=sys.stderr)
        for it in issues:
            print("  -", it, file=sys.stderr)
        sys.exit(1)

    print("[SelfCheck] ALL CHECKS PASSED (0 missing glyphs, 0 overflows, 0 header collisions)!")


if __name__ == "__main__":
    main()
