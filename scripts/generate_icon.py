#!/usr/bin/env python3
"""Generate flagship vector-supersampled app icons for Karl Duet.

Produces:
  - flutter_app/assets/icon/karl_duet_icon.png (1024x1024 master)
  - Android adaptive icons (mipmap-anydpi-v26/ic_launcher.xml + foreground PNGs)
  - Android legacy mipmap icons (mdpi..xxxhdpi)
  - Web PWA icons (favicon.png, Icon-192/512, Icon-maskable-192/512)
"""

from __future__ import annotations

import math
from pathlib import Path

import cairo
import numpy as np
from PIL import Image, ImageDraw, ImageFilter


ROOT = Path(__file__).resolve().parents[1]
FLUTTER = ROOT / "flutter_app"
MASTER_PATH = FLUTTER / "assets" / "icon" / "karl_duet_icon.png"
PREVIEW_PATH = FLUTTER / "assets" / "icon" / "icon_preview.png"


def _cairo_to_pil(surface: cairo.ImageSurface) -> Image.Image:
    """Convert premultiplied ARGB32 Cairo surface into straight-alpha RGBA PIL Image."""
    w, h = surface.get_width(), surface.get_height()
    buf = np.frombuffer(surface.get_data(), dtype=np.uint8).reshape((h, w, 4)).copy()
    # Little-endian ARGB32 is stored in memory as B, G, R, A (premultiplied)
    b, g, r, a = buf[:, :, 0], buf[:, :, 1], buf[:, :, 2], buf[:, :, 3]
    out = np.zeros_like(buf)
    mask = a > 0
    af = a[mask].astype(np.float32) / 255.0
    out[:, :, 0][mask] = np.clip(r[mask] / af, 0, 255).astype(np.uint8)
    out[:, :, 1][mask] = np.clip(g[mask] / af, 0, 255).astype(np.uint8)
    out[:, :, 2][mask] = np.clip(b[mask] / af, 0, 255).astype(np.uint8)
    out[:, :, 3] = a
    return Image.fromarray(out, mode="RGBA")


def _draw_capsule(
    ctx: cairo.Context,
    x1: float,
    y1: float,
    x2: float,
    y2: float,
    radius: float,
) -> None:
    """Trace a crisp rounded-cap segment between (x1, y1) and (x2, y2)."""
    dx, dy = x2 - x1, y2 - y1
    angle = math.atan2(dy, dx)
    ctx.new_sub_path()
    ctx.arc(x1, y1, radius, angle + math.pi / 2, angle + 3 * math.pi / 2)
    ctx.arc(x2, y2, radius, angle - math.pi / 2, angle + math.pi / 2)
    ctx.close_path()


def _draw_four_point_star(
    ctx: cairo.Context, cx: float, cy: float, outer_r: float, inner_r: float
) -> None:
    """Trace a crisp concave four-point AI spark."""
    ctx.new_sub_path()
    ctx.move_to(cx, cy - outer_r)
    ctx.curve_to(cx + inner_r * 0.25, cy - inner_r, cx + inner_r, cy - inner_r * 0.25, cx + outer_r, cy)
    ctx.curve_to(cx + inner_r, cy + inner_r * 0.25, cx + inner_r * 0.25, cy + inner_r, cx, cy + outer_r)
    ctx.curve_to(cx - inner_r * 0.25, cy + inner_r, cx - inner_r, cy + inner_r * 0.25, cx - outer_r, cy)
    ctx.curve_to(cx - inner_r, cy - inner_r * 0.25, cx - inner_r * 0.25, cy - inner_r, cx, cy - outer_r)
    ctx.close_path()


