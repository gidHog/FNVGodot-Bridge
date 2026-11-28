"""FNV Material Upgrade - GUI tool.

Turns Fallout New Vegas textures into upgraded materials for the Godot renderer:
  * colour maps upscaled 2-4x with SeedVR2 (AI), seamless tiling kept by wrap-around padding
  * normal maps upscaled (Lanczos + renormalise: AI would invent fake surface detail)
  * roughness maps (<name>_r) from the normal map's specular alpha
  * height maps (<name>_p) integrated from the normal map (Frankot-Chellappa, tiling-safe)
Everything is written to godot/overrides/textures (the game files stay untouched) and listed in a
manifest, so "Remove upgrade" undoes it completely. Afterwards the Godot apply step refreshes the
model cache so already-converted models use the new textures.

Run with the tool's Python environment: tools/venv/Scripts/python.exe material_upgrade.py
(material_upgrade.bat does this).
"""
from __future__ import annotations

import io
import json
import os
import queue
import shutil
import struct
import subprocess
import sys
import threading
import time
import zlib
from pathlib import Path

import numpy as np
from PIL import Image

import tkinter as tk
from tkinter import ttk, filedialog, messagebox

ROOT = Path(__file__).resolve().parents[2]                     # Repository root
GAME = Path(r"C:\Program Files (x86)\Steam\steamapps\common\Fallout New Vegas")
GODOT_EXE = GAME / "Godot_v4.7.2-stable_win64_console.exe"
OUT_DIR = ROOT / "godot" / "overrides" / "textures"
MANIFEST = OUT_DIR / "_material_upgrade.json"
WORK = ROOT / "tools" / "material_upgrade" / "work"
COMPARE = ROOT / "tools" / "material_upgrade" / "compare"   # before/after copies (optional)
SEEDVR2 = ROOT / "seedvr2_videoupscaler"
MODELS = ROOT / "SEEDVR2"
VENV_PY = ROOT / "tools" / "venv" / "Scripts" / "python.exe"

# top-level texture folders offered in the GUI, and whether they are on by default
CATEGORIES = {
    "architecture": True, "dungeons": True, "clutter": True, "landscape": True, "furniture": True,
    "armor": True, "weapons": True, "creatures": True, "characters": False, "vehicles": True,
    "nvdlc01": True, "nvdlc02": True, "nvdlc03": True, "nvdlc04": True, "dlc04": True,
    "trees": True, "pipboy3000": False, "effects": False, "interface": False, "sky": False,
}
SKIP_PARTS = ("\\lod\\", "\\interface\\", "\\menus\\", "\\fonts\\", "\\sky\\")
# texture-set suffixes that are not colour/normal maps (glow, environment, skin tint, height, metal, ...)
SKIP_SUFFIX = ("_g", "_glow", "_e", "_m", "_em", "_sk", "_hl", "_p", "_r", "_metal", "_d_e", "_cube", "_s")


# ----------------------------------------------------------------------------------- archives
class BSA:
    """Fallout 3 / New Vegas BSA (version 103/104) reader."""
    DIR_NAMES, FILE_NAMES, COMPRESSED, EMBED_NAMES = 0x1, 0x2, 0x4, 0x100

    def __init__(self, path: Path):
        self.path = path
        self.entries: dict[str, tuple[int, int, bool]] = {}
        with open(path, "rb") as f:
            magic, version, folder_off, self.flags, folders, files, _fnl, file_name_len = struct.unpack("<4sIIIIIII", f.read(32))
            if magic[:3] != b"BSA" or version not in (103, 104):
                raise ValueError(f"not a FO3/FNV BSA: {path}")
            f.seek(folder_off)
            counts = [struct.unpack("<QII", f.read(16))[1] for _ in range(folders)]
            recs, names_dirs = [], []
            for i in range(folders):
                name = ""
                if self.flags & self.DIR_NAMES:
                    n = f.read(1)[0]
                    name = f.read(n).rstrip(b"\0").decode("latin-1").lower()
                names_dirs.append(name)
                for _ in range(counts[i]):
                    _h, size, off = struct.unpack("<QII", f.read(16))
                    recs.append((i, size, off))
            names = f.read(file_name_len).split(b"\0")[:files] if self.flags & self.FILE_NAMES else []
        default = bool(self.flags & self.COMPRESSED)
        for k, (i, size, off) in enumerate(recs):
            comp = default ^ bool(size & 0x40000000)
            self.entries[names_dirs[i] + "\\" + names[k].decode("latin-1").lower()] = (off, size & 0x3FFFFFFF, comp)

    def read(self, key: str) -> bytes:
        off, size, comp = self.entries[key]
        with open(self.path, "rb") as f:
            f.seek(off)
            if self.flags & self.EMBED_NAMES:
                n = f.read(1)[0]
                f.read(n)
                size -= n + 1
            if comp:
                orig = struct.unpack("<I", f.read(4))[0]
                return zlib.decompress(f.read(size - 4), bufsize=orig)
            return f.read(size)


class GameTextures:
    """All textures of the game: BSA archives (vanilla + DLC + mods), loose Data\\textures wins."""

    def __init__(self, data: Path):
        self.data = data
        self.where: dict[str, object] = {}
        bsas = sorted(data.glob("*.bsa"), key=lambda p: (not p.name.lower().startswith("fallout"), p.name.lower()))
        for p in bsas:
            try:
                arc = BSA(p)
            except Exception:
                continue
            for k in arc.entries:
                if k.startswith("textures\\") and k.endswith(".dds"):
                    self.where[k] = arc
        loose = data / "textures"
        if loose.is_dir():
            for f in loose.rglob("*.dds"):
                self.where[str(f.relative_to(data)).replace("/", "\\").lower()] = f

    def read(self, key: str) -> bytes:
        src = self.where[key]
        return src.read_bytes() if isinstance(src, Path) else src.read(key)

    def image(self, key: str) -> Image.Image:
        return Image.open(io.BytesIO(self.read(key))).convert("RGBA")


# ----------------------------------------------------------------------------------- maps
def normal_partner(colour_key: str) -> str:
    """x.dds / x_d.dds -> x_n.dds"""
    base = colour_key[:-4]
    return (base[:-2] if base.endswith("_d") else base) + "_n.dds"


def green_down(normal_rgb: np.ndarray) -> bool:
    """True if the normal map's green channel points down (DirectX style, vanilla FNV).
    A correctly signed normal map is a consistent gradient field (low curl); one wrong axis is not."""
    n = normal_rgb.astype(np.float32) / 255.0 * 2.0 - 1.0
    nz = np.clip(n[..., 2], 0.15, 1.0)
    p, q = -n[..., 0] / nz, -n[..., 1] / nz
    curl = lambda pp, qq: float(np.abs(np.diff(pp, axis=0)[:, :-1] - np.diff(qq, axis=1)[:-1, :]).mean())
    return not (curl(p, -q) < curl(p, q) * 0.97)


def detail_normals(base_rgb: np.ndarray, colour_rgb: np.ndarray, down: bool, strength: float) -> np.ndarray:
    """Adds the fine detail of an (AI-)upscaled colour map to a normal map of the same size:
    brightness high-passed at ~2 px (cracks, chips, louvre edges; not paint areas) is treated as
    height (dark = recessed), turned into slopes and blended in (UDN). Large shapes stay untouched."""
    import cv2
    lum = colour_rgb.astype(np.float32) @ np.array([0.299, 0.587, 0.114], np.float32) / 255.0
    fine = lum - cv2.GaussianBlur(lum, (0, 0), 2.0)
    fine = np.clip(fine / max(float(np.percentile(np.abs(fine), 99)), 1e-4), -1, 1)
    dzdx = cv2.Sobel(fine, cv2.CV_32F, 1, 0, ksize=3) / 8.0
    dzdy = cv2.Sobel(fine, cv2.CV_32F, 0, 1, ksize=3) / 8.0     # image rows grow downwards
    k = 2.0 * strength
    dx = -dzdx * k
    dy = (-dzdy if down else dzdy) * k
    n = base_rgb.astype(np.float32) / 255.0 * 2.0 - 1.0
    n[..., 0] += dx
    n[..., 1] += dy
    n /= np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-6)
    return np.clip((n * 0.5 + 0.5) * 255.0 + 0.5, 0, 255).astype(np.uint8)


