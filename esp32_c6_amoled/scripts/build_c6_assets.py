#!/usr/bin/env python3
"""
Build zero-PSRAM Swiss Minimalist assets + 3MB LittleFS image ('storage' @ 0xC20000)
for Waveshare ESP32-C6-Touch-AMOLED-2.16 (480x480 Square AMOLED).

Outputs into esp32_c6_amoled/data/:
  - /sprites/<name>.c6s : 84x84 row-indexed RLE RGB565_LE+Alpha8 sprites (ultra-fast, ~8KB/frame)
  - /icons/<prefix>.c6s : 48x48 mini icons for skin picker
  - /font20.bf4         : 22px 4-bit anti-aliased PingFang SC Medium + AMOLED gamma boost
                          (ASCII + full CJK punct + all 6,763 GB2312 L1+L2 + auto-scraped src/ chars)
  - /num32.bf4          : 30px 4-bit anti-aliased Helvetica Neue Bold (clock, cost, counts)
  - /num82.bf4          : 82px 4-bit anti-aliased Helvetica Neue Bold (hero Token counter)

Includes built-in self-check assertions:
  1. Zero missing or empty glyphs across ALL UI strings in esp32_c6_amoled/src/
  2. Every Flash font glyph strictly <= FontBF4::kMaxFlashGlyphBytes (420 B)
  3. LittleFS readback verification of every packed asset header (BF4\\0 / C6S1)
"""
import glob
import math
import os
import re
import struct
import sys
from PIL import Image, ImageDraw, ImageEnhance, ImageFilter, ImageFont
from littlefs import LittleFS

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
PROJ_DIR = os.path.dirname(SCRIPT_DIR)
REPO_DIR = os.path.dirname(PROJ_DIR)
SRC_SPRITES_DIR = os.path.join(REPO_DIR, "Sources", "AITrafficLightApp", "Resources")
DATA_DIR = os.path.join(PROJ_DIR, "data")

BLOCK_SIZE = 4096
PARTITION_SIZE = 0x300000  # 3MB 'storage' partition at 0xC20000
BLOCK_COUNT = PARTITION_SIZE // BLOCK_SIZE  # 768 blocks
MAX_FLASH_GLYPH_BYTES = 420  # Must match FontBF4::kMaxFlashGlyphBytes in src/assets_c6.h