def render_background(size: int) -> Image.Image:
    """Render full-bleed midnight obsidian background with subtle NOC aurora depth."""
    surface = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
    ctx = cairo.Context(surface)
    ctx.scale(size, size)

    # Base deep midnight obsidian (#0A0E17 -> #060911 radial depth)
    bg_grad = cairo.RadialGradient(0.46, 0.38, 0.04, 0.50, 0.50, 0.78)
    bg_grad.add_color_stop_rgba(0.0, 0.095, 0.130, 0.235, 1.0)
    bg_grad.add_color_stop_rgba(0.55, 0.043, 0.059, 0.098, 1.0)
    bg_grad.add_color_stop_rgba(1.0, 0.024, 0.033, 0.058, 1.0)
    ctx.set_source(bg_grad)
    ctx.rectangle(0, 0, 1, 1)
    ctx.fill()

    # Soft aurora glow top-left (Electric Violet #7C6BFF)
    g1 = cairo.RadialGradient(0.30, 0.28, 0.02, 0.30, 0.28, 0.52)
    g1.add_color_stop_rgba(0.0, 0.486, 0.420, 1.000, 0.34)
    g1.add_color_stop_rgba(0.48, 0.360, 0.290, 0.900, 0.12)
    g1.add_color_stop_rgba(1.0, 0.360, 0.290, 0.900, 0.0)
    ctx.set_source(g1)
    ctx.rectangle(0, 0, 1, 1)
    ctx.fill()

    # Soft aurora glow bottom-right (Luminous Cyan #38BDF8)
    g2 = cairo.RadialGradient(0.73, 0.72, 0.02, 0.73, 0.72, 0.50)
    g2.add_color_stop_rgba(0.0, 0.220, 0.741, 0.973, 0.28)
    g2.add_color_stop_rgba(0.50, 0.120, 0.520, 0.850, 0.09)
    g2.add_color_stop_rgba(1.0, 0.120, 0.520, 0.850, 0.0)
    ctx.set_source(g2)
    ctx.rectangle(0, 0, 1, 1)
    ctx.fill()

    # Whisper of emerald pulse top-right (#10B981)
    g3 = cairo.RadialGradient(0.72, 0.26, 0.01, 0.72, 0.26, 0.32)
    g3.add_color_stop_rgba(0.0, 0.063, 0.725, 0.506, 0.16)
    g3.add_color_stop_rgba(1.0, 0.063, 0.725, 0.506, 0.0)
    ctx.set_source(g3)
    ctx.rectangle(0, 0, 1, 1)
    ctx.fill()

    # Ultra-subtle NOC radar hairline rings
    for radius, alpha in ((0.355, 0.075), (0.445, 0.045)):
        ctx.new_sub_path()
        ctx.arc(0.5, 0.5, radius, 0, math.tau)
        ctx.set_source_rgba(0.55, 0.72, 1.0, alpha)
        ctx.set_line_width(0.0025)
        ctx.stroke()

    return _cairo_to_pil(surface)


