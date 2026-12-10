#!/usr/bin/env python3
"""
Convert AINotchIsland macOS PNG mascot sprites & macOS Hiragino Sans GB Chinese labels
into compact, fast-loading ESP32-S3 LittleFS assets:
  - /sprites/<name>.zsp : 8-byte header ("ZSP1", u16 w, u16 h) + zlib(RGB565_LE + A8)
  - /labels/<key>.a8    : 4-byte header (u16 w, u16 h) + raw 8-bit anti-aliased alpha mask
"""
import argparse
import glob
import os
import struct
import zlib
from PIL import Image, ImageDraw, ImageEnhance, ImageFont

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
ESP32_DIR = os.path.dirname(SCRIPT_DIR)
REPO_DIR = os.path.dirname(ESP32_DIR)
SRC_DIR = os.path.join(REPO_DIR, "Sources", "AITrafficLightApp", "Resources")
OUT_SPRITES = os.path.join(ESP32_DIR, "data", "sprites")
OUT_MINI = os.path.join(ESP32_DIR, "data", "mini")
OUT_LABELS = os.path.join(ESP32_DIR, "data", "labels")

SPRITE_SIZE = 168  # Large hero 168x168
MINI_SIZE = 54     # Crisp Lanczos mini-mascot for top-right 60x60 corner badge