def encode_rgba_image_to_c6s(im: Image.Image, dst_path: str, size: int) -> int:
    w0, h0 = im.size
    px0 = im.load()
    prem = Image.new("RGBA", (w0, h0))
    pxp = prem.load()
    for y in range(h0):
        for x in range(w0):
            rv, gv, bv, av = px0[x, y]
            if av == 0:
                pxp[x, y] = (0, 0, 0, 0)
            else:
                pxp[x, y] = (
                    (rv * av + 127) // 255,
                    (gv * av + 127) // 255,
                    (bv * av + 127) // 255,
                    av,
                )

    resized = prem.resize((size, size), Image.Resampling.LANCZOS) if (w0 != size or h0 != size) else prem
    px = resized.load()

    row_offsets = []
    payload = bytearray()
    for y in range(size):
        row_offsets.append(len(payload))
        x = 0
        while x < size:
            t_start = x
            while x < size and px[x, y][3] < 10 and (x - t_start) < 128:
                x += 1
            if x > t_start:
                payload.append((x - t_start) - 1)
                continue

            v_start = x
            while x < size and px[x, y][3] >= 10 and (x - v_start) < 128:
                x += 1
            count = x - v_start
            payload.append(0x80 | (count - 1))
            for xi in range(v_start, x):
                rp, gp, bp, av = px[xi, y]
                rv = min(255, (rp * 255 + av // 2) // av)
                gv = min(255, (gp * 255 + av // 2) // av)
                bv = min(255, (bp * 255 + av // 2) // av)
                rgb565 = ((rv & 0xF8) << 8) | ((gv & 0xFC) << 3) | (bv >> 3)
                payload.append(rgb565 & 0xFF)
                payload.append((rgb565 >> 8) & 0xFF)
                payload.append(av)

    hdr = struct.pack("<4sHH", b"C6S1", size, size)
    row_tbl = struct.pack(f"<{size}I", *row_offsets)
    out_bytes = hdr + row_tbl + bytes(payload)
    with open(dst_path, "wb") as f:
        f.write(out_bytes)
    return len(out_bytes)


def encode_c6s_sprite(src_path: str, dst_path: str, size: int, sat_boost: float = 1.10, contrast_boost: float = 1.05) -> int:
    im = Image.open(src_path).convert("RGBA")
    if sat_boost != 1.0 or contrast_boost != 1.0:
        rgb = im.convert("RGB")
        if sat_boost != 1.0:
            rgb = ImageEnhance.Color(rgb).enhance(sat_boost)
        if contrast_boost != 1.0:
            rgb = ImageEnhance.Contrast(rgb).enhance(contrast_boost)
        r_c, g_c, b_c = rgb.split()
        _, _, _, a_c = im.split()
        im = Image.merge("RGBA", (r_c, g_c, b_c, a_c))
    return encode_rgba_image_to_c6s(im, dst_path, size)


def _draw_bezier_stroke(
    draw: ImageDraw.ImageDraw,
    p0: tuple[float, float],
    c1: tuple[float, float],
    c2: tuple[float, float],
    p1: tuple[float, float],
    width: float,
    color: tuple[int, int, int, int],
    steps: int = 24,
) -> None:
    pts = []
    for i in range(steps + 1):
        t = i / steps
        mt = 1.0 - t
        x = mt**3 * p0[0] + 3 * mt**2 * t * c1[0] + 3 * mt * t**2 * c2[0] + t**3 * p1[0]
        y = mt**3 * p0[1] + 3 * mt**2 * t * c1[1] + 3 * mt * t**2 * c2[1] + t**3 * p1[1]
        pts.append((x, y))
    r = max(1.0, width * 0.5)
    for i in range(len(pts) - 1):
        draw.line([pts[i], pts[i + 1]], fill=color, width=max(1, int(round(width))))
    for pt in (pts[0], pts[-1]):
        draw.ellipse([pt[0] - r, pt[1] - r, pt[0] + r, pt[1] + r], fill=color)


def _draw_four_point_star(
    draw: ImageDraw.ImageDraw,
    cx: float,
    cy: float,
    radius: float,
    color: tuple[int, int, int, int],
) -> None:
    inner = radius * 0.28
    pts = [
        (cx, cy - radius),
        (cx + inner, cy - inner),
        (cx + radius, cy),
        (cx + inner, cy + inner),
        (cx, cy + radius),
        (cx - inner, cy + inner),
        (cx - radius, cy),
        (cx - inner, cy - inner),
    ]
    draw.polygon(pts, fill=color)


def render_artisan_coffee_cup_image(mood: str, phase_idx: int, size: int) -> Image.Image:
    """
    4x supersampled renderer faithfully matching Mac ZhiIsle's `drawArtisanCoffeeCup`:
    pure-white specialty takeaway cup, matte espresso/semantic heat sleeve, center badge,
    2-tier white sip lid, grounding hairline, soft mood backlight, and state-specific cues.
    """
    ss = 4
    S = size * ss
    u = S / 34.0  # slightly fuller framing inside 84x84 AMOLED stage
    t = phase_idx * 0.25  # 0.0, 0.25, 0.50, 0.75 loop phase

    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))

    cx = S * 0.50
    cy = S * 0.55

    # Restrained motion matching Mac ZhiIsle
    rattle_deg = 0.0
    rattle_x = 0.0
    bob_y = 0.0
    if mood == "working":
        bob_y = math.sin(t * 2.0 * math.pi) * 0.45 * u
    elif mood == "attention":
        rattle_seq = (-3.2, 3.2, -1.8, 0.0)
        shift_seq = (-0.8, 0.8, -0.45, 0.0)
        rattle_deg = rattle_seq[phase_idx & 3]
        rattle_x = shift_seq[phase_idx & 3] * u
    elif mood == "done":
        bob_y = math.sin(t * 2.0 * math.pi) * 0.50 * u

    # 1. Soft radial mood backlight behind cup
    glow_layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow_layer)
    if mood == "idle":
        gcol = (220, 228, 240, 22)
    elif mood == "working":
        gcol = (255, 220, 155, 58)
    elif mood == "attention":
        gcol = (255, 92, 98, 72)
    else:  # done
        gcol = (72, 228, 158, 66)
    gr = S * 0.34
    gd.ellipse([cx - gr, cy - gr * 0.85, cx + gr, cy + gr * 0.85], fill=gcol)
    glow_layer = glow_layer.filter(ImageFilter.GaussianBlur(radius=S * 0.085))
    img = Image.alpha_composite(img, glow_layer)

    cup_cx = cx + rattle_x
    cup_cy = cy + 2.0 * u + bob_y
    top_w = 14.4 * u
    bot_w = 10.2 * u
    body_h = 13.8 * u
    rim_y = cup_cy - body_h * 0.5
    base_y = cup_cy + body_h * 0.5
    lid_top_y = rim_y - 1.1 * u

    # 2. Grounding minimalist hairline beneath cup
    base_draw = ImageDraw.Draw(img)
    line_a = 62 if mood == "idle" else 108
    base_draw.line(
        [(cx - 8.2 * u, base_y + 1.8 * u), (cx + 8.2 * u, base_y + 1.8 * u)],
        fill=(255, 255, 255, line_a),
        width=max(2, int(round(1.05 * u))),
    )

    # 3. Cup body + sleeve + badge + 2-tier lid on its own layer (so attention rattle rotates cleanly)
    cup_layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    body_poly = [
        (cup_cx - top_w * 0.5, rim_y + 2.4 * u),
        (cup_cx + top_w * 0.5, rim_y + 2.4 * u),
        (cup_cx + bot_w * 0.5, base_y),
        (cup_cx - bot_w * 0.5, base_y),
    ]
    body_mask = Image.new("L", (S, S), 0)
    ImageDraw.Draw(body_mask).polygon(body_poly, fill=255)

    # Horizontal cylindrical gradient for pure-white specialty paper cup
    grad_cup = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    gpx = grad_cup.load()
    x_min = max(0, int(cup_cx - top_w * 0.55))
    x_max = min(S, int(cup_cx + top_w * 0.55) + 1)
    y_min = max(0, int(rim_y + 2.0 * u))
    y_max = min(S, int(base_y) + 2)
    if mood == "idle":
        pl, pr = (165, 168, 174), (118, 122, 128)
        cup_alpha = 205
    else:
        pl, pr = (252, 252, 249), (218, 218, 215)
        cup_alpha = 255
    span = max(1.0, top_w)
    for y in range(y_min, y_max):
        for x in range(x_min, x_max):
            f = max(0.0, min(1.0, (x - (cup_cx - top_w * 0.5)) / span))
            rv = int(pl[0] + (pr[0] - pl[0]) * f)
            gv = int(pl[1] + (pr[1] - pl[1]) * f)
            bv = int(pl[2] + (pr[2] - pl[2]) * f)
            gpx[x, y] = (rv, gv, bv, cup_alpha)

    # Left cylindrical paper specular sheen
    sheen_layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    sd = ImageDraw.Draw(sheen_layer)
    sd.rectangle(
        [cup_cx - top_w * 0.36, rim_y + 2.4 * u, cup_cx - top_w * 0.36 + 2.1 * u, base_y],
        fill=(255, 255, 255, 32 if mood == "idle" else 108),
    )
    grad_cup = Image.alpha_composite(grad_cup, sheen_layer)

    # Matte espresso / semantic heat sleeve band
    sy0 = rim_y + 5.6 * u
    sy1 = base_y - 2.6 * u
    sleeve_img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    spx = sleeve_img.load()
    if mood == "idle":
        sl, sr, sa = (68, 70, 74), (48, 50, 54), 210
    elif mood == "working":
        sl, sr, sa = (88, 72, 58), (56, 46, 38), 248
    elif mood == "attention":
        sl, sr, sa = (104, 54, 60), (66, 36, 42), 248
    else:  # done
        sl, sr, sa = (92, 82, 66), (60, 54, 44), 248
    for y in range(max(0, int(sy0)), min(S, int(sy1) + 1)):
        for x in range(x_min, x_max):
            f = max(0.0, min(1.0, (x - (cup_cx - top_w * 0.5)) / span))
            spx[x, y] = (
                int(sl[0] + (sr[0] - sl[0]) * f),
                int(sl[1] + (sr[1] - sl[1]) * f),
                int(sl[2] + (sr[2] - sl[2]) * f),
                sa,
            )
    sdraw = ImageDraw.Draw(sleeve_img)
    # Sleeve top highlight rim
    sdraw.line(
        [(cup_cx - top_w * 0.55, sy0 + 0.35 * u), (cup_cx + top_w * 0.55, sy0 + 0.35 * u)],
        fill=(255, 255, 255, 34 if mood == "idle" else 56),
        width=max(1, int(round(0.65 * u))),
    )

    # Center status emblem dot on sleeve
    badge_pulse = 1.0 + (0.10 * math.sin(t * 2.0 * math.pi) if mood in ("working", "attention") else 0.0)
    badge_r = 1.42 * u * badge_pulse
    badge_y = (sy0 + sy1) * 0.5
    if mood == "idle":
        bcol = (230, 234, 242, 86)
    elif mood == "working":
        bcol = (252, 198, 102, 250)
    elif mood == "attention":
        bcol = (255, 102, 108, 255)
    else:  # done
        bcol = (78, 236, 162, 250)

    if mood != "idle":
        sdraw.ellipse(
            [cup_cx - badge_r * 1.75, badge_y - badge_r * 1.75, cup_cx + badge_r * 1.75, badge_y + badge_r * 1.75],
            fill=(bcol[0], bcol[1], bcol[2], 42),
        )
    sdraw.ellipse(
        [cup_cx - badge_r, badge_y - badge_r, cup_cx + badge_r, badge_y + badge_r],
        fill=bcol,
    )

    grad_cup = Image.alpha_composite(grad_cup, sleeve_img)

    # Soft champagne-gold diagonal specular shimmer sweep on done
    if mood == "done":
        sp = (phase_idx + 0.5) / 4.0
        band_cx = (cup_cx - top_w * 0.85) + sp * (top_w * 1.7)
        band_w = top_w * 0.28
        shimmer_a = int(round(62 * math.sin(sp * math.pi)))
        if shimmer_a > 4:
            shimmer_layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
            shd = ImageDraw.Draw(shimmer_layer)
            shimmer_poly = [
                (band_cx - band_w * 0.5 + 3.0 * u, rim_y),
                (band_cx + band_w * 0.5 + 3.0 * u, rim_y),
                (band_cx + band_w * 0.5 - 3.0 * u, base_y),
                (band_cx - band_w * 0.5 - 3.0 * u, base_y),
            ]
            shd.polygon(shimmer_poly, fill=(255, 248, 218, shimmer_a))
            shimmer_layer = shimmer_layer.filter(ImageFilter.GaussianBlur(radius=1.2 * u))
            grad_cup = Image.alpha_composite(grad_cup, shimmer_layer)

    cup_layer.paste(grad_cup, (0, 0), body_mask)

    # 2-tier pure-white overhanging sip lid
    cd = ImageDraw.Draw(cup_layer)
    lid_fill_a = (196, 198, 204, 218) if mood == "idle" else (255, 255, 255, 255)
    lid_fill_b = (182, 185, 192, 212) if mood == "idle" else (240, 242, 244, 255)
    lid_base = [
        cup_cx - (top_w * 0.5 + 1.2 * u),
        rim_y + 0.7 * u,
        cup_cx + (top_w * 0.5 + 1.2 * u),
        rim_y + 2.8 * u,
    ]
    cd.rounded_rectangle(lid_base, radius=0.9 * u, fill=lid_fill_b)
    lid_top = [
        cup_cx - (top_w * 0.5 - 0.4 * u),
        lid_top_y,
        cup_cx + (top_w * 0.5 - 0.4 * u),
        lid_top_y + 2.0 * u,
    ]
    cd.rounded_rectangle(lid_top, radius=0.85 * u, fill=lid_fill_a)
    # Shadow seam under lid overhang
    cd.line(
        [(cup_cx - top_w * 0.5, rim_y + 2.9 * u), (cup_cx + top_w * 0.5, rim_y + 2.9 * u)],
        fill=(0, 0, 0, 55 if mood == "idle" else 76),
        width=max(2, int(round(0.75 * u))),
    )

    if abs(rattle_deg) > 0.01:
        cup_layer = cup_layer.rotate(
            -rattle_deg,
            resample=Image.Resampling.BICUBIC,
            center=(cup_cx, base_y),
        )
    img = Image.alpha_composite(img, cup_layer)

    # 4. State-specific steam & accent cues above lid
    cue_layer = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    qd = ImageDraw.Draw(cue_layer)
    if mood == "working":
        for idx in range(3):
            offset = (idx - 1) * 3.6 * u
            rise = (t + idx * 0.333) % 1.0
            phase = t * 2.0 * math.pi + idx * 1.15
            sx = cup_cx + offset
            y0 = lid_top_y - 1.3 * u - rise * 2.2 * u
            curl_h = (5.8 + (1.7 if idx == 1 else 0.0)) * u * (0.78 + 0.22 * math.sin(rise * math.pi))
            y1 = y0 - curl_h
            bell = math.sin(rise * math.pi) ** 1.25
            alpha = int(round(255 * bell * (0.58 + 0.28 * (0.5 + 0.5 * math.sin(phase)))))
            if alpha > 8:
                _draw_bezier_stroke(
                    qd,
                    (sx, y0),
                    (sx - 1.45 * u, y0 - curl_h * 0.36),
                    (sx + 1.45 * u, y0 - curl_h * 0.72),
                    (sx + math.sin(phase) * 1.25 * u, y1),
                    width=1.22 * u,
                    color=(255, 255, 255, min(255, alpha)),
                )
    elif mood == "attention":
        phase = t * 2.0 * math.pi
        sx = cup_cx - 1.2 * u
        _draw_bezier_stroke(
            qd,
            (sx, lid_top_y - 1.4 * u),
            (sx - 1.35 * u, lid_top_y - 3.6 * u),
            (sx + 1.35 * u, lid_top_y - 5.6 * u),
            (sx + math.sin(phase) * 1.15 * u, lid_top_y - 7.6 * u),
            width=1.20 * u,
            color=(255, 194, 190, 178),
        )
        dot_cx = cup_cx + top_w * 0.56
        dot_cy = lid_top_y - 3.0 * u
        pulse = (1.14, 1.0, 1.08, 0.96)[phase_idx & 3]
        dot_r = 1.95 * u * pulse
        ring_cycle = (phase_idx + 0.3) / 4.0
        ring_r = dot_r * (1.0 + ring_cycle * 2.0)
        ring_a = int(round(((1.0 - ring_cycle) ** 1.6) * 145))
        if ring_a > 6:
            qd.ellipse(
                [dot_cx - ring_r, dot_cy - ring_r, dot_cx + ring_r, dot_cy + ring_r],
                outline=(255, 92, 98, ring_a),
                width=max(2, int(round(0.85 * u))),
            )
        qd.ellipse(
            [dot_cx - dot_r * 1.65, dot_cy - dot_r * 1.65, dot_cx + dot_r * 1.65, dot_cy + dot_r * 1.65],
            fill=(255, 86, 92, 54),
        )
        qd.ellipse(
            [dot_cx - dot_r, dot_cy - dot_r, dot_cx + dot_r, dot_cy + dot_r],
            fill=(255, 92, 98, 255),
        )
    elif mood == "done":
        for idx in range(2):
            sx = cup_cx + (-2.4 if idx == 0 else 2.4) * u
            phase = t * 2.0 * math.pi + idx * 1.3
            _draw_bezier_stroke(
                qd,
                (sx, lid_top_y - 1.3 * u),
                (sx - 1.05 * u, lid_top_y - 3.3 * u),
                (sx + 1.05 * u, lid_top_y - 5.2 * u),
                (sx + math.sin(phase) * 1.0 * u, lid_top_y - 7.0 * u),
                width=1.15 * u,
                color=(255, 255, 255, 165),
            )
        s1 = (1.0, 0.72, 0.88, 1.12)[phase_idx & 3]
        s2 = (0.76, 1.12, 0.92, 0.70)[phase_idx & 3]
        _draw_four_point_star(qd, cup_cx - 8.4 * u, lid_top_y - 3.0 * u, 2.7 * u * s1, (255, 224, 132, 245))
        _draw_four_point_star(qd, cup_cx + 8.8 * u, lid_top_y - 4.4 * u, 2.5 * u * s2, (82, 232, 164, 245))

    img = Image.alpha_composite(img, cue_layer)
    return img


def find_pingfang_path() -> str | None:
    direct = "/System/Library/Fonts/PingFang.ttc"
    if os.path.exists(direct):
        return direct
    for pattern in (
        "/System/Library/AssetsV2/com_apple_MobileAsset_Font*/**/*.asset/AssetData/PingFang.ttc",
        "/System/Library/AssetsV2/*Font*/*/AssetData/PingFang.ttc",
    ):
        matches = sorted(glob.glob(pattern, recursive=True))
        if matches:
            return matches[-1]
    return None


def render_glyph_raw(font: ImageFont.FreeTypeFont, ch: str) -> tuple[bytes | None, tuple[int, int, int, int]]:
    scratch = Image.new("L", (120, 120), 0)
    bb = ImageDraw.Draw(scratch).textbbox((0, 0), ch, font=font)
    gw, gh = max(0, bb[2] - bb[0]), max(0, bb[3] - bb[1])
    if gw == 0 or gh == 0 or gw > 140 or gh > 140:
        return None, bb
    img = Image.new("L", (gw, gh), 0)
    ImageDraw.Draw(img).text((-bb[0], -bb[1]), ch, fill=255, font=font)
    return img.tobytes(), bb


def load_zh_font_chain(size: int) -> list[tuple[str, ImageFont.FreeTypeFont, int, bytes | None]]:
    """Return ordered list of (name, FreeTypeFont, ref_y0, notdef_bytes) with PingFang SC Medium first + real symbol fallbacks."""
    candidates: list[tuple[str, str, int]] = []
    pf = find_pingfang_path()
    if pf:
        candidates.append(("PingFang SC Medium", pf, 7))
    candidates += [
        ("SFNS", "/System/Library/Fonts/SFNS.ttf", 0),
        ("Arial Unicode", "/System/Library/Fonts/Supplemental/Arial Unicode.ttf", 0),
        ("ZapfDingbats", "/System/Library/Fonts/ZapfDingbats.ttf", 0),
        ("Hiragino Sans GB W6", "/System/Library/Fonts/Hiragino Sans GB.ttc", 2),
        ("STHeiti Medium SC", "/System/Library/Fonts/STHeiti Medium.ttc", 1),
    ]
    chain = []
    scratch = Image.new("L", (size * 3, size * 3), 0)
    draw = ImageDraw.Draw(scratch)
    for label, path, idx in candidates:
        if not os.path.exists(path):
            continue
        try:
            f = ImageFont.truetype(path, size=size, index=idx)
            ref_ch = "中" if label in ("PingFang SC Medium", "Arial Unicode", "Hiragino Sans GB W6", "STHeiti Medium SC") else "H"
            bb = draw.textbbox((0, 0), ref_ch, font=f)
            ref_y0 = bb[1] if (bb[3] > bb[1]) else 0
            notdef_raw, _ = render_glyph_raw(f, "\uFFFF")
            chain.append((label, f, ref_y0, notdef_raw))
        except Exception:
            pass
    if not chain:
        chain.append(("default", ImageFont.load_default(), 0, None))
    return chain


def load_latin_font(size: int, bold: bool = True) -> ImageFont.FreeTypeFont:
    candidates = [
        ("/System/Library/Fonts/HelveticaNeue.ttc", 1 if bold else 0),
        ("/System/Library/Fonts/SFNS.ttf", 0),
        ("/System/Library/Fonts/Supplemental/Arial Bold.ttf", 0),
    ]
    for path, idx in candidates:
        if os.path.exists(path):
            try:
                return ImageFont.truetype(path, size=size, index=idx)
            except Exception:
                pass
    return ImageFont.load_default()


def extract_ui_source_chars() -> dict[str, list[str]]:
    """Extract every non-ASCII BMP character from C++ UI string literals (excluding raw HTML portal)."""
    found: dict[str, list[str]] = {}
    c_files = sorted(
        glob.glob(os.path.join(PROJ_DIR, "src", "*.h"))
        + glob.glob(os.path.join(PROJ_DIR, "src", "*.cpp"))
    )
    for path in c_files:
        base = os.path.basename(path)
        txt = open(path, "r", encoding="utf-8").read()
        # Strip raw HTML string literal kC6PortalHtml (rendered in phone browser, not AMOLED)
        txt = re.sub(r'R"rawliteral\(.*?\)rawliteral"', '""', txt, flags=re.S)
        # Strip // line comments
        txt = re.sub(r"//.*", "", txt)
        for m in re.finditer(r'"((?:\\.|[^"\\])*)"', txt):
            for ch in m.group(1):
                cp = ord(ch)
                if 0x20 <= cp <= 0xFFFF:
                    found.setdefault(ch, [])
                    if base not in found[ch]:
                        found[ch].append(base)
    return found


def extract_swift_voice_chars() -> set[int]:
    """Also scrape BMP characters from Mac Swift voice & bridge sources so voice replies never miss glyphs."""
    cps: set[int] = set()
    for path in glob.glob(os.path.join(REPO_DIR, "Sources", "AITrafficLightApp", "*.swift")):
        txt = open(path, "r", encoding="utf-8", errors="ignore").read()
        for ch in txt:
            cp = ord(ch)
            # Keep printable BMP characters, skip variation selectors & private use & emoji blocks
            if 0x20 <= cp <= 0xFFFF and not (0xFE00 <= cp <= 0xFE0F) and not (0x2600 <= cp <= 0x26FF and ch in "⚠"):
                cps.add(cp)
    return cps


def collect_zh_codepoints() -> tuple[list[int], dict[str, list[str]]]:
    cps: set[int] = set()
    for c in range(0x20, 0x7F):
        cps.add(c)
    extras = (
        "，。！？：；、“”‘’（）【】《》「」『』～—–…·≈¥$€£✓✕›‹•★✦°℃±×÷→←↑↓"
        "一二三四五六七八九十百千万亿零点"
        "灵动岛多多银龙娘星狐焦糖妹鲸鱼咖君小智"
        "待处理进行中已完成未读审批拍板语音播报聆听识别"
        "今日累计预算费用输入输出缓存命中平台任务状态控制亮度旋转摇聊配网码明细设置"
        "浏览器呼噜打盹离线"
    )
    for ch in extras:
        cps.add(ord(ch))

    # Full GB2312 Level 1 + Level 2 (all 6,763 standard Chinese characters: lead 0xB0..0xF7)
    for lead in range(0xB0, 0xF8):
        for trail in range(0xA1, 0xFF):
            if lead == 0xD7 and trail >= 0xFA:
                continue
            try:
                ch = bytes([lead, trail]).decode("gb2312")
                if len(ch) == 1:
                    cps.add(ord(ch))
            except Exception:
                pass

    # Auto-include EVERY character from C++ UI sources and Mac Swift voice responses
    ui_chars = extract_ui_source_chars()
    for ch in ui_chars:
        cps.add(ord(ch))
    cps.update(extract_swift_voice_chars())

    return sorted(cps), ui_chars


def bake_bf4_font(
    codepoints: list[int],
    font_size: int,
    dst_path: str,
    *,
    is_latin_hero: bool = False,
    gamma: float = 0.80,
    max_packed_bytes: int | None = None,
) -> tuple[int, set[int], int]:
    """Bake a BF4 4-bit anti-aliased binary font. Returns (file_bytes, rendered_cps, max_glyph_packed)."""
    scratch = Image.new("L", (font_size * 3 + 24, font_size * 3 + 24), 0)
    draw = ImageDraw.Draw(scratch)

    if is_latin_hero:
        latin_f = load_latin_font(font_size, bold=True)
        notdef_l, _ = render_glyph_raw(latin_f, "\uFFFF")
        chain = [("Helvetica Neue Bold", latin_f, 0, notdef_l)]
        ascent, descent = latin_f.getmetrics()
        line_height = min(255, max(font_size + 4, ascent + abs(descent)))
        normalize_y = False
    else:
        chain = load_zh_font_chain(font_size)
        print(f"[Font] Primary UI font: {chain[0][0]} @ {font_size}px (ref_y0={chain[0][2]}, gamma={gamma})")
        ascent = font_size
        line_height = font_size + 3
        normalize_y = True

    glyph_blobs = []
    valid_cps = []
    non_empty_cps: set[int] = set()
    max_packed = 0
    fallback_hits = 0

    for cp in codepoints:
        ch = chr(cp)
        if cp == 0x20:
            try:
                adv = int(round(chain[0][1].getlength(" ")))
            except Exception:
                adv = font_size // 3
            adv = max(4, min(255, adv))
            glyph_blobs.append(struct.pack("<BBBbb", 0, 0, adv, 0, 0))
            valid_cps.append(cp)
            non_empty_cps.add(cp)
            continue

        chosen_font = None
        chosen_ref_y0 = 0
        raw = None
        bbox = (0, 0, 0, 0)
        for fi, (_fname, cand_font, cand_ref_y0, cand_notdef) in enumerate(chain):
            cand_raw, cand_bb = render_glyph_raw(cand_font, ch)
            if cand_raw is not None and (cand_notdef is None or cand_raw != cand_notdef):
                chosen_font = cand_font
                chosen_ref_y0 = cand_ref_y0
                raw = cand_raw
                bbox = cand_bb
                if fi > 0:
                    fallback_hits += 1
                break

        if chosen_font is None or raw is None:
            adv = max(1, min(255, font_size // 2))
            glyph_blobs.append(struct.pack("<BBBbb", 0, 0, adv, 0, 0))
            valid_cps.append(cp)
            continue

        try:
            adv = int(round(chosen_font.getlength(ch)))
        except Exception:
            adv = font_size // 2
        adv = max(1, min(255, adv))

        x0, y0, x1, y1 = bbox
        gw = max(0, x1 - x0)
        gh = max(0, y1 - y0)

        # Optional AMOLED stem-darkening gamma boost for razor-sharp white-on-black OLED text
        if gamma != 1.0:
            raw_adj = bytes(
                0 if v == 0 else min(255, int(round(255.0 * ((v / 255.0) ** gamma))))
                for v in raw
            )
        else:
            raw_adj = raw

        packed = bytearray((len(raw_adj) + 1) // 2)
        for i in range(0, len(raw_adj), 2):
            hi = min(15, (raw_adj[i] + 8) >> 4)
            lo = min(15, (raw_adj[i + 1] + 8) >> 4) if (i + 1 < len(raw_adj)) else 0
            packed[i >> 1] = (hi << 4) | lo

        if max_packed_bytes is not None and len(packed) > max_packed_bytes:
            raise RuntimeError(
                f"Glyph {ch!r} (U+{cp:04X}) packed size {len(packed)}B > limit {max_packed_bytes}B "
                f"(gw={gw}, gh={gh})! Reduce font_size or increase kMaxFlashGlyphBytes."
            )
        max_packed = max(max_packed, len(packed))

        x_off = max(-127, min(127, int(x0)))
        y_off_val = int(y0 - chosen_ref_y0) if normalize_y else int(y0)
        y_off = max(-127, min(127, y_off_val))
        glyph_blobs.append(struct.pack("<BBBbb", gw, gh, adv, x_off, y_off) + bytes(packed))
        valid_cps.append(cp)
        non_empty_cps.add(cp)

    count = len(valid_cps)
    cur_off = 8 + count * 8
    index_buf = bytearray()
    for cp, blob in zip(valid_cps, glyph_blobs):
        index_buf += struct.pack("<II", cp, cur_off)
        cur_off += len(blob)

    hdr = struct.pack("<4sHBB", b"BF4\0", count, line_height, min(255, ascent))
    with open(dst_path, "wb") as f:
        f.write(hdr)
        f.write(index_buf)
        for blob in glyph_blobs:
            f.write(blob)

    if fallback_hits:
        print(f"[Font] Resolved {fallback_hits} symbol/fallback glyphs cleanly via fallback chain")
    return cur_off, non_empty_cps, max_packed


def build_and_verify_littlefs(data_dir: str, out_bin: str) -> None:
    os.makedirs(os.path.dirname(out_bin), exist_ok=True)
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
    )
    written_files = []
    total_bytes = 0
    for root, _dirs, files in os.walk(data_dir):
        rel_dir = os.path.relpath(root, data_dir)
        if rel_dir != ".":
            lfs_dir = "/" + rel_dir.replace(os.sep, "/")
            try:
                fs.mkdir(lfs_dir)
            except FileExistsError:
                pass
        for fname in sorted(files):
            if fname.startswith("."):
                continue
            src = os.path.join(root, fname)
            rel = "/" + os.path.relpath(src, data_dir).replace(os.sep, "/")
            with open(src, "rb") as rf:
                blob = rf.read()
            with fs.open(rel, "wb") as wf:
                wf.write(blob)
            written_files.append((rel, len(blob)))
            total_bytes += len(blob)

    img = bytes(fs.context.buffer)
    with open(out_bin, "wb") as out:
        out.write(img)
    print(f"[LittleFS] Packed {len(written_files)} files ({total_bytes / 1024:.1f} KB) -> {out_bin} ({len(img) // 1024} KB)")

    # Self-check readback: mount the generated image from disk and verify EVERY file + magic header!
    fs_check = LittleFS(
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
    fs_check.context.buffer = bytearray(open(out_bin, "rb").read())
    fs_check.mount()
    for rel, expected_sz in written_files:
        with fs_check.open(rel, "rb") as rf:
            data = rf.read()
        if len(data) != expected_sz:
            raise RuntimeError(f"LittleFS readback size mismatch for {rel}: {len(data)} != {expected_sz}")
        if rel.endswith(".bf4") and data[:4] != b"BF4\0":
            raise RuntimeError(f"LittleFS readback bad BF4 magic for {rel}")
        if rel.endswith(".c6s") and data[:4] != b"C6S1":
            raise RuntimeError(f"LittleFS readback bad C6S1 magic for {rel}")
    print(f"[SelfCheck] LittleFS readback verified OK ({len(written_files)}/{len(written_files)} files valid)")


def main():
    out_sprites = os.path.join(DATA_DIR, "sprites")
    out_icons = os.path.join(DATA_DIR, "icons")
    os.makedirs(out_sprites, exist_ok=True)
    os.makedirs(out_icons, exist_ok=True)

    for d in (out_sprites, out_icons):
        for old in glob.glob(os.path.join(d, "*")):
            os.remove(old)
    for old_font in glob.glob(os.path.join(DATA_DIR, "*.bf4")):
        os.remove(old_font)

    # 1. Convert all companion sprites (including all 7x4 ZhiIsle XiaoZhi cameo frames) to crisp 84x84 RLE C6S1
    pngs = sorted(glob.glob(os.path.join(SRC_SPRITES_DIR, "*.png")))
    sprite_bytes = 0
    max_sprite = 0
    for p in pngs:
        stem = os.path.splitext(os.path.basename(p))[0]
        # Map ZhiIsle's native `xiaozhi_*.png` sprite names cleanly to firmware's `sc_*.c6s` cameo slots
        out_stem = ("sc_" + stem[len("xiaozhi_"):]) if stem.startswith("xiaozhi_") else stem
        dst = os.path.join(out_sprites, f"{out_stem}.c6s")
        sz = encode_c6s_sprite(p, dst, size=84)
        sprite_bytes += sz
        max_sprite = max(max_sprite, sz)

    # 1b. Render Mac ZhiIsle-identical 4-state specialty takeaway coffee cup frames (104x104 C6S1 for Bento Card 2)
    coffee_count = 0
    im_idle = render_artisan_coffee_cup_image("idle", 0, size=104)
    sz = encode_rgba_image_to_c6s(im_idle, os.path.join(out_sprites, "coffee_idle.c6s"), size=104)
    sprite_bytes += sz
    max_sprite = max(max_sprite, sz)
    coffee_count += 1
    for mood_name in ("working", "attention", "done"):
        for phase_idx in range(4):
            im_cup = render_artisan_coffee_cup_image(mood_name, phase_idx, size=104)
            dst = os.path.join(out_sprites, f"coffee_{mood_name}_{phase_idx + 1}.c6s")
            sz = encode_rgba_image_to_c6s(im_cup, dst, size=104)
            sprite_bytes += sz
            max_sprite = max(max_sprite, sz)
            coffee_count += 1
    print(f"[Sprites] {len(pngs)} pets (84x84) + {coffee_count} coffee-cup frames (104x104 C6S1) -> {sprite_bytes / 1024:.1f} KB (max frame: {max_sprite / 1024:.1f} KB)")

    # 2. Convert 6 mini 48x48 skin selector icons (silverCoffee uses crisp Mac-style takeaway coffee cup icon!)
    icon_bytes = 0
    fallback_idle = os.path.join(SRC_SPRITES_DIR, "xiaozhi_idle.png")
    for prefix in ("duoduo", "gpt", "gemini", "claude", "whale", "sc"):
        dst = os.path.join(out_icons, f"{prefix}.c6s")
        src = os.path.join(SRC_SPRITES_DIR, f"{prefix}_idle.png")
        if prefix == "sc":
            im_icon = render_artisan_coffee_cup_image("working", 1, size=48)
            icon_bytes += encode_rgba_image_to_c6s(im_icon, dst, size=48)
        elif os.path.exists(src):
            icon_bytes += encode_c6s_sprite(src, dst, size=48)
        elif os.path.exists(fallback_idle):
            icon_bytes += encode_c6s_sprite(fallback_idle, dst, size=48)
        else:
            im_icon = render_artisan_coffee_cup_image("idle", 0, size=48)
            icon_bytes += encode_rgba_image_to_c6s(im_icon, dst, size=48)
    print(f"[Icons]   6 x 48x48 C6S1 -> {icon_bytes / 1024:.1f} KB")

    # 3. Bake 22px PingFang SC Medium UI font (full GB2312 L1+L2 + punctuation + all C++/Swift chars)
    zh_cps, ui_chars = collect_zh_codepoints()
    f20_sz, f20_rendered, f20_max_packed = bake_bf4_font(
        zh_cps,
        font_size=22,
        dst_path=os.path.join(DATA_DIR, "font20.bf4"),
        is_latin_hero=False,
        gamma=0.80,
        max_packed_bytes=MAX_FLASH_GLYPH_BYTES,
    )
    print(f"[Font20]  {len(zh_cps)} glyphs -> {f20_sz / 1024:.1f} KB (max glyph={f20_max_packed}B / {MAX_FLASH_GLYPH_BYTES}B)")

    # Hard self-check: EVERY UI character in esp32_c6_amoled/src/ MUST exist AND have a non-empty bitmap!
    missing_ui = {}
    for ch, files in ui_chars.items():
        if ord(ch) not in f20_rendered:
            missing_ui[ch] = files
    if missing_ui:
        print(f"[SelfCheck] FATAL: Missing/empty UI glyphs in font20.bf4: {missing_ui}", file=sys.stderr)
        sys.exit(1)
    print(f"[SelfCheck] UI UTF-8 glyph coverage: 100% ({len(ui_chars)}/{len(ui_chars)} unique UI chars present & non-empty)")

    # 4. Bake 28px secondary numerals (top capsule clock, signal tile counts)
    n32_cps = sorted(set(ord(c) for c in "0123456789.%$MKGB:+/-· "))
    n32_sz, _, _ = bake_bf4_font(
        n32_cps,
        font_size=28,
        dst_path=os.path.join(DATA_DIR, "num32.bf4"),
        is_latin_hero=True,
        gamma=0.85,
    )
    print(f"[Num32]   {len(n32_cps)} glyphs -> {n32_sz / 1024:.1f} KB")

    # 5. Bake 44px bold numerals (Bento Card 3 Cost hero $29.91 + Token fallback)
    n44_cps = sorted(set(ord(c) for c in "0123456789.MKGB$- "))
    n44_sz, _, _ = bake_bf4_font(
        n44_cps,
        font_size=44,
        dst_path=os.path.join(DATA_DIR, "num44.bf4"),
        is_latin_hero=True,
        gamma=0.87,
    )
    print(f"[Num44]   {len(n44_cps)} glyphs -> {n44_sz / 1024:.1f} KB")

    # 6. Bake 56px bold numerals (Bento Card 1 Token hero 78.7M)
    n56_cps = sorted(set(ord(c) for c in "0123456789.MKGB$- "))
    n56_sz, _, _ = bake_bf4_font(
        n56_cps,
        font_size=56,
        dst_path=os.path.join(DATA_DIR, "num56.bf4"),
        is_latin_hero=True,
        gamma=0.88,
    )
    print(f"[Num56]   {len(n56_cps)} glyphs -> {n56_sz / 1024:.1f} KB")

    total_kb = (sprite_bytes + icon_bytes + f20_sz + n32_sz + n44_sz + n56_sz) / 1024.0
    print(f"[Total]   {total_kb:.1f} KB / {PARTITION_SIZE / 1024:.0f} KB storage budget ({total_kb * 100 / (PARTITION_SIZE / 1024):.1f}%)")
    if total_kb * 1024 > PARTITION_SIZE * 0.92:
        raise RuntimeError(f"Assets too close to 3MB LittleFS limit: {total_kb:.1f} KB")

    out_bin = os.path.join(PROJ_DIR, ".pio", "build", "esp32_c6_amoled_216", "storage_littlefs.bin")
    build_and_verify_littlefs(DATA_DIR, out_bin)


if __name__ == "__main__":
    main()