def render_foreground(size: int, mark_scale: float = 1.0) -> Image.Image:
    """Render the transparent-background Karl Duet monogram + harmonic orbit.

    mark_scale=1.0 fills ~62% of the canvas (ideal for full-bleed icons and maskable icons).
    mark_scale=0.86 fits comfortably inside Android adaptive icon 66/108 safe zone.
    """
    # 1. Optical bloom layer (rendered cleanly then softly blurred)
    bloom_surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
    bctx = cairo.Context(bloom_surf)
    bctx.scale(size, size)
    bctx.translate(0.5, 0.5)
    bctx.scale(mark_scale, mark_scale)
    bctx.translate(-0.5, -0.5)

    # Glow behind orbital ring
    bctx.set_line_cap(cairo.LINE_CAP_ROUND)
    bctx.new_sub_path()
    bctx.arc(0.50, 0.50, 0.342, math.radians(-145), math.radians(115))
    og_bloom = cairo.LinearGradient(0.18, 0.18, 0.82, 0.82)
    og_bloom.add_color_stop_rgba(0.0, 0.486, 0.420, 1.0, 0.75)
    og_bloom.add_color_stop_rgba(0.6, 0.220, 0.741, 0.973, 0.80)
    og_bloom.add_color_stop_rgba(1.0, 0.063, 0.725, 0.506, 0.60)
    bctx.set_source(og_bloom)
    bctx.set_line_width(0.032)
    bctx.stroke()

    # Glow behind K monogram
    _draw_capsule(bctx, 0.376, 0.315, 0.376, 0.685, 0.054)
    bctx.set_source_rgba(0.486, 0.420, 1.0, 0.70)
    bctx.fill()

    _draw_capsule(bctx, 0.432, 0.500, 0.625, 0.318, 0.050)
    bctx.set_source_rgba(0.220, 0.741, 0.973, 0.70)
    bctx.fill()

    _draw_capsule(bctx, 0.440, 0.498, 0.630, 0.682, 0.050)
    bctx.set_source_rgba(0.486, 0.420, 1.0, 0.65)
    bctx.fill()

    bloom_img = _cairo_to_pil(bloom_surf).filter(ImageFilter.GaussianBlur(radius=size * 0.035))
    # Reduce bloom intensity smoothly so it stays refined and crisp
    bloom_arr = np.array(bloom_img, dtype=np.float32)
    bloom_arr[:, :, 3] *= 0.58
    bloom_img = Image.fromarray(np.clip(bloom_arr, 0, 255).astype(np.uint8), mode="RGBA")

    # 2. Crisp vector foreground layer
    fg_surf = cairo.ImageSurface(cairo.FORMAT_ARGB32, size, size)
    ctx = cairo.Context(fg_surf)
    ctx.scale(size, size)
    ctx.translate(0.5, 0.5)
    ctx.scale(mark_scale, mark_scale)
    ctx.translate(-0.5, -0.5)

    # --- A. Outer Duet Twin-Orbit Rings ---
    # Primary sweeping harmonic comet arc (top-left -> top-right -> bottom-right)
    steps = 120
    start_deg, end_deg = 125.0, -150.0  # clockwise visual sweep via math angles
    # Let's draw a smooth tapered crescent arc using parametric points
    r_orbit = 0.342
    outer_pts = []
    inner_pts = []
    # Arc from 215° (bottom-left) clockwise through top (-45° / 315°) to 55° (bottom-right)
    a0 = math.radians(150)
    a1 = math.radians(410)  # 260-degree graceful sweep
    for i in range(steps + 1):
        t = i / steps
        ang = a0 + (a1 - a0) * t
        # Taper smoothly: thin at both tails, thickest near top-right / 0.68
        profile = math.sin(math.pi * t) ** 0.75 * (0.65 + 0.55 * t)
        half_w = 0.0155 * profile
        cx_p = 0.50 + math.cos(ang) * r_orbit
        cy_p = 0.50 + math.sin(ang) * r_orbit
        nx, ny = math.cos(ang), math.sin(ang)
        outer_pts.append((cx_p + nx * half_w, cy_p + ny * half_w))
        inner_pts.append((cx_p - nx * half_w, cy_p - ny * half_w))

    ctx.new_sub_path()
    ctx.move_to(*outer_pts[0])
    for pt in outer_pts[1:]:
        ctx.line_to(*pt)
    for pt in reversed(inner_pts):
        ctx.line_to(*pt)
    ctx.close_path()

    arc_grad = cairo.LinearGradient(0.18, 0.62, 0.82, 0.34)
    arc_grad.add_color_stop_rgba(0.0, 0.486, 0.420, 1.000, 0.25)
    arc_grad.add_color_stop_rgba(0.35, 0.550, 0.480, 1.000, 0.92)
    arc_grad.add_color_stop_rgba(0.75, 0.220, 0.741, 0.973, 0.98)
    arc_grad.add_color_stop_rgba(1.0, 0.420, 0.960, 0.820, 0.95)
    ctx.set_source(arc_grad)
    ctx.fill()

    # Counter-orbit subtle secondary duet echo arc (bottom arc)
    outer_pts2, inner_pts2 = [], []
    b0, b1 = math.radians(52), math.radians(146)
    for i in range(60 + 1):
        t = i / 60
        ang = b0 + (b1 - b0) * t
        profile = math.sin(math.pi * t) ** 0.85
        half_w = 0.0085 * profile
        cx_p = 0.50 + math.cos(ang) * (r_orbit + 0.006)
        cy_p = 0.50 + math.sin(ang) * (r_orbit + 0.006)
        nx, ny = math.cos(ang), math.sin(ang)
        outer_pts2.append((cx_p + nx * half_w, cy_p + ny * half_w))
        inner_pts2.append((cx_p - nx * half_w, cy_p - ny * half_w))

    ctx.new_sub_path()
    ctx.move_to(*outer_pts2[0])
    for pt in outer_pts2[1:]:
        ctx.line_to(*pt)
    for pt in reversed(inner_pts2):
        ctx.line_to(*pt)
    ctx.close_path()
    arc2_grad = cairo.LinearGradient(0.68, 0.78, 0.24, 0.70)
    arc2_grad.add_color_stop_rgba(0.0, 0.220, 0.741, 0.973, 0.72)
    arc2_grad.add_color_stop_rgba(1.0, 0.486, 0.420, 1.000, 0.35)
    ctx.set_source(arc2_grad)
    ctx.fill()

    # --- B. Sculpted Glassmorphic "K" Monogram ---
    # 1) Lower K leg (drawn first so upper cyan sweep crosses crisply over it!)
    _draw_capsule(ctx, 0.440, 0.498, 0.630, 0.682, 0.050)
    lower_grad = cairo.LinearGradient(0.43, 0.48, 0.66, 0.71)
    lower_grad.add_color_stop_rgba(0.0, 0.365, 0.285, 0.910, 1.0)
    lower_grad.add_color_stop_rgba(0.55, 0.486, 0.420, 1.000, 1.0)
    lower_grad.add_color_stop_rgba(1.0, 0.275, 0.625, 0.980, 1.0)
    ctx.set_source(lower_grad)
    ctx.fill_preserve()
    # Delicate glass rim
    ctx.set_source_rgba(1.0, 1.0, 1.0, 0.22)
    ctx.set_line_width(0.0055)
    ctx.stroke()

    # Subtle contact shadow where upper arm overlaps lower leg
    ctx.save()
    _draw_capsule(ctx, 0.440, 0.498, 0.630, 0.682, 0.050)
    ctx.clip()
    sh_grad = cairo.RadialGradient(0.465, 0.498, 0.01, 0.465, 0.498, 0.13)
    sh_grad.add_color_stop_rgba(0.0, 0.02, 0.03, 0.08, 0.60)
    sh_grad.add_color_stop_rgba(1.0, 0.02, 0.03, 0.08, 0.0)
    ctx.set_source(sh_grad)
    ctx.rectangle(0.3, 0.3, 0.5, 0.5)
    ctx.fill()
    ctx.restore()

    # 2) Upper K sweep (Radiant Luminous Cyan -> Electric Sky -> Periwinkle)
    _draw_capsule(ctx, 0.432, 0.500, 0.625, 0.318, 0.050)
    upper_grad = cairo.LinearGradient(0.41, 0.53, 0.65, 0.29)
    upper_grad.add_color_stop_rgba(0.0, 0.390, 0.530, 1.000, 1.0)
    upper_grad.add_color_stop_rgba(0.48, 0.220, 0.741, 0.973, 1.0)
    upper_grad.add_color_stop_rgba(1.0, 0.580, 0.945, 1.000, 1.0)
    ctx.set_source(upper_grad)
    ctx.fill_preserve()
    # Crisp glass highlight stroke
    rim_u = cairo.LinearGradient(0.41, 0.52, 0.65, 0.28)
    rim_u.add_color_stop_rgba(0.0, 1.0, 1.0, 1.0, 0.12)
    rim_u.add_color_stop_rgba(1.0, 1.0, 1.0, 1.0, 0.55)
    ctx.set_source(rim_u)
    ctx.set_line_width(0.006)
    ctx.stroke()

    # 3) Left K vertical pillar (Rich Electric Violet -> Indigo -> Soft Lavender top)
    _draw_capsule(ctx, 0.376, 0.315, 0.376, 0.685, 0.053)
    pillar_grad = cairo.LinearGradient(0.33, 0.29, 0.43, 0.72)
    pillar_grad.add_color_stop_rgba(0.0, 0.765, 0.705, 1.000, 1.0)
    pillar_grad.add_color_stop_rgba(0.45, 0.486, 0.420, 1.000, 1.0)
    pillar_grad.add_color_stop_rgba(1.0, 0.310, 0.255, 0.870, 1.0)
    ctx.set_source(pillar_grad)
    ctx.fill_preserve()
    rim_p = cairo.LinearGradient(0.32, 0.29, 0.43, 0.71)
    rim_p.add_color_stop_rgba(0.0, 1.0, 1.0, 1.0, 0.55)
    rim_p.add_color_stop_rgba(0.6, 1.0, 1.0, 1.0, 0.16)
    rim_p.add_color_stop_rgba(1.0, 0.6, 0.75, 1.0, 0.10)
    ctx.set_source(rim_p)
    ctx.set_line_width(0.006)
    ctx.stroke()

    # Inner subtle specular sheen down the left edge of the pillar
    ctx.save()
    _draw_capsule(ctx, 0.376, 0.315, 0.376, 0.685, 0.049)
    ctx.clip()
    sheen = cairo.LinearGradient(0.32, 0.30, 0.40, 0.30)
    sheen.add_color_stop_rgba(0.0, 1.0, 1.0, 1.0, 0.26)
    sheen.add_color_stop_rgba(1.0, 1.0, 1.0, 1.0, 0.0)
    ctx.set_source(sheen)
    ctx.rectangle(0.31, 0.26, 0.10, 0.48)
    ctx.fill()
    ctx.restore()

    # --- C. Luminous 4-Point AI Spark + Emerald Pulse Dot ---
    # Primary white-cyan spark sitting gracefully in the right pocket of the K
    sx, sy = 0.710, 0.500
    # Soft halo under spark
    sp_halo = cairo.RadialGradient(sx, sy, 0.005, sx, sy, 0.095)
    sp_halo.add_color_stop_rgba(0.0, 0.60, 0.96, 1.0, 0.70)
    sp_halo.add_color_stop_rgba(0.45, 0.220, 0.741, 0.973, 0.22)
    sp_halo.add_color_stop_rgba(1.0, 0.220, 0.741, 0.973, 0.0)
    ctx.set_source(sp_halo)
    ctx.arc(sx, sy, 0.095, 0, math.tau)
    ctx.fill()

    _draw_four_point_star(ctx, sx, sy, outer_r=0.068, inner_r=0.017)
    star_grad = cairo.RadialGradient(sx, sy, 0.005, sx, sy, 0.068)
    star_grad.add_color_stop_rgba(0.0, 1.0, 1.0, 1.0, 1.0)
    star_grad.add_color_stop_rgba(0.55, 0.80, 0.97, 1.0, 1.0)
    star_grad.add_color_stop_rgba(1.0, 0.220, 0.741, 0.973, 0.95)
    ctx.set_source(star_grad)
    ctx.fill()

    # Live emerald status pulse node riding the orbit tip (top-right)
    ex, ey = 0.50 + math.cos(math.radians(48)) * r_orbit, 0.50 + math.sin(math.radians(48)) * r_orbit
    # Wait: let's place the emerald node at the glowing head of the upper orbit (-38 deg)
    head_ang = math.radians(-38)
    ex = 0.50 + math.cos(head_ang) * r_orbit
    ey = 0.50 + math.sin(head_ang) * r_orbit
    em_halo = cairo.RadialGradient(ex, ey, 0.003, ex, ey, 0.055)
    em_halo.add_color_stop_rgba(0.0, 0.15, 0.95, 0.68, 0.85)
    em_halo.add_color_stop_rgba(1.0, 0.063, 0.725, 0.506, 0.0)
    ctx.set_source(em_halo)
    ctx.arc(ex, ey, 0.055, 0, math.tau)
    ctx.fill()

    ctx.new_sub_path()
    ctx.arc(ex, ey, 0.020, 0, math.tau)
    em_dot = cairo.RadialGradient(ex - 0.005, ey - 0.005, 0.002, ex, ey, 0.022)
    em_dot.add_color_stop_rgba(0.0, 0.85, 1.0, 0.95, 1.0)
    em_dot.add_color_stop_rgba(0.6, 0.063, 0.825, 0.576, 1.0)
    em_dot.add_color_stop_rgba(1.0, 0.04, 0.62, 0.42, 1.0)
    ctx.set_source(em_dot)
    ctx.fill()

    fg_img = _cairo_to_pil(fg_surf)
    return Image.alpha_composite(bloom_img, fg_img)