def fill_transparent(rgba: np.ndarray) -> np.ndarray:
    """RGB of a texture with its fully transparent pixels filled from the nearest visible colours
    (push-pull). Game textures keep black/junk colour under alpha 0; upscaled, it bleeds into the
    visible edge (dark fringes on leaves and fences). Alpha itself is untouched."""
    import cv2
    rgb = rgba[..., :3].astype(np.float32)
    # source = clearly opaque pixels only: the half-transparent edge band also gets the surface's
    # own colour (its original colour is partly the junk under the cut-out -> halo when scaled)
    m = (rgba[..., 3] >= 128).astype(np.float32)
    if m.min() > 0 or m.max() == 0:
        return rgba[..., :3].copy()
    have = m > 0
    filled = rgb.copy()
    acc = rgb * m[..., None]
    for sigma in (1, 2, 4, 8, 16, 32, 64, 128):
        c = cv2.GaussianBlur(acc, (0, 0), sigma, borderType=cv2.BORDER_REFLECT)
        w = cv2.GaussianBlur(m, (0, 0), sigma, borderType=cv2.BORDER_REFLECT)
        new = (~have) & (w > 1e-3)
        filled[new] = c[new] / w[new][:, None]
        have |= new
        if have.all():
            break
    filled[~have] = rgb[m > 0].mean(axis=0)
    return np.clip(filled + 0.5, 0, 255).astype(np.uint8)


def upscale_alpha(a: Image.Image, size: tuple[int, int]) -> Image.Image:
    """Transparency enlarged without a halo. Cut-outs (alpha essentially 0/255: leaves, fences)
    get their edge re-sharpened to ~1 px; a smooth filter alone leaves a wide half-transparent
    skirt plus a ringing outline that alpha tests and blending show as a halo. Genuinely soft
    alpha (smoke, gradients) stays smooth, only the ringing is removed."""
    src = np.asarray(a).astype(np.float32) / 255.0
    big = np.asarray(a.resize(size, Image.BICUBIC)).astype(np.float32) / 255.0
    soft_share = float(((src > 0.08) & (src < 0.92)).mean())
    # cut-outs: mostly 0/255 with a painted soft rim (the game alpha-tests it -> hard edge in game;
    # FNV foliage like nvdatepalmfrond has ~14% rim pixels). Truly soft alpha: smoke, fades, decals.
    if soft_share < 0.30:                                   # cut-out
        f = size[0] / a.width
        w = min(0.5, 0.75 / max(f, 1.0))                    # edge width ~1.5 output px
        t = np.clip((big - (0.5 - w)) / (2 * w), 0, 1)
        big = t * t * (3 - 2 * t)
    else:
        big = np.clip(big, 0, 1)
        big[big < 0.02] = 0.0
    return Image.fromarray((big * 255 + 0.5).astype(np.uint8), "L")


def frankot_chellappa(normal_rgb: np.ndarray) -> np.ndarray:
    """Height (0..1) integrated from a tangent-space normal map. FFT-based, so the result tiles
    exactly like the input. The green convention is detected per texture: a correctly signed
    normal map is a consistent gradient field (low curl); one wrongly signed axis is not.
    Vanilla FNV maps come out green-down (DirectX style); mods may differ."""
    n = normal_rgb.astype(np.float32) / 255.0 * 2.0 - 1.0
    nz = np.clip(n[..., 2], 0.15, 1.0)
    p = -n[..., 0] / nz          # dz/dx
    q = -n[..., 1] / nz          # dz/dy (image rows grow downwards; green-down convention)
    if not green_down(normal_rgb):
        q = -q                   # this map is green-up (OpenGL style)
    h, w = p.shape
    wx = np.fft.fftfreq(w) * 2 * np.pi
    wy = np.fft.fftfreq(h) * 2 * np.pi
    u, v = np.meshgrid(wx, wy)
    denom = u ** 2 + v ** 2
    denom[0, 0] = 1.0
    z = (-1j * u * np.fft.fft2(p) - 1j * v * np.fft.fft2(q)) / denom
    z[0, 0] = 0
    # high-pass: drop structure larger than ~1/8 of the texture. Integrating a whole texture
    # sheet otherwise yields mostly large slopes (drift), not the local relief parallax needs.
    r0 = 2 * np.pi / (max(w, h) / 8.0)
    z *= 1.0 - np.exp(-(denom / (r0 * r0)))
    height = np.real(np.fft.ifft2(z))
    lo, hi = np.percentile(height, 1), np.percentile(height, 99)
    return np.clip((height - lo) / max(hi - lo, 1e-6), 0, 1)


def roughness_from_spec(spec: np.ndarray, metal: np.ndarray | None = None, colour_rgb: np.ndarray | None = None) -> np.ndarray:
    """FNV normal-map alpha is a specular/gloss mask: bright = shiny. 0..1 roughness.
    DXT1 normal maps have no alpha channel (spec == 255 everywhere): treat constant-255 alpha as
    unmasked matte (~0.84 roughness) unless metalness indicates bare metal!"""
    if spec.min() >= 250:
        s = np.full(spec.shape, 0.12, dtype=np.float32)
        if metal is not None:
            s = np.where(metal > 0.25, 0.75 * metal, s)
    else:
        s = spec.astype(np.float32) / 255.0
    r = np.clip(0.92 - 0.72 * np.power(s, 0.75), 0.18, 0.95)
    if metal is not None:
        r = np.where(metal > 0.25, np.clip(r - 0.14 * metal * s, 0.12, 0.92), r)
    if colour_rgb is not None:
        import cv2
        lum = colour_rgb.astype(np.float32) @ np.array([0.299, 0.587, 0.114], np.float32) / 255.0
        local = cv2.GaussianBlur(lum, (0, 0), 4.0)
        cav = np.clip((local - lum) / np.maximum(local, 0.06), 0.0, 1.0)
        r = np.clip(r + cav * 0.14, 0.12, 0.96)
    return r


_DIELECTRIC_HINTS = (
    "landscape\\", "trees\\", "characters\\", "creatures\\", "rock", "cliff", "boulder", "canyon",
    "dirt", "sand", "mud", "grass", "leaf", "bark", "wood", "plank", "lumber", "log", "crate",
    "brick", "plaster", "stucco", "concrete", "cement", "sidewalk", "asphalt", "road", "rubble",
    "paper", "book", "poster", "sign_paper", "cardboard", "cloth", "fabric", "carpet", "rug",
    "curtain", "mattress", "pillow", "leather", "hide", "skin", "hair", "meat", "gore", "bone",
    "glass", "window", "water", "plastic", "rubber", "tire", "ceramic", "tile_floor",
)
_STRONG_METAL_HINTS = (
    "metal", "steel", "iron", "chrome", "brass", "copper", "bronze", "gold", "silver", "tin",
    "aluminum", "alu", "gun", "rifle", "pistol", "revolver", "shotgun", "smg", "minigun",
    "laser", "plasma", "gauss", "flamer", "launcher", "ammo", "casing", "bullet", "shell",
    "grenade", "mine", "knife", "blade", "machete", "sword", "bumper", "wrench", "hammer",
    "scalpel", "forceps", "tray", "can0", "tincan", "turret", "robot", "securotron", "protectron",
    "eyebot", "robobrain", "sentry", "gutsy", "powerarmor", "vault", "pipe", "duct", "vent",
    "corrugated", "chainlink", "rebar", "girder", "beam", "rivet", "locker", "safe", "fridge",
    "stove", "oven", "sink_metal", "radiator", "generator", "engine", "machinery", "terminal",
    "pipboy", "bottle_cap", "caps",
)
_WARM_METAL_HINTS = ("brass", "copper", "bronze", "gold", "casing", "ammo", "shell", "sunset", "lucky38", "casino", "ornate", "trim")