def convert_sprite(src_path: str, dst_path: str, size: int = SPRITE_SIZE) -> int:
    im = Image.open(src_path).convert("RGBA")
    # Boost vibrancy & contrast slightly to compensate for TFT LCD backlight washout
    rgb_im = im.convert("RGB")
    rgb_im = ImageEnhance.Color(rgb_im).enhance(1.18)
    rgb_im = ImageEnhance.Contrast(rgb_im).enhance(1.12)
    r_ch, g_ch, b_ch = rgb_im.split()
    _, _, _, a_ch = im.split()
    im = Image.merge("RGBA", (r_ch, g_ch, b_ch, a_ch))

    # Premultiply RGB by A before Lanczos resize, then unpremultiply after resize
    px_rgba = im.load()
    w0, h0 = im.size
    prem = Image.new("RGBA", (w0, h0))
    px_p = prem.load()
    for y in range(h0):
        for x in range(w0):
            rv, gv, bv, av = px_rgba[x, y]
            if av == 0:
                px_p[x, y] = (0, 0, 0, 0)
            else:
                px_p[x, y] = (
                    (rv * av + 127) // 255,
                    (gv * av + 127) // 255,
                    (bv * av + 127) // 255,
                    av,
                )

    resized = prem.resize((size, size), Image.Resampling.LANCZOS)
    px = resized.load()

    raw = bytearray(size * size * 3)
    idx = 0
    for y in range(size):
        for x in range(size):
            rp, gp, bp, av = px[x, y]
            if av < 6:
                raw[idx] = 0
                raw[idx + 1] = 0
                raw[idx + 2] = 0
            else:
                # Un-premultiply back to straight RGB for crisp alpha blending on ESP32
                rv = min(255, (rp * 255 + av // 2) // av)
                gv = min(255, (gp * 255 + av // 2) // av)
                bv = min(255, (bp * 255 + av // 2) // av)
                rgb565 = ((rv & 0xF8) << 8) | ((gv & 0xFC) << 3) | (bv >> 3)
                raw[idx] = rgb565 & 0xFF
                raw[idx + 1] = (rgb565 >> 8) & 0xFF
                raw[idx + 2] = av
            idx += 3

    compressed = zlib.compress(bytes(raw), level=9)
    header = struct.pack("<4sHH", b"ZSP1", size, size)
    with open(dst_path, "wb") as f:
        f.write(header)
        f.write(compressed)
    return len(header) + len(compressed)


def find_chinese_font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    candidates = [
        ("/System/Library/Fonts/Hiragino Sans GB.ttc", 1 if bold else 0),
        ("/System/Library/Fonts/STHeiti Medium.ttc", 0),
        ("/System/Library/Fonts/STHeiti Light.ttc", 0),
    ]
    for path, index in candidates:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size=size, index=index)
            except Exception:
                try:
                    return ImageFont.truetype(path, size=size, index=0)
                except Exception:
                    pass
    return ImageFont.load_default()


def find_rounded_digit_font(size: int) -> ImageFont.FreeTypeFont:
    candidates = [
        ("/System/Library/Fonts/SFNSRounded.ttf", 0),
        ("/System/Library/Fonts/Supplemental/Arial Rounded Bold.ttf", 0),
        ("/System/Library/Fonts/Hiragino Sans GB.ttc", 1),
        ("/System/Library/Fonts/HelveticaNeue.ttc", 1),
    ]
    for path, index in candidates:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size=size, index=index)
            except Exception:
                try:
                    return ImageFont.truetype(path, size=size, index=0)
                except Exception:
                    pass
    return find_chinese_font(size, bold=True)


def render_digit_a8(text: str, font_size: int, dst_path: str) -> int:
    font = find_rounded_digit_font(font_size)
    tmp = Image.new("L", (120, 120), 0)
    draw = ImageDraw.Draw(tmp)
    bbox = draw.textbbox((0, 0), text, font=font)
    tw = max(1, bbox[2] - bbox[0])
    th = max(1, bbox[3] - bbox[1])
    pad = 2
    img = Image.new("L", (tw + pad * 2, th + pad * 2), 0)
    d2 = ImageDraw.Draw(img)
    # Subtle 1px faux-bold thickening on SF Rounded so it matches macOS .heavy weight inside bulbs
    x0 = pad - bbox[0]
    y0 = pad - bbox[1]
    d2.text((x0, y0), text, fill=255, font=font)
    d2.text((x0 + 1, y0), text, fill=255, font=font)
    w, h = img.size
    data = struct.pack("<HH", w, h) + img.tobytes()
    with open(dst_path, "wb") as f:
        f.write(data)
    return len(data)


def render_label_a8(text: str, font_size: int, bold: bool, dst_path: str) -> int:
    font = find_chinese_font(font_size, bold=bold)
    tmp = Image.new("L", (400, 100), 0)
    draw = ImageDraw.Draw(tmp)
    bbox = draw.textbbox((0, 0), text, font=font)
    tw = max(1, bbox[2] - bbox[0])
    th = max(1, bbox[3] - bbox[1])
    pad = 2
    img = Image.new("L", (tw + pad * 2, th + pad * 2), 0)
    d2 = ImageDraw.Draw(img)
    d2.text((pad - bbox[0], pad - bbox[1]), text, fill=255, font=font)
    w, h = img.size
    data = struct.pack("<HH", w, h) + img.tobytes()
    with open(dst_path, "wb") as f:
        f.write(data)
    return len(data)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--labels-only", action="store_true", help="Only regenerate Chinese .a8 labels")
    parser.add_argument("--mini-and-labels", action="store_true", help="Regenerate 54x54 mini mascots and Chinese .a8 labels")
    args = parser.parse_args()

    os.makedirs(OUT_SPRITES, exist_ok=True)
    os.makedirs(OUT_MINI, exist_ok=True)
    os.makedirs(OUT_LABELS, exist_ok=True)

    total_sprite_bytes = 0
    if not args.labels_only and not args.mini_and_labels:
        for old in glob.glob(os.path.join(OUT_SPRITES, "*")):
            os.remove(old)
        pngs = sorted(glob.glob(os.path.join(SRC_DIR, "*.png")))
        for p in pngs:
            stem = os.path.splitext(os.path.basename(p))[0]
            dst = os.path.join(OUT_SPRITES, f"{stem}.zsp")
            sz = convert_sprite(p, dst, SPRITE_SIZE)
            total_sprite_bytes += sz
        print(f"Converted {len(pngs)} sprites -> {total_sprite_bytes / 1024:.1f} KB total ({SPRITE_SIZE}x{SPRITE_SIZE} ZSP1)")
    else:
        for existing in glob.glob(os.path.join(OUT_SPRITES, "*.zsp")):
            total_sprite_bytes += os.path.getsize(existing)
        print(f"Kept existing hero sprites -> {total_sprite_bytes / 1024:.1f} KB total")

    total_mini_bytes = 0
    if not args.labels_only:
        for old in glob.glob(os.path.join(OUT_MINI, "*")):
            os.remove(old)
        pngs = sorted(glob.glob(os.path.join(SRC_DIR, "*.png")))
        for p in pngs:
            stem = os.path.splitext(os.path.basename(p))[0]
            dst = os.path.join(OUT_MINI, f"{stem}.zsp")
            sz = convert_sprite(p, dst, MINI_SIZE)
            total_mini_bytes += sz
        print(f"Converted {len(pngs)} mini mascots -> {total_mini_bytes / 1024:.1f} KB total ({MINI_SIZE}x{MINI_SIZE} ZSP1)")
    else:
        for existing in glob.glob(os.path.join(OUT_MINI, "*.zsp")):
            total_mini_bytes += os.path.getsize(existing)

    for old in glob.glob(os.path.join(OUT_LABELS, "*")):
        os.remove(old)

    # Crisp Chinese UI labels rendered via macOS Hiragino Sans GB
    labels = {
        # 6 skin names
        "skin_minimalCat": ("多多", 18, True),
        "skin_pixelPet": ("银龙娘", 18, True),
        "skin_mochiGhost": ("星狐娘", 18, True),
        "skin_appleAura": ("焦糖妹", 18, True),
        "skin_deepseekWhale": ("鲸鱼娘", 18, True),
        "skin_silverCoffee": ("银咖君", 18, True),
        # Mood badges (compact)
        "mood_idle": ("待机", 14, True),
        "mood_working": ("干活", 14, True),
        "mood_done": ("完成", 14, True),
        "mood_attention": ("暂停", 14, True),
        "mood_offline": ("待机", 14, True),
        # ZhiIsle-style coffee status badges
        "sc_mood_idle": ("静置", 14, True),
        "sc_mood_working": ("冲泡", 14, True),
        "sc_mood_done": ("满杯", 14, True),
        "sc_mood_attention": ("停冲", 14, True),
        # 3-row minimalist coffee-themed traffic-light titles (matching SilverCoffee)
        "row_attention": ("停冲", 12, True),
        "row_working": ("冲泡", 12, True),
        "row_done": ("满杯", 12, True),
        "row_none": ("静置", 12, False),
        "row_none_work": ("待冲", 12, False),
        "row_none_done": ("空杯", 12, False),
        # Pairing & status labels
        "pair_label": ("配对码", 13, True),
        "portal_title": ("WiFi 配网模式", 16, True),
        "portal_hint": ("扫码或连热点", 12, False),
        "wifi_connecting": ("正在连接 WiFi...", 13, False),
        "brand_title": ("AI 灵动岛", 14, True),
        # Landscape Proposal B usage & status pill labels
        "today_usage": ("今日用量", 12, True),
        "waiting_usage": ("等待今日用量", 12, False),
        "brand_qwen": ("千问", 11, True),
        "pill_idle": ("静置中", 12, True),
        "pill_working": ("冲泡中", 12, True),
        "pill_done": ("满杯啦", 12, True),
        "pill_attention": ("停冲中", 12, True),
    }
    total_label_bytes = 0
    for key, (text, sz, bold) in labels.items():
        dst = os.path.join(OUT_LABELS, f"{key}.a8")
        total_label_bytes += render_label_a8(text, sz, bold, dst)
    # Crisp SF Rounded heavy digits 0-9 for inside the glowing traffic-light bulbs (18pt fits r=16.5 landscape bulbs)
    for d in range(10):
        dst = os.path.join(OUT_LABELS, f"digit_{d}.a8")
        total_label_bytes += render_digit_a8(str(d), 18, dst)
    print(f"Rendered {len(labels) + 10} labels & digits -> {total_label_bytes / 1024:.1f} KB total")
    print(f"Grand total LittleFS payload: {(total_sprite_bytes + total_mini_bytes + total_label_bytes) / 1024:.1f} KB")


if __name__ == "__main__":
    main()