def compose_full_icon(size: int = 1024, mark_scale: float = 1.0) -> Image.Image:
    """Render at 2x supersampling and Lanczos downsample for razor-sharp edges."""
    ss = size * 2
    bg = render_background(ss)
    fg = render_foreground(ss, mark_scale=mark_scale)
    combined = Image.alpha_composite(bg, fg)
    return combined.resize((size, size), Image.Resampling.LANCZOS)


def make_adaptive_foreground(size: int) -> Image.Image:
    """Render transparent foreground sized strictly inside Android 66/108 adaptive safe zone."""
    ss = max(size * 2, 512)
    fg = render_foreground(ss, mark_scale=0.76)
    return fg.resize((size, size), Image.Resampling.LANCZOS)


def make_rounded_mask(size: int, radius_ratio: float) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    r = int(size * radius_ratio)
    draw.rounded_rectangle((0, 0, size - 1, size - 1), radius=r, fill=255)
    return mask


def generate_preview(master: Image.Image) -> None:
    """Create a dark studio preview sheet showing square, squircle, circle, and small sizes."""
    PREVIEW_PATH.parent.mkdir(parents=True, exist_ok=True)
    canvas = Image.new("RGBA", (1120, 420), (14, 18, 28, 255))

    # 1. Full master (320x320)
    m320 = master.resize((320, 320), Image.Resampling.LANCZOS)
    canvas.paste(m320, (40, 50), m320)

    # 2. One UI Squircle-style rounded square (260x260)
    m260 = master.resize((260, 260), Image.Resampling.LANCZOS)
    sq_mask = make_rounded_mask(260, 0.28)
    canvas.paste(m260, (410, 80), sq_mask)

    # 3. Android Circle adaptive mask (240x240 cropped as adaptive ~72% center)
    crop_pad = int(master.width * 0.12)
    cropped = master.crop((crop_pad, crop_pad, master.width - crop_pad, master.height - crop_pad))
    m240 = cropped.resize((240, 240), Image.Resampling.LANCZOS)
    circ_mask = Image.new("L", (240, 240), 0)
    ImageDraw.Draw(circ_mask).ellipse((0, 0, 239, 239), fill=255)
    canvas.paste(m240, (715, 90), circ_mask)

    # 4. Home screen small icon checks (96px & 56px)
    m96 = master.resize((96, 96), Image.Resampling.LANCZOS)
    canvas.paste(m96, (990, 95), make_rounded_mask(96, 0.28))
    m56 = master.resize((56, 56), Image.Resampling.LANCZOS)
    canvas.paste(m56, (1010, 235), make_rounded_mask(56, 0.28))

    canvas.save(PREVIEW_PATH)