def synthesise_normal(colour_rgb: np.ndarray, strength: float = 0.65) -> np.ndarray:
    """Synthesise a DirectX-convention (green-down, matching vanilla FNV _n.dds) tangent-space normal
    map + estimated specular alpha from a diffuse colour map when the asset has no _n.dds."""
    import cv2
    lum = colour_rgb.astype(np.float32) @ np.array([0.299, 0.587, 0.114], np.float32) / 255.0
    fine = lum - cv2.GaussianBlur(lum, (0, 0), 1.6)
    med = lum - cv2.GaussianBlur(lum, (0, 0), 5.0)
    hmap = 0.65 * fine + 0.35 * med
    scale = max(float(np.percentile(np.abs(hmap), 99)), 1e-4)
    hmap = np.clip(hmap / scale, -1.0, 1.0)
    dzdx = cv2.Sobel(hmap, cv2.CV_32F, 1, 0, ksize=3) / 8.0
    dzdy = cv2.Sobel(hmap, cv2.CV_32F, 0, 1, ksize=3) / 8.0
    k = 2.2 * strength
    nx = -dzdx * k
    ny = -dzdy * k   # DirectX green-down
    nz = np.ones_like(nx)
    inv = 1.0 / np.maximum(np.sqrt(nx * nx + ny * ny + nz * nz), 1e-6)
    rgb = np.stack([(nx * inv * 0.5 + 0.5) * 255.0,
                    (ny * inv * 0.5 + 0.5) * 255.0,
                    (nz * inv * 0.5 + 0.5) * 255.0], axis=-1)
    rgb_f = colour_rgb.astype(np.float32) / 255.0
    cmax = rgb_f.max(axis=-1)
    sat = (cmax - rgb_f.min(axis=-1)) / np.maximum(cmax, 1e-4)
    spec = np.clip((0.25 + 0.55 * lum * (1.0 - 0.5 * sat)) * 255.0, 12.0, 235.0)
    out = np.empty((*lum.shape, 4), dtype=np.uint8)
    out[..., :3] = np.clip(rgb + 0.5, 0, 255).astype(np.uint8)
    out[..., 3] = spec.astype(np.uint8)
    return out


def metalness_from_textures(diffuse_key: str, colour_rgb: np.ndarray | None, spec_alpha: np.ndarray | None,
                            env_mask: np.ndarray | None = None) -> np.ndarray:
    """Estimate a 0..1 per-pixel PBR metalness map (<name>_metal.png) for Fallout: New Vegas textures.
    Combines BSA _m/_em reflection masks, normal-map specular alpha, path/material priors, and
    chromaticity (bare steel/chrome vs warm brass/copper vs dielectric wood/rust/paint/stone)."""
    k = diffuse_key.lower()
    if colour_rgb is not None:
        h, w = colour_rgb.shape[:2]
    elif spec_alpha is not None:
        h, w = spec_alpha.shape[:2]
    else:
        return np.zeros((4, 4), dtype=np.float32)

    is_window_or_glass = ("window" in k or "glass" in k) and "frame" not in k
    if is_window_or_glass:
        return np.zeros((h, w), dtype=np.float32)

    strong_metal = any(t in k for t in _STRONG_METAL_HINTS)
    dielectric = any(t in k for t in _DIELECTRIC_HINTS) and not strong_metal
    if dielectric and env_mask is None:
        return np.zeros((h, w), dtype=np.float32)

    if strong_metal:
        prior = 0.92
    elif any(k.startswith(f"textures\\{cat}\\") for cat in ("weapons", "vehicles", "pipboy3000")):
        prior = 0.80
    elif any(k.startswith(f"textures\\{cat}\\") for cat in ("armor", "clutter", "dungeons", "furniture", "architecture", "nvdlc01", "nvdlc03", "nvdlc04")):
        prior = 0.52 if not dielectric else 0.15
    else:
        prior = 0.0

    if prior <= 0.0 and env_mask is None:
        return np.zeros((h, w), dtype=np.float32)

    spec = (spec_alpha.astype(np.float32) / 255.0) if spec_alpha is not None else np.full((h, w), 0.45, np.float32)
    if colour_rgb is not None:
        rgb = colour_rgb.astype(np.float32) / 255.0
        r, g, b = rgb[..., 0], rgb[..., 1], rgb[..., 2]
        cmax = np.maximum(np.maximum(r, g), b)
        cmin = np.minimum(np.minimum(r, g), b)
        sat = (cmax - cmin) / np.maximum(cmax, 1e-4)
        lum = 0.299 * r + 0.587 * g + 0.114 * b

        # Bare steel / iron / chrome / brushed aluminum: low chroma, moderate brightness
        achromatic = np.clip((0.28 - sat) / 0.20, 0.0, 1.0) * np.clip((lum - 0.07) / 0.14, 0.0, 1.0)
        # Brass / gold / copper / shell casings: warm yellow-gold (G close to R, B lower), NOT dark reddish rust/wood
        warm_prior = 1.0 if any(w_hint in k for w_hint in _WARM_METAL_HINTS) else 0.55
        g_ratio = g / np.maximum(r, 1e-4)
        warm_metal = (
            np.clip((r - b - 0.06) / 0.18, 0.0, 1.0)
            * np.clip(1.0 - np.abs(g_ratio - 0.76) / 0.20, 0.0, 1.0)
            * np.clip((lum - 0.16) / 0.20, 0.0, 1.0)
            * warm_prior
        )
        # Rust / wood / dirt rejection: reddish-brown hue (R >> G > B) with low-to-mid specular is oxidized rust or wood!
        rust_or_wood = np.clip((r - g - 0.07) / 0.14, 0.0, 1.0) * np.clip((0.55 - spec) / 0.30, 0.0, 1.0)
        chroma_metal = np.maximum(achromatic, warm_metal) * (1.0 - 0.90 * rust_or_wood)
    else:
        chroma_metal = np.ones((h, w), dtype=np.float32) * 0.6

    spec_gate = np.clip((spec - 0.20) / 0.38, 0.0, 1.0)
    metal = prior * chroma_metal * (0.25 + 0.75 * spec_gate)

    if env_mask is not None:
        em = env_mask.astype(np.float32) / 255.0
        if em.shape[:2] != (h, w):
            em = np.asarray(Image.fromarray(env_mask).resize((w, h), Image.BILINEAR), np.float32) / 255.0
        # Authored BSA _m/_em reflection mask directly highlights metallic receiver/trim/chrome parts
        metal = np.maximum(metal, np.clip(em * 1.15, 0.0, 1.0) * (0.45 + 0.55 * chroma_metal))

    # Push clean metals toward 1 and clean dielectrics toward 0 (PBR metalness is mostly binary outside transitions)
    metal = np.clip((metal - 0.22) / 0.52, 0.0, 1.0)
    metal = metal * metal * (3.0 - 2.0 * metal)
    return metal


def renormalise(rgb: np.ndarray) -> np.ndarray:
    n = rgb.astype(np.float32) / 255.0 * 2.0 - 1.0
    n /= np.maximum(np.linalg.norm(n, axis=-1, keepdims=True), 1e-6)
    return np.clip((n * 0.5 + 0.5) * 255.0 + 0.5, 0, 255).astype(np.uint8)