def export_all() -> None:
    print("Rendering 1024x1024 master Karl Duet icon (2x supersampled)...")
    master = compose_full_icon(1024, mark_scale=1.02)
    MASTER_PATH.parent.mkdir(parents=True, exist_ok=True)
    master.save(MASTER_PATH)
    generate_preview(master)

    # --- Android Legacy Mipmap Icons (rounded-bleed full icon) ---
    res = FLUTTER / "android" / "app" / "src" / "main" / "res"
    legacy_sizes = {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }
    for folder, px in legacy_sizes.items():
        d = res / folder
        d.mkdir(parents=True, exist_ok=True)
        master.resize((px, px), Image.Resampling.LANCZOS).save(d / "ic_launcher.png")

    # --- Android Adaptive Icon Layers (API 26+) ---
    # 108dp canvas per density
    adaptive_sizes = {
        "mipmap-mdpi": 108,
        "mipmap-hdpi": 162,
        "mipmap-xhdpi": 216,
        "mipmap-xxhdpi": 324,
        "mipmap-xxxhdpi": 432,
    }
    fg_master = make_adaptive_foreground(512)
    bg_master = render_background(1024).resize((512, 512), Image.Resampling.LANCZOS)
    for folder, px in adaptive_sizes.items():
        d = res / folder
        d.mkdir(parents=True, exist_ok=True)
        fg_master.resize((px, px), Image.Resampling.LANCZOS).save(d / "ic_launcher_foreground.png")
        bg_master.resize((px, px), Image.Resampling.LANCZOS).save(d / "ic_launcher_background.png")

    anydpi = res / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    (anydpi / "ic_launcher.xml").write_text(
        '<?xml version="1.0" encoding="utf-8"?>\n'
        '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
        '    <background android:drawable="@mipmap/ic_launcher_background" />\n'
        '    <foreground android:drawable="@mipmap/ic_launcher_foreground" />\n'
        '</adaptive-icon>\n',
        encoding="utf-8",
    )

    # --- Web PWA Icons ---
    web = FLUTTER / "web"
    icons_dir = web / "icons"
    icons_dir.mkdir(parents=True, exist_ok=True)
    master.resize((32, 32), Image.Resampling.LANCZOS).save(web / "favicon.png")
    master.resize((192, 192), Image.Resampling.LANCZOS).save(icons_dir / "Icon-192.png")
    master.resize((512, 512), Image.Resampling.LANCZOS).save(icons_dir / "Icon-512.png")
    maskable = compose_full_icon(512, mark_scale=0.82)
    maskable.resize((192, 192), Image.Resampling.LANCZOS).save(icons_dir / "Icon-maskable-192.png")
    maskable.save(icons_dir / "Icon-maskable-512.png")

    print(f"Exported master icon -> {MASTER_PATH}")
    print(f"Exported preview sheet -> {PREVIEW_PATH}")


if __name__ == "__main__":
    export_all()