def resize_straight(img: Image.Image, size: tuple[int, int], resample=Image.LANCZOS) -> Image.Image:
    """Resize without premultiplied alpha. Pillow resamples RGBA premultiplied by alpha; for normal
    maps the alpha is a specular mask, not opacity, so where it is ~0 (matte dirt, sand) the RGB was
    crushed to garbage - normals pointing into the surface, black terrain. Channels are resized
    one by one instead."""
    if img.mode != "RGBA":
        return img.resize(size, resample)
    return Image.merge("RGBA", [c.resize(size, resample) for c in img.split()])


def matches_source(src: Image.Image, big: Image.Image) -> bool:
    """False when an upscaled image is not its source: the 2026-11-18/19 runs saved ~3% of the
    colour maps with ANOTHER texture's upscale (water tank -> grime, chandelier -> graffiti).
    At 48-64 px: luminance correlation over the whole image, mean colour difference over the
    visible (alpha > 16) pixels. Calibrated on all 7813 upgraded maps (swaps checked by eye)."""
    a = np.asarray(src.convert("RGBA").resize((64, 64), Image.BOX), np.float32)
    b = np.asarray(big.convert("RGBA").resize((64, 64), Image.BOX), np.float32)
    mask = a[..., 3] > 16
    if mask.mean() < 0.05: mask[:] = True
    mad = float(np.abs(a[..., :3] - b[..., :3])[mask].mean())
    la = np.asarray(src.convert("L").resize((48, 48)), np.float32)
    lb = np.asarray(big.convert("L").resize((48, 48)), np.float32)
    if la.std() < 3 or lb.std() < 3:
        return abs(float(la.mean() - lb.mean())) < 25
    corr = float(np.corrcoef(la.ravel(), lb.ravel())[0, 1])
    if corr < 0.15: return False
    if corr < 0.3 and mad > 5: return False
    if corr < 0.5 and mad > 25: return False
    return True


def save_png(img: Image.Image, key: str, suffix: str, written: list[str]) -> None:
    rel = Path(key).with_suffix("")
    out = OUT_DIR / (str(rel)[len("textures\\"):] + suffix + ".png")
    out.parent.mkdir(parents=True, exist_ok=True)
    # temporary file + replace, retried: a file written moments ago can be briefly held by Windows
    # (virus scanner, search indexer) - a direct overwrite then failed with "Invalid argument"
    tmp = out.with_name(out.stem + f".tmp{threading.get_ident()}.png")
    img.save(tmp, optimize=False, compress_level=1)
    for attempt in range(20):
        try:
            os.replace(tmp, out)
            break
        except OSError:
            if attempt == 19:
                tmp.unlink(missing_ok=True)
                raise
            time.sleep(0.25)
    written.append(str(out.relative_to(OUT_DIR)))


# ----------------------------------------------------------------------------------- worker
class Job:
    def __init__(self, opts: dict, log, progress, stop: threading.Event):
        self.o, self.progress, self.stop = opts, progress, stop
        WORK.mkdir(parents=True, exist_ok=True)
        logfile = WORK / "material_upgrade.log"

        def log_both(msg: str, _ui=log):
            _ui(msg)
            try:
                with open(logfile, "a", encoding="utf-8") as fh:
                    fh.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")
            except OSError:
                pass
        self.log = log_both
        self.proc: subprocess.Popen | None = None

    def run(self) -> None:
        t0 = time.time()
        self.log("Reading the game's texture archives ...")
        tex = GameTextures(Path(self.o["data"]))
        diffuse, normals, pbr_only = self.select(tex)
        if not self.o["upscale"]:
            self.log(f"PBR-maps-only mode (no colour upscaling): {len(pbr_only)} texture sets selected")
        else:
            self.log(f"{len(diffuse)} colour maps and {len(normals)} normal maps selected")
        manifest = json.loads(MANIFEST.read_text()) if MANIFEST.exists() else {"files": []}
        written: list[str] = []
        OUT_DIR.mkdir(parents=True, exist_ok=True)
        (OUT_DIR / ".gdignore").write_text("")   # keep the Godot editor from importing thousands of PNGs
        total = len(pbr_only) if not self.o["upscale"] else (len(diffuse) + len(normals))
        done = 0
        self.normals_todo = set(normals)     # normal maps still to process (the colour stage takes its partners)
        try:
            if not self.o["upscale"]:
                # Fast CPU-only PBR map generation (normals, metalness, roughness, height) without SeedVR2!
                if pbr_only and not self.stop.is_set():
                    n_threads = max(1, (os.cpu_count() or 4) - 2)
                    self.log(f"Generating PBR maps on {n_threads} CPU threads ...")
                    from concurrent.futures import ThreadPoolExecutor, as_completed
                    with ThreadPoolExecutor(n_threads) as ex:
                        futs = [ex.submit(self.pbr_only_set, tex, dkey, nkey, written) for dkey, nkey in pbr_only]
                        for fu in as_completed(futs):
                            done += 1
                            self.progress(min(done, total), total, t0)
                            if self.stop.is_set():
                                for other in futs: other.cancel()
                                break
            else:
                # 1) colour maps (AI upscale on the GPU, grouped by size: one model load per group); each
                #    one immediately gets its normal, metalness, roughness and height map -> complete sets
                if diffuse:
                    done = self.colour_maps(tex, diffuse, written, done, total, t0)
                # 2) remaining normal maps (their colour map is already large or not selected): CPU only
                rest = [k for k in normals if k in self.normals_todo]
                if rest and not self.stop.is_set():
                    self.log(f"Processing {len(rest)} remaining normal maps on {max(1, (os.cpu_count() or 4) - 2)} CPU threads ...")
                    from concurrent.futures import ThreadPoolExecutor, as_completed
                    with ThreadPoolExecutor(max(1, (os.cpu_count() or 4) - 2)) as ex:
                        futs = [ex.submit(self.normal_map, tex, k, written) for k in rest]
                        for fu in as_completed(futs):
                            done += 1
                            self.progress(min(done, total), total, t0)
                            if self.stop.is_set():
                                for other in futs: other.cancel()
                                break
        finally:
            manifest["files"] = sorted(set(manifest["files"]) | set(written))
            MANIFEST.write_text(json.dumps(manifest, indent=1))
        self.log(f"Wrote {len(written)} files in {(time.time() - t0) / 60:.1f} min")
        if self.o["apply"] and not self.stop.is_set():
            self.apply()

    def _pbr_needs_work(self, dkey: str, nkey: str) -> bool:
        if self.o["force"]:
            return True
        dstem = dkey[9:-4] if dkey else (nkey[9:-6] if nkey else "")
        nstem = nkey[9:-4] if nkey else (dstem + "_n")
        if self.o["normals"] and not (OUT_DIR / (nstem + ".png")).exists():
            return True
        if self.o["roughness"] and not (OUT_DIR / (dstem + "_r.png")).exists():
            return True
        if self.o.get("metalness", True) and not (OUT_DIR / (dstem + "_metal.png")).exists():
            return True
        if self.o["height"] and not (OUT_DIR / (dstem + "_p.png")).exists():
            return True
        return False

    # which textures, skipping what is already upgraded unless forced
    def select(self, tex: GameTextures) -> tuple[list[str], list[str], list[tuple[str, str]]]:
        cats = {c for c, on in self.o["categories"].items() if on}
        diffuse, normals, pbr_only = [], [], []
        seen_n: set[str] = set()
        for key in sorted(tex.where):
            parts = key.split("\\")
            if len(parts) < 3 or parts[1] not in cats or any(s in key for s in SKIP_PARTS):
                continue
            stem = key[:-4]
            if not self.o["upscale"]:
                if stem.endswith("_n") or stem.endswith(SKIP_SUFFIX):
                    continue
                nkey = normal_partner(key)
                has_n = nkey in tex.where
                if has_n:
                    seen_n.add(nkey)
                if self._pbr_needs_work(key, nkey if has_n else ""):
                    pbr_only.append((key, nkey if has_n else ""))
                continue
            if stem.endswith("_n"):
                if self.o["normals"] and (self.o["force"] or not (OUT_DIR / (stem[9:] + ".png")).exists()):
                    normals.append(key)
            elif not stem.endswith(SKIP_SUFFIX):
                if self.o["upscale"] and (self.o["force"] or not (OUT_DIR / (stem[9:] + ".png")).exists()):
                    diffuse.append(key)
        if not self.o["upscale"]:
            # Also catch standalone _n.dds whose colour map wasn't in the same folder/archive
            for key in sorted(tex.where):
                parts = key.split("\\")
                if len(parts) < 3 or parts[1] not in cats or any(s in key for s in SKIP_PARTS):
                    continue
                if key[:-4].endswith("_n") and key not in seen_n:
                    dkey = key[:-6] + "_d.dds" if (key[:-6] + "_d.dds") in tex.where else key[:-6] + ".dds"
                    if self._pbr_needs_work(dkey, key):
                        pbr_only.append((dkey if dkey in tex.where else "", key))
        lim = self.o["limit"]
        if lim > 0:
            diffuse, normals, pbr_only = diffuse[:lim], normals[:lim], pbr_only[:lim]
        return diffuse, normals, pbr_only

    def factor_for(self, w: int, h: int) -> float:
        f = float(self.o["factor"])
        return min(f, self.o["max_size"] / max(w, h))

    def _read_env_mask(self, tex: GameTextures, diffuse_key: str) -> np.ndarray | None:
        base = diffuse_key[:-4]
        if base.endswith("_d"):
            base = base[:-2]
        for suf in ("_m.dds", "_em.dds"):
            mk = base + suf
            if mk in tex.where:
                try:
                    return np.asarray(tex.image(mk).convert("L"))
                except Exception:
                    pass
        return None

    def pbr_only_set(self, tex: GameTextures, dkey: str, nkey: str, written: list[str]) -> None:
        """Generate normal (_n), metalness (_metal), roughness (_r) and/or height (_p) maps without AI
        colour upscaling. Reuses existing upscaled overrides in godot/overrides/textures when present."""
        try:
            col_img: Image.Image | None = None
            if dkey:
                ov_c = OUT_DIR / (dkey[9:-4] + ".png")
                if ov_c.exists():
                    col_img = Image.open(ov_c).convert("RGBA")
                elif dkey in tex.where:
                    col_img = tex.image(dkey)
            col_rgb = np.asarray(col_img.convert("RGB")) if col_img is not None else None

            n_arr: np.ndarray | None = None
            target_n_key = nkey if nkey else normal_partner(dkey)
            ov_n = OUT_DIR / (target_n_key[9:-4] + ".png")
            if ov_n.exists() and not self.o["force"]:
                n_img = Image.open(ov_n).convert("RGBA")
                if col_img is not None and n_img.size != col_img.size:
                    n_img = resize_straight(n_img, col_img.size)
                n_arr = np.asarray(n_img).copy()
            elif nkey and nkey in tex.where:
                n_img = tex.image(nkey)
                if col_img is not None and n_img.size != col_img.size:
                    n_img = resize_straight(n_img, col_img.size)
                n_arr = np.asarray(n_img).copy()
                n_arr[..., :3] = renormalise(n_arr[..., :3])
                if col_rgb is not None and self.o.get("detail", True):
                    n_arr[..., :3] = detail_normals(n_arr[..., :3], col_rgb, green_down(n_arr[..., :3]),
                                                    float(self.o.get("detail_strength", 0.5)))
                if self.o["normals"]:
                    save_png(Image.fromarray(n_arr, "RGBA"), nkey, "", written)
            elif col_rgb is not None:
                # Asset has no _n.dds in the game archives: synthesise tangent-space normal + spec alpha!
                if min(col_rgb.shape[0], col_rgb.shape[1]) < 16:
                    return
                n_arr = synthesise_normal(col_rgb, float(self.o.get("detail_strength", 0.5)) + 0.25)
                if self.o["normals"]:
                    save_png(Image.fromarray(n_arr, "RGBA"), target_n_key, "", written)

            if n_arr is None:
                return
            out_dkey = dkey if dkey else (nkey[:-6] + "_d.dds" if (nkey[:-6] + "_d.dds") in tex.where else nkey[:-6] + ".dds")
            env_m = self._read_env_mask(tex, out_dkey)
            metal = metalness_from_textures(out_dkey, col_rgb, n_arr[..., 3], env_m)
            if self.o.get("metalness", True):
                save_png(Image.fromarray((metal * 255.0 + 0.5).astype(np.uint8), "L"), out_dkey, "_metal", written)
            if self.o["roughness"]:
                rmap = roughness_from_spec(n_arr[..., 3], metal, col_rgb)
                save_png(Image.fromarray((rmap * 255.0 + 0.5).astype(np.uint8), "L"), out_dkey, "_r", written)
            if self.o["height"]:
                save_png(Image.fromarray((frankot_chellappa(n_arr[..., :3]) * 255).astype(np.uint8), "L"), out_dkey, "_p", written)
        except Exception as e:
            self.log(f"  skipped {dkey or nkey}: {e}")

    def normal_map(self, tex: GameTextures, key: str, written: list[str], colour: Image.Image | None = None) -> None:
        """Normal map -> upscaled normal, metalness, roughness, height. With the upscaled colour map given,
        its fine detail goes into the normal map first (one save, one height integration)."""
        try:
            img = tex.image(key)
        except Exception as e:
            self.log(f"  skipped {key}: {e}")
            return
        w, h = img.size
        f = self.factor_for(w, h) if self.o["upscale"] else 1.0
        rgba = np.asarray(img)
        col_rgb = np.asarray(colour.convert("RGB")) if colour is not None else None
        if f >= 1.5 or colour is not None:
            size = colour.size if colour is not None else (round(w * f), round(h * f))
            big = resize_straight(img, size)
            arr = np.asarray(big).copy()
            arr[..., :3] = renormalise(arr[..., :3])
            if col_rgb is not None:
                arr[..., :3] = detail_normals(arr[..., :3], col_rgb, green_down(arr[..., :3]),
                                              float(self.o.get("detail_strength", 0.5)))
            save_png(Image.fromarray(arr, "RGBA"), key, "", written)
            rgba = arr
        # the maps belong to the colour map: x_n.dds pairs with x_d.dds or x.dds (whichever exists)
        diffuse_key = key[:-6] + "_d.dds" if (key[:-6] + "_d.dds") in tex.where else key[:-6] + ".dds"
        if col_rgb is None and diffuse_key in tex.where:
            try:
                cimg = tex.image(diffuse_key)
                if cimg.size != (rgba.shape[1], rgba.shape[0]):
                    cimg = cimg.resize((rgba.shape[1], rgba.shape[0]), Image.BILINEAR)
                col_rgb = np.asarray(cimg.convert("RGB"))
            except Exception:
                pass
        env_m = self._read_env_mask(tex, diffuse_key)
        metal = metalness_from_textures(diffuse_key, col_rgb, rgba[..., 3], env_m)
        if self.o.get("metalness", True):
            save_png(Image.fromarray((metal * 255.0 + 0.5).astype(np.uint8), "L"), diffuse_key, "_metal", written)
        if self.o["roughness"]:
            save_png(Image.fromarray((roughness_from_spec(rgba[..., 3], metal, col_rgb) * 255.0 + 0.5).astype(np.uint8), "L"), diffuse_key, "_r", written)
        if self.o["height"]:
            save_png(Image.fromarray((frankot_chellappa(rgba[..., :3]) * 255).astype(np.uint8), "L"), diffuse_key, "_p", written)

    def colour_maps(self, tex, keys, written, done, total, t0) -> int:
        groups: dict[tuple[int, int], list[tuple[str, Image.Image]]] = {}
        for key in keys:
            if self.stop.is_set(): return done
            try:
                img = tex.image(key)
            except Exception as e:
                self.log(f"  skipped {key}: {e}")
                done += 1
                continue
            w, h = img.size
            f = self.factor_for(w, h)
            big_enough = self.o.get("skip_large", 0) and max(w, h) >= self.o["skip_large"]
            if f < 1.5 or min(w, h) < 16 or big_enough:      # already big enough / tiny UI bits
                done += 1
                continue
            groups.setdefault((w, h), []).append((key, img))
        # The GPU upscales batch N+1 while CPU threads finish batch N (alpha, saving, normal/roughness/
        # height maps). Before, the GPU idled during all the CPU work: spiky usage, slow runs.
        from concurrent.futures import ThreadPoolExecutor, wait, FIRST_COMPLETED
        lock = threading.Lock()
        state = {"done": done, "failed": 0}
        pending = set()

        def finish(key, img, big, nkey):
            try:
                if not matches_source(img, big):
                    with lock:
                        state["failed"] += 1
                    self.log(f"  rejected {key}: the upscaled image does not match its source (not saved)")
                    with lock:
                        state["done"] += 2 if nkey else 1
                        self.progress(min(state["done"], total), total, t0)
                    return
                a = img.getchannel("A")
                if a.getextrema() != (255, 255):           # alpha: scaled separately, halo-free
                    big.putalpha(upscale_alpha(a, big.size))
                save_png(big, key, "", written)
                if nkey:                                   # its normal map: upscaled + colour detail, once
                    self.normal_map(tex, nkey, written, big if self.o.get("detail") else None)
                else:
                    # Either normal map was done in an earlier run OR this texture had no _n.dds in the BSA!
                    self.pbr_only_set(tex, key, normal_partner(key) if normal_partner(key) in tex.where else "", written)
                if self.o.get("compare"):
                    COMPARE.mkdir(parents=True, exist_ok=True)
                    name = key.split(chr(92))[-1][:-4]
                    img.save(COMPARE / f"{name}_1_original_{img.width}px.png")
                    img.resize(big.size, Image.LANCZOS).save(COMPARE / f"{name}_2_plain_resize_{big.width}px.png")
                    big.save(COMPARE / f"{name}_3_seedvr2_{big.width}px.png")
            except Exception as e:
                with lock:
                    state["failed"] += 1
                self.log(f"  failed {key}: {type(e).__name__}: {e}")
            with lock:
                state["done"] += 2 if nkey else 1
                self.progress(min(state["done"], total), total, t0)

        workers = max(2, (os.cpu_count() or 4) - 4)
        with ThreadPoolExecutor(workers) as ex:
            for (w, h), items in sorted(groups.items()):
                if self.stop.is_set():
                    break
                f = self.factor_for(w, h)
                self.log(f"Upscaling {len(items)} textures of {w}x{h} -> {round(w * f)}x{round(h * f)}")
                for chunk_start in range(0, len(items), self.o["chunk"]):
                    if self.stop.is_set():
                        break
                    chunk = items[chunk_start:chunk_start + self.o["chunk"]]
                    results = self.upscale(chunk, w, h, f)
                    while len(pending) > 64:   # bound the backlog (memory: ~16 MB per 2048 px texture)
                        _, pending = wait(pending, return_when=FIRST_COMPLETED)
                    for (key, img), big in zip(chunk, results):
                        if big is None:
                            with lock:
                                state["done"] += 1
                            continue
                        nkey = normal_partner(key)
                        if self.o["normals"] and nkey in getattr(self, "normals_todo", set()) and nkey in tex.where:
                            self.normals_todo.discard(nkey)
                        else:
                            nkey = ""
                        pending.add(ex.submit(finish, key, img, big, nkey))
            wait(pending)
        if state["failed"]:
            self.log(f"{state['failed']} textures failed (see above) - run again to retry them")
        return state["done"]

    def add_detail(self, tex: GameTextures, key: str, big: Image.Image, written: list[str]) -> None:
        """Fine detail of the upscaled colour map -> its normal map (and height map, so parallax matches)."""
        nkey = normal_partner(key)
        if nkey not in tex.where:
            return
        up_path = OUT_DIR / (nkey[len("textures\\"):-4] + ".png")
        try:
            normal = Image.open(up_path).convert("RGBA") if up_path.exists() else tex.image(nkey)
        except Exception as e:
            self.log(f"  detail skipped for {nkey}: {e}")
            return
        if normal.size != big.size:
            normal = resize_straight(normal, big.size)
        arr = np.asarray(normal).copy()
        down = green_down(arr[..., :3])
        if not up_path.exists():
            arr[..., :3] = renormalise(arr[..., :3])
        arr[..., :3] = detail_normals(arr[..., :3], np.asarray(big.convert("RGB")), down, float(self.o.get("detail_strength", 0.5)))
        save_png(Image.fromarray(arr, "RGBA"), nkey, "", written)
        if self.o["height"]:
            save_png(Image.fromarray((frankot_chellappa(arr[..., :3]) * 255).astype(np.uint8), "L"), key, "_p", written)
        if self.o.get("compare"):
            COMPARE.mkdir(parents=True, exist_ok=True)
            Image.fromarray(arr[..., :3]).save(COMPARE / f"{nkey.split(chr(92))[-1][:-4]}_5_with_colour_detail.png")

    # SeedVR2 on a folder of padded PNGs; Lanczos when the AI upscaler is off or fails
    def upscale(self, chunk, w, h, f):
        tw, th = round(w * f), round(h * f)
        if self.o["engine"] == "lanczos":
            return [Image.fromarray(fill_transparent(np.asarray(img))).resize((tw, th), Image.LANCZOS).convert("RGBA") for _, img in chunk]
        pad = max(8, round(min(w, h) * 0.0625))   # wrapped context for seamless tiling (6%: ~1/3 fewer pixels than 12.5%)
        src = WORK / "in"; dst = WORK / "out"
        for d in (src, dst):
            shutil.rmtree(d, ignore_errors=True); d.mkdir(parents=True)
        for i, (_, img) in enumerate(chunk):
            rgb = fill_transparent(np.asarray(img))   # no black under transparent pixels (edge fringes)
            Image.fromarray(np.pad(rgb, ((pad, pad), (pad, pad), (0, 0)), mode="wrap")).save(src / f"{i:05d}.png")
        res = round(min(w + 2 * pad, h + 2 * pad) * f)
        res -= res % 2
        cmd = [str(VENV_PY), str(SEEDVR2 / "inference_cli.py"), str(src), "--output", str(dst), "--output_format", "png",
               "--model_dir", str(MODELS), "--dit_model", self.o["model"], "--resolution", str(res),
               "--batch_size", "1", "--color_correction", "lab", "--cache_dit", "--cache_vae",
               "--attention_mode", self.o.get("attention", "sageattn_2"),
               # keep both models resident on the GPU between images: with caching on, SeedVR2 otherwise
               # parks them in CPU memory and copies ~20 GB back for every image (~30% of the time,
               # the spiky GPU usage). Falls back to "cpu" if VRAM runs out.
               "--dit_offload_device", self.o.get("offload", "cuda:0"), "--vae_offload_device", self.o.get("offload", "cuda:0")]
        if res > 1024:
            cmd += ["--vae_encode_tiled", "--vae_decode_tiled"]
        env = dict(os.environ, PYTHONUTF8="1", PYTHONIOENCODING="utf-8")   # SeedVR2 logs emoji (cp1252 pipes crash)
        self.proc = subprocess.Popen(cmd, cwd=str(SEEDVR2), stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env,
                                     text=True, encoding="utf-8", errors="replace",
                                     creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        tail: list[str] = []
        for line in self.proc.stdout:
            tail = (tail + [line.rstrip()])[-12:]
            if self.stop.is_set():
                self.proc.kill(); break
        code = self.proc.wait()
        self.proc = None
        out = []
        for i, (key, img) in enumerate(chunk):
            p = dst / f"{i:05d}.png"
            if not p.exists():
                out.append(None); continue
            big = Image.open(p).convert("RGB")
            sx, sy = big.width / (w + 2 * pad), big.height / (h + 2 * pad)
            crop = big.crop((round(pad * sx), round(pad * sy), round((pad + w) * sx), round((pad + h) * sy)))
            out.append(crop.resize((tw, th), Image.LANCZOS).convert("RGBA"))
        if code != 0 and not self.stop.is_set():
            self.log("SeedVR2 failed (exit %d):\n  %s" % (code, "\n  ".join(tail)))
            if all(o is None for o in out):
                if self.o.get("offload", "cuda:0") != "cpu":
                    self.log("Retrying with the models parked in CPU memory between images (less VRAM, slower)")
                    self.o["offload"] = "cpu"
                    return self.upscale(chunk, w, h, f)
                if self.o.get("attention", "sdpa") != "sdpa":
                    self.log("Retrying with standard attention (sdpa) for the rest of the run")
                    self.o["attention"] = "sdpa"
                    return self.upscale(chunk, w, h, f)
        return out

    def apply(self) -> None:
        self.log("Refreshing the renderer's model cache with the upgraded textures ...")
        r = subprocess.run([str(GODOT_EXE), "--resolution", "320x180", "--path", str(ROOT / "godot"), "-s",
                            "res://tools/apply_texture_upgrades.gd"], capture_output=True, text=True,
                           encoding="utf-8", errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        for line in r.stdout.splitlines():
            if line.startswith("[apply]"): self.log(line)


def remove_upgrade(log) -> None:
    if not MANIFEST.exists():
        log("No upgrade installed."); return
    files = json.loads(MANIFEST.read_text()).get("files", [])
    log(f"Restoring {len(files)} files ... (first the model cache, then the overrides)")
    # the cache must be restored from the originals: re-save with overrides hidden
    r = subprocess.run([str(GODOT_EXE), "--resolution", "320x180", "--path", str(ROOT / "godot"), "-s",
                        "res://tools/apply_texture_upgrades.gd", "--", "--revert"], capture_output=True, text=True,
                       encoding="utf-8", errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    for line in r.stdout.splitlines():
        if line.startswith("[apply]"): log(line)
    for rel in files:
        p = OUT_DIR / rel
        if p.exists(): p.unlink()
    MANIFEST.unlink()
    for d in sorted((p for p in OUT_DIR.rglob("*") if p.is_dir()), key=lambda p: len(p.parts), reverse=True):
        if not any(d.iterdir()): d.rmdir()
    log("Upgrade removed - the renderer uses the game's original textures again.")


# ----------------------------------------------------------------------------------- GUI
class App(tk.Tk):
    def __init__(self):
        super().__init__()
        self.title("FNV Material Upgrade")
        self.geometry("760x720")
        self.minsize(640, 600)
        self.msgs: queue.Queue = queue.Queue()
        self.stop = threading.Event()
        self.worker: threading.Thread | None = None
        pad = {"padx": 8, "pady": 4}

        top = ttk.LabelFrame(self, text="Source and models")
        top.pack(fill="x", **pad)
        self.data = tk.StringVar(value=str(GAME / "Data"))
        self.model = tk.StringVar(value="seedvr2_ema_7b_fp16.safetensors")
        self._path_row(top, "Game Data folder", self.data, 0)
        ttk.Label(top, text="SeedVR2 model").grid(row=1, column=0, sticky="w", padx=6)
        models = sorted(p.name for p in MODELS.glob("seedvr2_*")) or ["seedvr2_ema_7b_fp16.safetensors"]
        ttk.Combobox(top, textvariable=self.model, values=models, state="readonly", width=48).grid(row=1, column=1, sticky="w", pady=2)
        top.columnconfigure(1, weight=1)

        cat = ttk.LabelFrame(self, text="Texture folders")
        cat.pack(fill="x", **pad)
        self.cats = {}
        for i, (c, on) in enumerate(CATEGORIES.items()):
            v = tk.BooleanVar(value=on); self.cats[c] = v
            ttk.Checkbutton(cat, text=c, variable=v).grid(row=i // 5, column=i % 5, sticky="w", padx=6)

        opt = ttk.LabelFrame(self, text="What to do")
        opt.pack(fill="x", **pad)
        self.mode_var = tk.StringVar(value="full")
        self.upscale = tk.BooleanVar(value=True); self.normals = tk.BooleanVar(value=True)
        self.metal = tk.BooleanVar(value=True)
        self.height = tk.BooleanVar(value=True); self.rough = tk.BooleanVar(value=True)
        self.apply_v = tk.BooleanVar(value=True); self.force = tk.BooleanVar(value=False)
        self.factor = tk.StringVar(value="4"); self.max_size = tk.StringVar(value="2048")
        self.engine = tk.StringVar(value="seedvr2"); self.limit = tk.StringVar(value="0"); self.chunk = tk.StringVar(value="256")   # textures per SeedVR2 start (each start reloads the 16 GB model)
        self.skip_large = tk.StringVar(value="1024")
        self.attention = tk.StringVar(value="sageattn_2")
        self.compare = tk.BooleanVar(value=False)
        self.detail = tk.BooleanVar(value=True); self.detail_strength = tk.StringVar(value="0.5")

        def _on_mode_change():
            is_full = self.mode_var.get() == "full"
            self.upscale.set(is_full)
            if not is_full:
                self.normals.set(True); self.metal.set(True); self.rough.set(True)

        mrow = ttk.Frame(opt); mrow.grid(row=0, column=0, columnspan=3, sticky="w", padx=6, pady=(2, 6))
        ttk.Label(mrow, text="Workflow:").pack(side="left", padx=(0, 8))
        ttk.Radiobutton(mrow, text="Full Upgrade (Upscale colour + PBR maps)", variable=self.mode_var, value="full", command=_on_mode_change).pack(side="left", padx=(0, 14))
        ttk.Radiobutton(mrow, text="PBR Maps Only (Just generate Normals, Metal, Roughness & Height — fast, no AI upscale)", variable=self.mode_var, value="pbr", command=_on_mode_change).pack(side="left")

        ttk.Checkbutton(opt, text="Upscale colour maps", variable=self.upscale,
                        command=lambda: self.mode_var.set("full" if self.upscale.get() else "pbr")).grid(row=1, column=0, sticky="w", padx=6)
        ttk.Checkbutton(opt, text="Normal maps (_n: enhance + synthesise missing)", variable=self.normals).grid(row=1, column=1, sticky="w")
        ttk.Checkbutton(opt, text="Metalness maps (_metal)", variable=self.metal).grid(row=2, column=0, sticky="w", padx=6)
        ttk.Checkbutton(opt, text="Roughness maps (_r)", variable=self.rough).grid(row=2, column=1, sticky="w")
        ttk.Checkbutton(opt, text="Height / displacement maps (_p)", variable=self.height).grid(row=3, column=0, sticky="w", padx=6)
        ttk.Checkbutton(opt, text="Redo already upgraded textures / maps", variable=self.force).grid(row=3, column=1, sticky="w")
        ttk.Checkbutton(opt, text="Refresh renderer cache when done", variable=self.apply_v).grid(row=4, column=0, sticky="w", padx=6)
        drow = ttk.Frame(opt); drow.grid(row=7, column=0, columnspan=2, sticky="w", padx=6, pady=(0, 4))
        ttk.Checkbutton(drow, text="Add colour map's fine detail to normal maps", variable=self.detail).pack(side="left")
        ttk.Label(drow, text="  strength").pack(side="left")
        ttk.Combobox(drow, textvariable=self.detail_strength, values=["0.25", "0.5", "0.75", "1.0"], width=5, state="readonly").pack(side="left", padx=2)
        ttk.Checkbutton(opt, text="Save before/after copies for comparison", variable=self.compare).grid(row=6, column=0, sticky="w", padx=6)
        ttk.Button(opt, text="Open comparison folder", command=lambda: os.startfile(COMPARE) if COMPARE.exists() else None).grid(row=6, column=1, sticky="w")
        row = ttk.Frame(opt); row.grid(row=5, column=0, columnspan=2, sticky="w", padx=6, pady=4)
        ttk.Label(row, text="Scale").pack(side="left")
        ttk.Combobox(row, textvariable=self.factor, values=["2", "4"], width=4, state="readonly").pack(side="left", padx=(2, 12))
        ttk.Label(row, text="Max size").pack(side="left")
        ttk.Combobox(row, textvariable=self.max_size, values=["1024", "2048", "4096"], width=6, state="readonly").pack(side="left", padx=(2, 12))
        ttk.Label(row, text="Upscaler").pack(side="left")
        ttk.Combobox(row, textvariable=self.engine, values=["seedvr2", "lanczos"], width=9, state="readonly").pack(side="left", padx=(2, 12))
        ttk.Label(row, text="Attention").pack(side="left")
        ttk.Combobox(row, textvariable=self.attention, values=["sageattn_2", "sdpa"], width=10, state="readonly").pack(side="left", padx=(2, 12))
        ttk.Label(row, text="Skip colour maps from").pack(side="left")
        ttk.Combobox(row, textvariable=self.skip_large, values=["off", "1024", "2048"], width=5, state="readonly").pack(side="left", padx=(2, 12))
        ttk.Label(row, text="Test: only first").pack(side="left")
        ttk.Entry(row, textvariable=self.limit, width=6).pack(side="left", padx=2)
        ttk.Label(row, text="(0 = all)").pack(side="left")

        btn = ttk.Frame(self); btn.pack(fill="x", **pad)
        self.start_b = ttk.Button(btn, text="Start", command=self.start); self.start_b.pack(side="left")
        self.stop_b = ttk.Button(btn, text="Stop", command=self.request_stop, state="disabled"); self.stop_b.pack(side="left", padx=6)
        ttk.Button(btn, text="Open output folder", command=lambda: os.startfile(OUT_DIR) if OUT_DIR.exists() else None).pack(side="left", padx=6)
        ttk.Button(btn, text="Remove upgrade", command=self.remove).pack(side="right")

        self.bar = ttk.Progressbar(self, mode="determinate"); self.bar.pack(fill="x", **pad)
        self.status = tk.StringVar(value="Ready."); ttk.Label(self, textvariable=self.status).pack(anchor="w", padx=10)
        self.text = tk.Text(self, height=14, wrap="word"); self.text.pack(fill="both", expand=True, **pad)
        self.after(150, self.poll)
        if not VENV_PY.exists():
            self.log("The tool's Python environment is missing - run material_upgrade.bat (it sets it up).")
        if not (MODELS / self.model.get()).exists():
            self.log(f"Model not found in {MODELS} - the AI upscaler would download it on first use.")

    def _path_row(self, parent, label, var, r):
        ttk.Label(parent, text=label).grid(row=r, column=0, sticky="w", padx=6)
        ttk.Entry(parent, textvariable=var).grid(row=r, column=1, sticky="ew", pady=2)
        ttk.Button(parent, text="...", width=3, command=lambda: var.set(filedialog.askdirectory(initialdir=var.get()) or var.get())).grid(row=r, column=2, padx=4)

    def log(self, s: str): self.msgs.put(("log", s))

    def progress(self, done, total, t0):
        el = time.time() - t0
        eta = el / max(done, 1) * (total - done)
        self.msgs.put(("prog", (done, total, f"{done}/{total} textures  -  {el / 60:.1f} min elapsed, ~{eta / 60:.0f} min left")))

    def poll(self):
        try:
            while True:
                kind, v = self.msgs.get_nowait()
                if kind == "log":
                    self.text.insert("end", v + "\n"); self.text.see("end")
                elif kind == "prog":
                    self.bar["maximum"] = max(v[1], 1); self.bar["value"] = v[0]; self.status.set(v[2])
                elif kind == "done":
                    self.start_b["state"] = "normal"; self.stop_b["state"] = "disabled"; self.status.set(v)
        except queue.Empty:
            pass
        self.after(150, self.poll)

    def opts(self) -> dict:
        return {"data": self.data.get(), "model": self.model.get(), "categories": {c: v.get() for c, v in self.cats.items()},
                "upscale": self.upscale.get(), "normals": self.normals.get(), "metalness": self.metal.get(),
                "height": self.height.get(), "roughness": self.rough.get(), "apply": self.apply_v.get(), "force": self.force.get(),
                "factor": int(self.factor.get()), "max_size": int(self.max_size.get()), "engine": self.engine.get(),
                "limit": int(self.limit.get() or 0), "chunk": int(self.chunk.get() or 64),
                "skip_large": 0 if self.skip_large.get() == "off" else int(self.skip_large.get()), "compare": self.compare.get(), "attention": self.attention.get(),
                "detail": self.detail.get(), "detail_strength": float(self.detail_strength.get())}

    def start(self):
        if subprocess.run(["tasklist", "/FI", "IMAGENAME eq FalloutNV.exe"], capture_output=True, text=True).stdout.lower().count("falloutnv.exe"):
            messagebox.showwarning("FNV Material Upgrade", "Close Fallout New Vegas first - the renderer uses the same cache.")
            return
        self.stop.clear()
        self.start_b["state"] = "disabled"; self.stop_b["state"] = "normal"
        job = Job(self.opts(), self.log, self.progress, self.stop)

        def run():
            try:
                job.run()
                self.msgs.put(("done", "Stopped." if self.stop.is_set() else "Finished."))
            except Exception as e:
                import traceback
                self.log("Error: " + "".join(traceback.format_exception(e)))
                self.msgs.put(("done", "Failed - see the log."))
        self.worker = threading.Thread(target=run, daemon=True)
        self.worker.start()

    def request_stop(self):
        self.stop.set(); self.status.set("Stopping after the current step ...")

    def remove(self):
        if self.worker and self.worker.is_alive():
            messagebox.showinfo("FNV Material Upgrade", "Stop the running job first."); return
        if messagebox.askyesno("FNV Material Upgrade", "Remove all upgraded textures and maps, and restore the originals in the renderer's cache?"):
            threading.Thread(target=lambda: (remove_upgrade(self.log), self.msgs.put(("done", "Upgrade removed."))), daemon=True).start()


def headless(argv: list[str]) -> None:
    """--test N [--lanczos] [--pbr-only]: run without the window (for checks / batch PBR generation)."""
    pbr_only = "--pbr-only" in argv
    lim = int(argv[argv.index("--test") + 1]) if "--test" in argv else 0
    opts = {"data": str(GAME / "Data"), "model": "seedvr2_ema_7b_fp16.safetensors", "categories": dict(CATEGORIES),
            "upscale": not pbr_only, "normals": True, "metalness": True, "height": not ("--no-height" in argv), "roughness": True,
            "apply": "--apply" in argv, "force": "--force" in argv or ("--test" in argv and not pbr_only),
            "factor": 4, "max_size": 2048, "engine": "lanczos" if "--lanczos" in argv else "seedvr2",
            "limit": lim, "chunk": 256, "skip_large": 1024, "attention": "sdpa" if "--sdpa" in argv else "sageattn_2",
            "detail": True, "detail_strength": 0.5, "compare": "--compare" in argv}
    if "--only" in argv:
        opts["categories"] = {c: c == argv[argv.index("--only") + 1] for c in CATEGORIES}
    Job(opts, print, lambda d, t, t0: print(f"  {d}/{t}"), threading.Event()).run()


if __name__ == "__main__":
    if "--test" in sys.argv or "--pbr-only" in sys.argv:
        headless(sys.argv)
    else:
        App().mainloop()
