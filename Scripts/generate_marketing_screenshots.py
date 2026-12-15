#!/usr/bin/env python3
"""
DropSqueeze Mac App Store Marketing Screenshot & Paywall Review Generator.
Renders 2880x1800 (@2x from 1440x900) App Store marketing screenshots and
App Store Connect IAP/Subscription review screenshots using headless Google Chrome.
"""

from __future__ import annotations

import argparse
import base64
import concurrent.futures
import html
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Dict, List, Tuple

ROOT_DIR = Path(__file__).resolve().parent.parent
ICON_PATH = ROOT_DIR / "DropSqueeze/Resources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png"
CHROME_BIN = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
OXIPNG_BIN = "/opt/homebrew/bin/oxipng"

LATIN_LOCALES = {"en", "de", "fr", "es-ES", "it", "pt-BR"}

FORBIDDEN_MARKETING_TOKENS = [
    # Platform & hardware trademarks
    "iphone", "ipad", "ipod", "android", "windows", "macos", "macbook", "imac",
    "mac", "apple", "ios", "ipados", "retina", "icloud", "airdrop", "siri",
    "machine", "macro", "macchina", "máquina",
    # Competitor & third-party trademarks
    "wechat", "微信", "discord", "slack", "whatsapp", "telegram",
    "tinypng", "tinyjpg", "imageoptim", "handbrake", "squoosh",
    "photoshop", "figma", "sketch", "adobe", "dropbox", "google",
    # Misleading archive terms
    "unzip", "zip", "rar", "7z",
    # Multilingual price & free sensitive words
    "免费版", "免費版", "限免", "免费", "免費", "买断价", "買斷價", "价格", "價格", "定价", "定價", "特惠", "折扣", "优惠", "優惠",
    "freemium", "free", "pricing", "price", "cost", "cheap", "discount", "sale", "deal", "usd",
    "無料", "価格", "割引", "セール",
    "무료", "가격", "할인", "세일",
    "kostenlos", "gratis", "preis", "rabatt", "angebot",
    "gratuit", "gratuite", "prix", "remise", "promo", "solde",
    "gratuito", "gratuita", "precio", "descuento", "oferta",
    "prezzo", "sconto", "offerta",
    "grátis", "preço",
    "$", "¥", "€", "£", "₩",
]

ASCII_WORD_TOKENS = {
    "mac", "ios", "zip", "rar", "7z", "free", "sale", "deal", "cost", "usd",
    "price", "pricing", "cheap", "siri", "ipad", "ipod", "gratis", "preis",
    "prix", "promo", "solde", "oferta", "offerta",
}


def load_icon_data_uri() -> str:
    if not ICON_PATH.exists():
        raise FileNotFoundError(f"App icon not found: {ICON_PATH}")
    b64 = base64.b64encode(ICON_PATH.read_bytes()).decode("ascii")
    return f"data:image/png;base64,{b64}"


def extract_visible_text(html_doc: str) -> str:
    cleaned = re.sub(r"<style\b[^>]*>.*?</style>", " ", html_doc, flags=re.S | re.I)
    cleaned = re.sub(r"<script\b[^>]*>.*?</script>", " ", cleaned, flags=re.S | re.I)
    cleaned = re.sub(r"<!--.*?-->", " ", cleaned, flags=re.S)
    cleaned = re.sub(r"<[^>]+>", " ", cleaned)
    cleaned = html.unescape(cleaned)
    cleaned = re.sub(r"\s+", " ", cleaned).strip()
    return cleaned


def lint_marketing_text(lang: str, slide_name: str, html_doc: str) -> List[str]:
    visible = extract_visible_text(html_doc)
    lower = visible.lower()
    violations: List[str] = []
    for token in FORBIDDEN_MARKETING_TOKENS:
        if token in {"$","¥","€","£","₩"}:
            if token in visible:
                violations.append(f"[{lang}/{slide_name}] forbidden currency symbol '{token}' in: {visible}")
        elif token in ASCII_WORD_TOKENS:
            if re.search(rf"\b{re.escape(token)}\b", lower):
                violations.append(f"[{lang}/{slide_name}] forbidden token '{token}' in visible text")
        else:
            if token in lower:
                violations.append(f"[{lang}/{slide_name}] forbidden token '{token}' in visible text")

    if lang in LATIN_LOCALES:
        cjk_matches = re.findall(r"[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]+", visible)
        if cjk_matches:
            violations.append(f"[{lang}/{slide_name}] leaked CJK/Hangul text: {cjk_matches}")
    elif lang == "ko":
        hanzi_matches = re.findall(r"[\u4e00-\u9fff]+", visible)
        if hanzi_matches:
            violations.append(f"[{lang}/{slide_name}] leaked Hanzi text in Korean: {hanzi_matches}")

    return violations


LOCALES: Dict[str, Dict[str, dict]] = {
    "zh-Hans": {
        "common": {
            "brand": "秒压 DropSqueeze",
            "app_name": "DropSqueeze",
            "pro": "PRO",
        },
        "s1": {
            "kicker": "秒压 DropSqueeze",
            "headline": "一拖即压，<br>体积骤减 85%",
            "subtitle": "图片 · 视频 · GIF · SVG · PDF 全格式本地秒压<br>原文件始终安全保留",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100% 本地离线"],
            "pod_badge": "原文件无损保留 · 批量队列",
            "pod_title": "DropSqueeze 压缩舱",
            "pod_summary": "4 个文件 · 已省 116.8 MB",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "产品演示录屏_2026.mov", "sizes": "128.4 MB → 18.2 MB", "pct": "−86%"},
                {"kind": "image", "name": "首页设计稿_2x.png", "sizes": "6.4 MB → 820 KB", "pct": "−87%"},
                {"kind": "pdf", "name": "季度产品画册.pdf", "sizes": "18.6 MB → 3.1 MB", "pct": "−83%"},
                {"kind": "svg", "name": "品牌矢量图标.svg", "sizes": "412 KB → 98 KB", "pct": "−76%"},
            ],
            "btn_drag": "按住直接拖出全部",
            "btn_compare": "对比",
            "btn_copy": "复制全部",
            "modes": ["均衡", "更小", "高画质", "自定义"],
        },
        "s2": {
            "kicker": "常驻菜单栏 · 零感工作流",
            "headline": "复制即压缩，<br>顺手一键提字",
            "subtitle": "后台自动瘦身剪贴板截图，支持一键撤销与中/英/日离线文字识别",
            "pill_title": "压缩完成",
            "pill_pct": "−84%",
            "pill_sub": "已替换剪贴板 · 按 ⌘V 立即粘贴",
            "pill_ocr": "提取文字",
            "pill_re": "再压",
            "pill_undo": "撤销",
            "ocr_badge": "端侧离线 OCR",
            "ocr_copied": "已自动复制到剪贴板",
            "ocr_time": "0.3 秒识别 · 无需联网",
            "ocr_source_tag": "截屏区域自动识别",
            "ocr_source_sub": "Vision · 中 / 英 / 日混排文本即刻提取",
            "ocr_lines": [
                "2026 Q4 产品发布节奏",
                "1. 全格式本地编码引擎上线",
                "2. 端侧视觉识别中 / 英 / 日文字",
                "3. 原图安全保留 · 一键可撤销",
            ],
            "mb_sub": "极速静默媒体压缩",
            "mb_tab0": "概览",
            "mb_tab1": "设置",
            "mb_pulse": "已省 84% · 4.8 MB → 780 KB",
            "mb_c1_label": "今日已压缩",
            "mb_c1_val": "42 项",
            "mb_c1_sub": "无限处理",
            "mb_c2_label": "累计节省空间",
            "mb_c2_val": "14.6 GB",
            "mb_c2_sub": "本周省 2.84 GB",
            "mb_shelf_title": "剪贴板收集栏",
            "mb_shelf_sub": "已暂存 12 项 · 按 ⌘V 直接取用",
            "mb_shelf_state": "收集中",
        },
        "s3": {
            "kicker": "视频硬件转码 · 精准控体积",
            "headline": "精准指定 MB，<br>录屏一键静音",
            "subtitle": "硬件加速 H.264 / HEVC 多轮码率规划，自动剥离麦克风杂音，一次压进上传限制",
            "metrics": [
                {"val": "≤ 10 MB", "label": "邮件附件直传"},
                {"val": "≤ 25 MB", "label": "聊天分享无阻"},
                {"val": "静音压制", "label": "剥离音轨体积再降 40%"},
            ],
            "panel_title": "目标体积封顶与静音转码",
            "file_name": "功能演示录屏_4K.mov",
            "orig_label": "原体积",
            "orig_val": "146.2 MB",
            "out_label": "输出体积",
            "out_val": "23.8 MB",
            "pass_badge": "已达标 ≤ 25 MB",
            "pct_badge": "−84%",
            "ruler_left": "0 MB",
            "ruler_target": "目标上限 25 MB",
            "ruler_max": "自定义 0.1–5000 MB",
            "specs": ["录屏静音 · 无音轨", "HEVC 硬件编码", "720p · 30 fps", "多轮码率规划"],
            "presets_title": "8 大场景一键预设",
            "presets": [
                {"name": "均衡", "active": False},
                {"name": "聊天分享", "active": False},
                {"name": "高画质", "active": False},
                {"name": "邮件附件", "active": False},
                {"name": "网页发布", "active": False},
                {"name": "教程录屏 · 静音", "active": True},
                {"name": "清晰归档", "active": False},
                {"name": "自定义目标 MB", "active": False},
            ],
        },
        "s4": {
            "kicker": "画质对比工作台",
            "headline": "画质无损观感，卷帘肉眼可验",
            "subtitle": "原生 PNG 智能量化、MozJPEG 与 WebP 编码内核，前后画质与编码参数实时比对",
            "win_title": "画质与细节对比",
            "win_badge": "节省 4.18 MB",
            "win_file": "海湾日落主视觉_2880x1800.png",
            "seg_split": "卷帘对比",
            "seg_side": "并排对比",
            "btn_done": "完成",
            "tag_before_t": "原件 · 4.82 MB",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "压缩后 · 640 KB",
            "tag_after_s": "WebP · 节省 87%",
            "hint": "左右拖拽滑块对比画质细节 · 支持图片 / 视频 / PDF",
            "engines": ["PNG 智能量化 & 无损", "MozJPEG", "HEIC / WebP", "安全 SVG 精简"],
        },
        "s5": {
            "kicker": "内置视频轻编辑台",
            "headline": "录屏秒转高清 GIF，<br>片段随手剪",
            "subtitle": "随手截取精彩片段压制、导出 1–30 fps 流畅动图或提取纯净 M4A 音频，原视频完整保留",
            "bullets": [
                {"t": "1–30 fps 高清 GIF", "d": "静态帧自动去重，动图流畅更轻盈"},
                {"t": "片段精准裁剪压制", "d": "起止时间精确到 0.1 秒，只保留精华"},
                {"t": "提取纯净 M4A 音频", "d": "一键分离音轨导出，原始视频丝毫无损"},
            ],
            "win_title": "视频轻编辑",
            "win_sub": "选择片段后压缩、转 GIF 或提取音频。原视频会完整保留。",
            "clip_file": "交互动效演示.mov",
            "clip_dur": "00:18.0",
            "trim_title": "片段范围",
            "trim_val": "00:03.2 – 00:11.6 · 共 8.4 秒",
            "tabs": ["压缩所选片段", "导出 GIF", "提取 M4A 音频"],
            "param_fps": "帧率 · 24 fps",
            "param_size": "长边 · 960 px",
            "export_ok": "已导出：交互动效演示.gif · 1.8 MB（节省 82%）",
        },
        "s6": {
            "kicker": "Pro 自动化与批量工作流",
            "headline": "多目录自动监控，整批全自动瘦身",
            "subtitle": "20 套流程配方、文件筛选与自定义命名模板，文件夹与批量队列后台无人值守处理",
            "left_title": "实时监控目录 & 批量队列",
            "left_badge": "3 个目录运行中",
            "queue_banner_l": "后台批量队列 · 101 项今日已自动完成",
            "queue_banner_r": "累计省 1.94 GB",
            "folders": [
                {"name": "截图归档", "rule": "2× 高分屏缩至 1× · 自动清除 EXIF", "stat": "今日已处理 28 项", "status": "监控中"},
                {"name": "设计切图导出", "rule": "批量输出 WebP · 保留子目录结构", "stat": "今日已处理 64 项", "status": "监控中"},
                {"name": "教程录屏素材", "rule": "静音压制 ≤ 25 MB · 自动转 GIF", "stat": "今日已处理 9 项", "status": "监控中"},
            ],
            "left_footer": ["支持整文件夹拖入", "并发批量队列", "PDF 位图重采样"],
            "right_title": "监控规则配置 · 设计切图导出",
            "right_badge": "20 套可复用配方",
            "rules": [
                {"k": "套用流程配方", "v": "网页切图极速转 WebP"},
                {"k": "处理文件类型", "v": "图片、视频和 PDF"},
                {"k": "递归监控", "v": "包含子文件夹 · 已开启"},
                {"k": "体积上限", "v": "图片 ≤ 2 MB · 视频 ≤ 25 MB"},
                {"k": "输出命名模板", "v": "{name}-compressed"},
                {"k": "系统联动", "v": "支持快捷指令与访达右键快速操作"},
            ],
        },
        "s7": {
            "kicker": "端侧隐私承诺 · 效率成就战报",
            "headline": "100% 本地离线，<br>每兆空间清晰可见",
            "subtitle": "无账号、零云端上传、一键清除 EXIF / GPS 隐私，用可视化省流战报见证长期效率回报",
            "pillars": [
                {"t": "100% 端侧本地运算", "d": "图像量化、视频编码与 OCR 全程离线，零上传、无追踪"},
                {"t": "一键抹除 EXIF / GPS", "d": "分享前自动清除拍摄设备与位置隐私元数据"},
                {"t": "边缘吸附 · 晃动呼出", "d": "顶部或左右边缘隐身贴靠，拖文件晃动即刻弹出"},
                {"t": "Pro 专业版全能力", "d": "无限自动压缩、批量队列、多目录配方、WebP / GIF / PDF 全解锁"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "省流战报",
            "card_label": "累计已为你省下",
            "card_hero": "18.42 GB",
            "card_stats": [
                {"k": "总处理项", "v": "1,286 项"},
                {"k": "本周节省", "v": "2.84 GB"},
                {"k": "释放原图约", "v": "约 3,680 张"},
            ],
            "card_foot_l": "100% 本地运算 · 零云端隐私泄露",
            "card_foot_r": "纯端侧极速静默媒体压缩",
        },
    },
    "en": {
        "common": {"brand": "DropSqueeze", "app_name": "DropSqueeze", "pro": "PRO"},
        "s1": {
            "kicker": "DropSqueeze",
            "headline": "Drop &amp; Shrink.<br>Up to 85% Smaller.",
            "subtitle": "Images, Videos, GIFs, SVGs &amp; PDFs compressed 100% locally.<br>Every original stays safe.",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100% Offline"],
            "pod_badge": "Originals Kept · Batch Queue",
            "pod_title": "DropSqueeze Drop Shelf",
            "pod_summary": "4 files · 116.8 MB saved",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "Product_Demo_2026.mov", "sizes": "128.4 MB → 18.2 MB", "pct": "−86%"},
                {"kind": "image", "name": "Hero_Mockup_2x.png", "sizes": "6.4 MB → 820 KB", "pct": "−87%"},
                {"kind": "pdf", "name": "Q4_Lookbook_Deck.pdf", "sizes": "18.6 MB → 3.1 MB", "pct": "−83%"},
                {"kind": "svg", "name": "Brand_Mark_Vector.svg", "sizes": "412 KB → 98 KB", "pct": "−76%"},
            ],
            "btn_drag": "Drag All Out",
            "btn_compare": "Compare",
            "btn_copy": "Copy All",
            "modes": ["Balanced", "Smaller", "High Quality", "Custom"],
        },
        "s2": {
            "kicker": "Menu Bar · Zero-Effort Flow",
            "headline": "Copy to Shrink,<br>Extract Text Instantly",
            "subtitle": "Auto-compress clipboard screenshots silently with 1-click Undo and offline OCR",
            "pill_title": "Compressed",
            "pill_pct": "−84%",
            "pill_sub": "Clipboard updated · Press ⌘V to paste",
            "pill_ocr": "Copy Text",
            "pill_re": "Smaller",
            "pill_undo": "Undo",
            "ocr_badge": "On-Device Offline OCR",
            "ocr_copied": "Copied to Clipboard",
            "ocr_time": "0.3s recognition · Zero cloud",
            "ocr_source_tag": "Auto-detected from screenshot",
            "ocr_source_sub": "Extracts EN / ZH / JA text 100% locally",
            "ocr_lines": [
                "2026 Q4 Launch Roadmap",
                "1. Native local codec pipeline ready",
                "2. On-device EN / ZH / JA text recognition",
                "3. Originals preserved · 1-click Undo",
            ],
            "mb_sub": "Silent Media Compressor",
            "mb_tab0": "Overview",
            "mb_tab1": "Settings",
            "mb_pulse": "Saved 84% · 4.8 MB → 780 KB",
            "mb_c1_label": "Processed Today",
            "mb_c1_val": "42 items",
            "mb_c1_sub": "Unlimited runs",
            "mb_c2_label": "Total Space Saved",
            "mb_c2_val": "14.6 GB",
            "mb_c2_sub": "2.84 GB this week",
            "mb_shelf_title": "Clipboard Collection",
            "mb_shelf_sub": "12 items held · Press ⌘V anytime",
            "mb_shelf_state": "Collecting",
        },
        "s3": {
            "kicker": "Hardware Transcoding · Exact Targets",
            "headline": "Hit Exact MB Limits,<br>Mute Clips in 1 Click",
            "subtitle": "Hardware H.264 &amp; HEVC multi-pass bitrates plus Silent Tutorial audio stripping",
            "metrics": [
                {"val": "≤ 10 MB", "label": "Ready for Email Attachments"},
                {"val": "≤ 25 MB", "label": "Fits Chat Upload Limits"},
                {"val": "Mute Audio", "label": "Strip mic noise, shrink 40% more"},
            ],
            "panel_title": "Exact MB Cap &amp; Silent Transcode",
            "file_name": "Feature_Walkthrough_4K.mov",
            "orig_label": "Original Size",
            "orig_val": "146.2 MB",
            "out_label": "Output Size",
            "out_val": "23.8 MB",
            "pass_badge": "Fits ≤ 25 MB",
            "pct_badge": "−84%",
            "ruler_left": "0 MB",
            "ruler_target": "Target Cap 25 MB",
            "ruler_max": "Custom 0.1–5000 MB",
            "specs": ["Muted · No Audio", "HEVC Hardware", "720p · 30 fps", "Multi-Pass Bitrate"],
            "presets_title": "8 One-Click Presets",
            "presets": [
                {"name": "Balanced", "active": False},
                {"name": "Chat Sharing", "active": False},
                {"name": "High Quality", "active": False},
                {"name": "Email Attachment", "active": False},
                {"name": "Web Publishing", "active": False},
                {"name": "Silent Tutorial", "active": True},
                {"name": "Clean Archive", "active": False},
                {"name": "Custom MB Cap", "active": False},
            ],
        },
        "s4": {
            "kicker": "Visual Inspection Studio",
            "headline": "Crisp Detail, Verified Side by Side",
            "subtitle": "Native PNG quantization, MozJPEG &amp; WebP codecs with real-time split-screen inspection",
            "win_title": "Quality &amp; Detail Check",
            "win_badge": "4.18 MB Saved",
            "win_file": "Coastal_Sunset_KeyVisual_2880x1800.png",
            "seg_split": "Split Slider",
            "seg_side": "Side by Side",
            "btn_done": "Done",
            "tag_before_t": "Original · 4.82 MB",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "Compressed · 640 KB",
            "tag_after_s": "WebP · 87% Smaller",
            "hint": "Drag slider to inspect crispness · Images, Videos &amp; PDFs",
            "engines": ["Smart &amp; Lossless PNG", "MozJPEG", "HEIC / WebP", "Safe SVG Minify"],
        },
        "s5": {
            "kicker": "Built-in Video Quick Edit",
            "headline": "Turn Clips into GIFs,<br>Trim in Seconds",
            "subtitle": "Trim any range, export smooth 1–30 fps GIFs, or extract clean M4A audio—originals untouched",
            "bullets": [
                {"t": "1–30 fps Crisp GIFs", "d": "Deduplicates static frames for lighter animations"},
                {"t": "Frame-Accurate Trim", "d": "Pick start &amp; end down to 0.1s and shrink only what matters"},
                {"t": "Extract Clean M4A Audio", "d": "Separate voice or music tracks with zero re-encoding"},
            ],
            "win_title": "Video Quick Edit",
            "win_sub": "Select a range to compress, export GIF, or extract audio. Original stays intact.",
            "clip_file": "Interaction_Demo.mov",
            "clip_dur": "00:18.0",
            "trim_title": "Clip Range",
            "trim_val": "00:03.2 – 00:11.6 · 8.4s",
            "tabs": ["Compress Clip", "Export GIF", "Extract M4A"],
            "param_fps": "Frame Rate · 24 fps",
            "param_size": "Max Edge · 960 px",
            "export_ok": "Exported: Interaction_Demo.gif · 1.8 MB (82% smaller)",
        },
        "s6": {
            "kicker": "Pro Automation &amp; Batch Queues",
            "headline": "Watch Folders &amp; Automate Batches",
            "subtitle": "20 reusable recipes, filename filters &amp; output templates for hands-off background compression",
            "left_title": "Watched Folders &amp; Batch Queue",
            "left_badge": "3 Folders Active",
            "queue_banner_l": "Background Queue · 101 items processed today",
            "queue_banner_r": "1.94 GB saved",
            "folders": [
                {"name": "Screenshot Archive", "rule": "2× HiDPI downscale to 1× · Strip EXIF", "stat": "28 today", "status": "Watching"},
                {"name": "Design Exports", "rule": "Batch WebP output · Keep subfolders", "stat": "64 today", "status": "Watching"},
                {"name": "Tutorial Captures", "rule": "Mute ≤ 25 MB · Auto convert to GIF", "stat": "9 today", "status": "Watching"},
            ],
            "left_footer": ["Drop Entire Folders", "Concurrent Queue", "PDF Image Optimization"],
            "right_title": "Folder Rules · Design Exports",
            "right_badge": "20 Reusable Recipes",
            "rules": [
                {"k": "Applied Recipe", "v": "Web Assets to Fast WebP"},
                {"k": "Media Scope", "v": "Images, Videos &amp; PDFs"},
                {"k": "Subfolders", "v": "Recursive Watch · Enabled"},
                {"k": "Size Limits", "v": "Images ≤ 2 MB · Video ≤ 25 MB"},
                {"k": "Naming Template", "v": "{name}-compressed"},
                {"k": "Workflow Links", "v": "Shortcuts &amp; Finder Quick Actions"},
            ],
        },
        "s7": {
            "kicker": "100% On-Device Privacy &amp; Stats",
            "headline": "100% Local &amp; Private.<br>Every MB Tracked.",
            "subtitle": "No accounts, zero uploads, instant EXIF/GPS stripping, and shareable space-saved cards",
            "pillars": [
                {"t": "100% On-Device Processing", "d": "Image quantization, video encoding &amp; OCR run strictly offline"},
                {"t": "Strip EXIF &amp; GPS Metadata", "d": "Remove camera and location tags before sharing"},
                {"t": "Edge Dock &amp; Shake-to-Summon", "d": "Auto-peek on screen edges or pop open on file drag"},
                {"t": "Full Pro Automation", "d": "Unlimited runs, batch folders, WebP, GIF &amp; PDF optimization"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "Savings Card",
            "card_label": "Total Storage Reclaimed",
            "card_hero": "18.42 GB",
            "card_stats": [
                {"k": "Total Items", "v": "1,286"},
                {"k": "This Week", "v": "2.84 GB"},
                {"k": "Photos Equivalent", "v": "~3,680"},
            ],
            "card_foot_l": "100% On-Device · Zero Cloud Uploads",
            "card_foot_r": "Silent Local Media Compressor",
        },
    },
    "zh-Hant": {
        "common": {"brand": "秒壓 DropSqueeze", "app_name": "DropSqueeze", "pro": "PRO"},
        "s1": {
            "kicker": "秒壓 DropSqueeze",
            "headline": "一拖即壓，<br>體積驟減 85%",
            "subtitle": "圖片 · 影片 · GIF · SVG · PDF 全格式本機秒壓<br>原始檔案始終安全保留",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100% 本機離線"],
            "pod_badge": "原檔無損保留 · 批次佇列",
            "pod_title": "DropSqueeze 壓縮艙",
            "pod_summary": "4 個檔案 · 已省 116.8 MB",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "產品展示錄影_2026.mov", "sizes": "128.4 MB → 18.2 MB", "pct": "−86%"},
                {"kind": "image", "name": "首頁設計稿_2x.png", "sizes": "6.4 MB → 820 KB", "pct": "−87%"},
                {"kind": "pdf", "name": "季度產品畫冊.pdf", "sizes": "18.6 MB → 3.1 MB", "pct": "−83%"},
                {"kind": "svg", "name": "品牌向量圖示.svg", "sizes": "412 KB → 98 KB", "pct": "−76%"},
            ],
            "btn_drag": "按住直接拖出全部",
            "btn_compare": "對比",
            "btn_copy": "複製全部",
            "modes": ["均衡", "更小", "高畫質", "自訂"],
        },
        "s2": {
            "kicker": "常駐選單列 · 零感工作流",
            "headline": "複製即壓縮，<br>順手一鍵提字",
            "subtitle": "背景自動瘦身剪貼簿截圖，支援一鍵復原與繁/簡/英/日離線文字辨識",
            "pill_title": "壓縮完成",
            "pill_pct": "−84%",
            "pill_sub": "已替換剪貼簿 · 按 ⌘V 立即貼上",
            "pill_ocr": "擷取文字",
            "pill_re": "再壓",
            "pill_undo": "復原",
            "ocr_badge": "端側離線 OCR",
            "ocr_copied": "已自動複製到剪貼簿",
            "ocr_time": "0.3 秒辨識 · 無需連網",
            "ocr_source_tag": "截圖區域自動辨識",
            "ocr_source_sub": "Vision · 繁 / 簡 / 英 / 日混排文字即刻擷取",
            "ocr_lines": [
                "2026 Q4 產品發布節奏",
                "1. 全格式本機編碼引擎上線",
                "2. 端側視覺辨識繁 / 簡 / 英 / 日文字",
                "3. 原圖安全保留 · 一鍵可復原",
            ],
            "mb_sub": "極速靜默媒體壓縮",
            "mb_tab0": "概覽",
            "mb_tab1": "設定",
            "mb_pulse": "已省 84% · 4.8 MB → 780 KB",
            "mb_c1_label": "今日已壓縮",
            "mb_c1_val": "42 項",
            "mb_c1_sub": "無限處理",
            "mb_c2_label": "累計節省空間",
            "mb_c2_val": "14.6 GB",
            "mb_c2_sub": "本週省 2.84 GB",
            "mb_shelf_title": "剪貼簿收集欄",
            "mb_shelf_sub": "已暫存 12 項 · 按 ⌘V 直接取用",
            "mb_shelf_state": "收集中",
        },
        "s3": {
            "kicker": "影片硬體轉碼 · 精準控體積",
            "headline": "精準指定 MB，<br>錄影一鍵靜音",
            "subtitle": "硬體加速 H.264 / HEVC 多輪碼率規劃，自動剝離麥克風雜音，一次壓進上傳限制",
            "metrics": [
                {"val": "≤ 10 MB", "label": "郵件附件直傳"},
                {"val": "≤ 25 MB", "label": "聊天分享無阻"},
                {"val": "靜音壓制", "label": "剝離音軌體積再降 40%"},
            ],
            "panel_title": "目標體積封頂與靜音轉碼",
            "file_name": "功能展示錄影_4K.mov",
            "orig_label": "原體積",
            "orig_val": "146.2 MB",
            "out_label": "輸出體積",
            "out_val": "23.8 MB",
            "pass_badge": "已達標 ≤ 25 MB",
            "pct_badge": "−84%",
            "ruler_left": "0 MB",
            "ruler_target": "目標上限 25 MB",
            "ruler_max": "自訂 0.1–5000 MB",
            "specs": ["錄影靜音 · 無音軌", "HEVC 硬體編碼", "720p · 30 fps", "多輪碼率規劃"],
            "presets_title": "8 大場景一鍵預設",
            "presets": [
                {"name": "均衡", "active": False},
                {"name": "聊天分享", "active": False},
                {"name": "高畫質", "active": False},
                {"name": "郵件附件", "active": False},
                {"name": "網頁發布", "active": False},
                {"name": "教學錄影 · 靜音", "active": True},
                {"name": "清晰封存", "active": False},
                {"name": "自訂目標 MB", "active": False},
            ],
        },
        "s4": {
            "kicker": "畫質對比工作台",
            "headline": "畫質無損觀感，捲簾肉眼可驗",
            "subtitle": "原生 PNG 智慧量化、MozJPEG 與 WebP 編碼核心，前後畫質與編碼參數即時比對",
            "win_title": "畫質與細節對比",
            "win_badge": "節省 4.18 MB",
            "win_file": "海灣日落主視覺_2880x1800.png",
            "seg_split": "捲簾對比",
            "seg_side": "並排對比",
            "btn_done": "完成",
            "tag_before_t": "原件 · 4.82 MB",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "壓縮後 · 640 KB",
            "tag_after_s": "WebP · 節省 87%",
            "hint": "左右拖曳滑桿對比畫質細節 · 支援圖片 / 影片 / PDF",
            "engines": ["PNG 智慧量化 &amp; 無損", "MozJPEG", "HEIC / WebP", "安全 SVG 精簡"],
        },
        "s5": {
            "kicker": "內建影片輕編輯台",
            "headline": "錄影秒轉高清 GIF，<br>片段隨手剪",
            "subtitle": "隨手擷取精彩片段壓制、匯出 1–30 fps 流暢動圖或擷取純淨 M4A 音訊，原影片完整保留",
            "bullets": [
                {"t": "1–30 fps 高清 GIF", "d": "靜態影格自動去重，動圖流暢更輕盈"},
                {"t": "片段精準裁剪壓制", "d": "起訖時間精確到 0.1 秒，只保留精華"},
                {"t": "擷取純淨 M4A 音訊", "d": "一鍵分離音軌匯出，原始影片絲毫無損"},
            ],
            "win_title": "影片輕編輯",
            "win_sub": "選擇片段後壓縮、轉 GIF 或擷取音訊。原影片會完整保留。",
            "clip_file": "互動動效展示.mov",
            "clip_dur": "00:18.0",
            "trim_title": "片段範圍",
            "trim_val": "00:03.2 – 00:11.6 · 共 8.4 秒",
            "tabs": ["壓縮所選片段", "匯出 GIF", "擷取 M4A 音訊"],
            "param_fps": "影格率 · 24 fps",
            "param_size": "長邊 · 960 px",
            "export_ok": "已匯出：互動動效展示.gif · 1.8 MB（節省 82%）",
        },
        "s6": {
            "kicker": "Pro 自動化與批次工作流",
            "headline": "多資料夾自動監控，整批全自動瘦身",
            "subtitle": "20 套流程配方、檔案篩選與自訂命名範本，資料夾與批次佇列背景無人值守處理",
            "left_title": "即時監控目錄 &amp; 批次佇列",
            "left_badge": "3 個目錄運行中",
            "queue_banner_l": "背景批次佇列 · 101 項今日已自動完成",
            "queue_banner_r": "累計省 1.94 GB",
            "folders": [
                {"name": "截圖歸檔", "rule": "2× 高解析縮至 1× · 自動清除 EXIF", "stat": "今日已處理 28 項", "status": "監控中"},
                {"name": "設計切圖匯出", "rule": "批次輸出 WebP · 保留子資料夾結構", "stat": "今日已處理 64 項", "status": "監控中"},
                {"name": "教學錄影素材", "rule": "靜音壓制 ≤ 25 MB · 自動轉 GIF", "stat": "今日已處理 9 項", "status": "監控中"},
            ],
            "left_footer": ["支援整資料夾拖入", "並行批次佇列", "PDF 位圖重採樣"],
            "right_title": "監控規則設定 · 設計切圖匯出",
            "right_badge": "20 套可複用配方",
            "rules": [
                {"k": "套用流程配方", "v": "網頁切圖極速轉 WebP"},
                {"k": "處理檔案類型", "v": "圖片、影片與 PDF"},
                {"k": "遞迴監控", "v": "包含子資料夾 · 已開啟"},
                {"k": "體積上限", "v": "圖片 ≤ 2 MB · 影片 ≤ 25 MB"},
                {"k": "輸出命名範本", "v": "{name}-compressed"},
                {"k": "系統聯動", "v": "支援捷徑與右鍵快速動作"},
            ],
        },
        "s7": {
            "kicker": "端側隱私承諾 · 效率成就戰報",
            "headline": "100% 本機離線，<br>每兆空間清晰可見",
            "subtitle": "無帳號、零雲端上傳、一鍵清除 EXIF / GPS 隱私，用視覺化省流戰報見證長期效率回報",
            "pillars": [
                {"t": "100% 端側本機運算", "d": "影像量化、影片編碼與 OCR 全程離線，零上傳、無追蹤"},
                {"t": "一鍵抹除 EXIF / GPS", "d": "分享前自動清除拍攝裝置與位置隱私中繼資料"},
                {"t": "邊緣吸附 · 晃動呼出", "d": "頂部或左右邊緣隱身貼靠，拖檔案晃動即刻彈出"},
                {"t": "Pro 專業版全能力", "d": "無限自動壓縮、批次佇列、多目錄配方、WebP / GIF / PDF 全解鎖"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "省流戰報",
            "card_label": "累計已為你省下",
            "card_hero": "18.42 GB",
            "card_stats": [
                {"k": "總處理項", "v": "1,286 項"},
                {"k": "本週節省", "v": "2.84 GB"},
                {"k": "釋放原圖約", "v": "約 3,680 張"},
            ],
            "card_foot_l": "100% 本機運算 · 零雲端隱私洩露",
            "card_foot_r": "純端側極速靜默媒體壓縮",
        },
    },
    "ja": {
        "common": {"brand": "DropSqueeze", "app_name": "DropSqueeze", "pro": "PRO"},
        "s1": {
            "kicker": "DropSqueeze",
            "headline": "ドロップで即圧縮、<br>容量を最大85%削減",
            "subtitle": "画像・動画・GIF・SVG・PDFを完全ローカルで圧縮<br>元ファイルは常に安全に保持",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100% オフライン"],
            "pod_badge": "元ファイル保持・一括キュー",
            "pod_title": "DropSqueeze シェルフ",
            "pod_summary": "4件のファイル・116.8 MB 削減",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "製品デモ録画_2026.mov", "sizes": "128.4 MB → 18.2 MB", "pct": "−86%"},
                {"kind": "image", "name": "トップデザイン_2x.png", "sizes": "6.4 MB → 820 KB", "pct": "−87%"},
                {"kind": "pdf", "name": "四半期カタログ.pdf", "sizes": "18.6 MB → 3.1 MB", "pct": "−83%"},
                {"kind": "svg", "name": "ブランドロゴ.svg", "sizes": "412 KB → 98 KB", "pct": "−76%"},
            ],
            "btn_drag": "まとめてドラッグ出力",
            "btn_compare": "比較",
            "btn_copy": "すべてコピー",
            "modes": ["バランス", "極小", "高画質", "カスタム"],
        },
        "s2": {
            "kicker": "メニューバー常駐・自動ワークフロー",
            "headline": "コピーで即圧縮、<br>文字もワンクリック抽出",
            "subtitle": "クリップボード画像を背景で自動軽量化。1クリックUndoと日本語/英語/中国語OCRに対応",
            "pill_title": "圧縮完了",
            "pill_pct": "−84%",
            "pill_sub": "クリップボードを更新 · ⌘V で貼り付け",
            "pill_ocr": "文字抽出",
            "pill_re": "再圧縮",
            "pill_undo": "元に戻す",
            "ocr_badge": "端末内オフライン OCR",
            "ocr_copied": "クリップボードにコピー済み",
            "ocr_time": "0.3秒で認識・通信不要",
            "ocr_source_tag": "スクショから自動認識",
            "ocr_source_sub": "日 / 英 / 中のテキストをオフラインで即抽出",
            "ocr_lines": [
                "2026 Q4 リリーススケジュール",
                "1. ネイティブ圧縮エンジン稼働",
                "2. 端末内 OCR で文字を瞬時にコピー",
                "3. 元画像保護・1クリックで Undo",
            ],
            "mb_sub": "高速サイレント圧縮",
            "mb_tab0": "概要",
            "mb_tab1": "設定",
            "mb_pulse": "84% 削減 · 4.8 MB → 780 KB",
            "mb_c1_label": "本日の処理",
            "mb_c1_val": "42 件",
            "mb_c1_sub": "無制限処理",
            "mb_c2_label": "累計削減容量",
            "mb_c2_val": "14.6 GB",
            "mb_c2_sub": "今週 2.84 GB 削減",
            "mb_shelf_title": "クリップボード履歴",
            "mb_shelf_sub": "12件保持中・⌘V でいつでも貼付",
            "mb_shelf_state": "収集中",
        },
        "s3": {
            "kicker": "ハードウェア変換・目標サイズ指定",
            "headline": "目標MBをピタリ指定、<br>録画も1クリック無音化",
            "subtitle": "H.264 / HEVC マルチパス最適化とマイク雑音除去で、添付サイズ上限を確実にクリア",
            "metrics": [
                {"val": "≤ 10 MB", "label": "メール添付にそのまま収まる"},
                {"val": "≤ 25 MB", "label": "チャット送信もスムーズ"},
                {"val": "無音変換", "label": "音声トラック除去でさらに軽量化"},
            ],
            "panel_title": "目標 MB 上限・無音エンコード",
            "file_name": "操作チュートリアル_4K.mov",
            "orig_label": "元サイズ",
            "orig_val": "146.2 MB",
            "out_label": "圧縮後",
            "out_val": "23.8 MB",
            "pass_badge": "≤ 25 MB 達成",
            "pct_badge": "−84%",
            "ruler_left": "0 MB",
            "ruler_target": "上限 25 MB",
            "ruler_max": "任意 0.1–5000 MB",
            "specs": ["無音 · 音声なし", "HEVC ハードウェア", "720p · 30 fps", "マルチパス制御"],
            "presets_title": "8種類のワンクリックプリセット",
            "presets": [
                {"name": "バランス", "active": False},
                {"name": "チャット共有", "active": False},
                {"name": "高画質", "active": False},
                {"name": "メール添付", "active": False},
                {"name": "Web 公開", "active": False},
                {"name": "無音チュートリアル", "active": True},
                {"name": "高精細アーカイブ", "active": False},
                {"name": "目標 MB 指定", "active": False},
            ],
        },
        "s4": {
            "kicker": "前後比較ビューア",
            "headline": "劣化なき美しさを、スライダーで確認",
            "subtitle": "独自 PNG スマート減色・MozJPEG・WebP を搭載。画質と削減率をリアルタイム検証",
            "win_title": "画質と詳細の比較",
            "win_badge": "4.18 MB 削減",
            "win_file": "ベイサイドサンセット_2880x1800.png",
            "seg_split": "スライダー比較",
            "seg_side": "並列比較",
            "btn_done": "完了",
            "tag_before_t": "元ファイル · 4.82 MB",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "圧縮後 · 640 KB",
            "tag_after_s": "WebP · 87% 削減",
            "hint": "左右にドラッグして細部を比較・画像 / 動画 / PDF 対応",
            "engines": ["PNG スマート減色 &amp; 可逆", "MozJPEG", "HEIC / WebP", "安全 SVG 最適化"],
        },
        "s5": {
            "kicker": "内蔵動画クイック編集",
            "headline": "録画を即 GIF 化、<br>必要な区間だけトリム",
            "subtitle": "区間カット圧縮、1〜30 fps 滑らか GIF 書き出し、純粋な M4A 音声抽出に対応",
            "bullets": [
                {"t": "1〜30 fps 高画質 GIF", "d": "重複フレーム削減で滑らかなまま超軽量"},
                {"t": "0.1秒単位の精密トリム", "d": "必要なシーンだけを切り出して圧縮出力"},
                {"t": "M4A 音声トラック抽出", "d": "動画から音声だけをクリーンに書き出し"},
            ],
            "win_title": "動画クイック編集",
            "win_sub": "区間を選んで圧縮・GIF変換・音声抽出。元動画はそのまま保護されます。",
            "clip_file": "UIアニメーション.mov",
            "clip_dur": "00:18.0",
            "trim_title": "トリム範囲",
            "trim_val": "00:03.2 – 00:11.6 · 8.4秒",
            "tabs": ["選択区間を圧縮", "GIF 書き出し", "M4A 抽出"],
            "param_fps": "フレームレート · 24 fps",
            "param_size": "長辺 · 960 px",
            "export_ok": "書き出し完了：UIアニメーション.gif · 1.8 MB（82% 削減）",
        },
        "s6": {
            "kicker": "Pro 自動化・一括ワークフロー",
            "headline": "フォルダ監視で、一括処理を全自動",
            "subtitle": "20個の自動化レシピ・ファイル条件・出力名テンプレートでバックグラウンド自動最適化",
            "left_title": "監視フォルダ &amp; 一括キュー",
            "left_badge": "3 フォルダ監視中",
            "queue_banner_l": "バックグラウンドキュー・本日 101 件自動完了",
            "queue_banner_r": "1.94 GB 削減",
            "folders": [
                {"name": "スクショ保管庫", "rule": "2× 高精細を 1× 縮小・EXIF 自動削除", "stat": "本日 28 件", "status": "監視中"},
                {"name": "デザイン書き出し", "rule": "一括 WebP 出力・サブフォルダ維持", "stat": "本日 64 件", "status": "監視中"},
                {"name": "解説録画素材", "rule": "無音 ≤ 25 MB・自動で GIF 変換", "stat": "本日 9 件", "status": "監視中"},
            ],
            "left_footer": ["フォルダごとドロップ", "並列バッチ処理", "PDF 画像最適化"],
            "right_title": "監視ルール設定・デザイン書き出し",
            "right_badge": "20個の再利用レシピ",
            "rules": [
                {"k": "適用レシピ", "v": "Web 素材を高速 WebP 変換"},
                {"k": "対象メディア", "v": "画像・動画・PDF"},
                {"k": "サブフォルダ", "v": "再帰監視 · 有効"},
                {"k": "サイズ上限", "v": "画像 ≤ 2 MB・動画 ≤ 25 MB"},
                {"k": "出力名テンプレート", "v": "{name}-compressed"},
                {"k": "外部連携", "v": "ショートカット &amp; クイックアクション"},
            ],
        },
        "s7": {
            "kicker": "100% オフライン・削減レポート",
            "headline": "完全ローカル処理、<br>節約容量を一目で把握",
            "subtitle": "アカウント不要・外部送信ゼロ・EXIF/GPS 一括消去。共有できる節約レポート付き",
            "pillars": [
                {"t": "100% 端末内オフライン", "d": "画像圧縮・動画変換・OCR すべてローカル完結で送信ゼロ"},
                {"t": "EXIF / GPS プライバシー削除", "d": "撮影機器や位置情報を共有前にワンクリック消去"},
                {"t": "画面端ドック・シェイク呼出", "d": "画面端に静かに待機、ファイルドラッグで即展開"},
                {"t": "Pro 版で制限なし自動化", "d": "無制限処理・複数フォルダ監視・WebP / GIF / PDF 解放"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "節約レポート",
            "card_label": "累計で節約した容量",
            "card_hero": "18.42 GB",
            "card_stats": [
                {"k": "累計処理数", "v": "1,286 件"},
                {"k": "今週の節約", "v": "2.84 GB"},
                {"k": "写真換算", "v": "約 3,680 枚"},
            ],
            "card_foot_l": "100% ローカル処理・クラウド送信なし",
            "card_foot_r": "高速サイレントメディア圧縮",
        },
    },
    "ko": {
        "common": {"brand": "DropSqueeze", "app_name": "DropSqueeze", "pro": "PRO"},
        "s1": {
            "kicker": "DropSqueeze",
            "headline": "드래그 한 번으로,<br>용량 최대 85% 절감",
            "subtitle": "이미지 · 동영상 · GIF · SVG · PDF 전 포맷 로컬 초고속 압축<br>원본 파일은 항상 안전하게 보존",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100% 오프라인"],
            "pod_badge": "원본 보존 · 일괄 대기열",
            "pod_title": "DropSqueeze 드롭 존",
            "pod_summary": "파일 4개 · 116.8 MB 절감",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "제품_데모_녹화_2026.mov", "sizes": "128.4 MB → 18.2 MB", "pct": "−86%"},
                {"kind": "image", "name": "메인_디자인_시안_2x.png", "sizes": "6.4 MB → 820 KB", "pct": "−87%"},
                {"kind": "pdf", "name": "분기별_브로슈어.pdf", "sizes": "18.6 MB → 3.1 MB", "pct": "−83%"},
                {"kind": "svg", "name": "브랜드_벡터_심볼.svg", "sizes": "412 KB → 98 KB", "pct": "−76%"},
            ],
            "btn_drag": "한 번에 끌어다 놓기",
            "btn_compare": "비교",
            "btn_copy": "모두 복사",
            "modes": ["균형", "최소 용량", "고화질", "사용자 지정"],
        },
        "s2": {
            "kicker": "메뉴 바 상주 · 자동 워크플로",
            "headline": "복사하면 즉시 압축,<br>텍스트도 바로 추출",
            "subtitle": "클립보드 스크린샷을 백그라운드에서 자동 축소. 원클릭 되돌리기와 오프라인 OCR 지원",
            "pill_title": "압축 완료",
            "pill_pct": "−84%",
            "pill_sub": "클립보드 교체됨 · ⌘V 로 바로 붙여넣기",
            "pill_ocr": "텍스트 추출",
            "pill_re": "재압축",
            "pill_undo": "되돌리기",
            "ocr_badge": "온디바이스 오프라인 OCR",
            "ocr_copied": "클립보드에 자동 복사됨",
            "ocr_time": "0.3초 인식 · 인터넷 불필요",
            "ocr_source_tag": "스크린샷 영역 자동 인식",
            "ocr_source_sub": "한/영/일 다국어 텍스트를 기기 내에서 즉시 추출",
            "ocr_lines": [
                "2026 Q4 제품 출시 일정",
                "1. 네이티브 로컬 코덱 엔진 적용",
                "2. 온디바이스 OCR 텍스트 즉시 복사",
                "3. 원본 파일 보존 · 원클릭 실행 취소",
            ],
            "mb_sub": "초고속 무소음 미디어 압축",
            "mb_tab0": "개요",
            "mb_tab1": "설정",
            "mb_pulse": "84% 절감 · 4.8 MB → 780 KB",
            "mb_c1_label": "오늘 처리량",
            "mb_c1_val": "42 건",
            "mb_c1_sub": "무제한 처리",
            "mb_c2_label": "누적 절감 용량",
            "mb_c2_val": "14.6 GB",
            "mb_c2_sub": "이번 주 2.84 GB 절감",
            "mb_shelf_title": "클립보드 모음 바",
            "mb_shelf_sub": "12개 항목 보관 중 · ⌘V 로 즉시 사용",
            "mb_shelf_state": "수집 중",
        },
        "s3": {
            "kicker": "하드웨어 인코딩 · 목표 용량 제어",
            "headline": "원하는 MB로 정확히,<br>녹화 영상 원클릭 무음",
            "subtitle": "H.264 / HEVC 멀티패스 비트레이트와 마이크 잡음 제거로 업로드 제한을 한 번에 통과",
            "metrics": [
                {"val": "≤ 10 MB", "label": "이메일 첨부 용량 맞춤"},
                {"val": "≤ 25 MB", "label": "메신저 전송 막힘없이"},
                {"val": "무음 인코딩", "label": "오디오 제거로 용량 40% 추가 절감"},
            ],
            "panel_title": "목표 MB 상한 &amp; 무음 인코딩",
            "file_name": "기능_튜토리얼_녹화_4K.mov",
            "orig_label": "원본 용량",
            "orig_val": "146.2 MB",
            "out_label": "출력 용량",
            "out_val": "23.8 MB",
            "pass_badge": "≤ 25 MB 달성",
            "pct_badge": "−84%",
            "ruler_left": "0 MB",
            "ruler_target": "목표 상한 25 MB",
            "ruler_max": "사용자 지정 0.1–5000 MB",
            "specs": ["무음 · 오디오 제거", "HEVC 하드웨어", "720p · 30 fps", "멀티패스 제어"],
            "presets_title": "8가지 원클릭 프리셋",
            "presets": [
                {"name": "균형", "active": False},
                {"name": "채팅 공유", "active": False},
                {"name": "고화질", "active": False},
                {"name": "이메일 첨부", "active": False},
                {"name": "웹 게시", "active": False},
                {"name": "무음 튜토리얼", "active": True},
                {"name": "선명한 보관", "active": False},
                {"name": "목표 MB 지정", "active": False},
            ],
        },
        "s4": {
            "kicker": "화질 비교 워크스페이스",
            "headline": "선명한 화질 그대로, 슬라이더로 검증",
            "subtitle": "네이티브 PNG 스마트 양자화, MozJPEG, WebP 엔진과 실시간 전후 화질 비교",
            "win_title": "화질 및 디테일 비교",
            "win_badge": "4.18 MB 절감",
            "win_file": "해변_노을_키비주얼_2880x1800.png",
            "seg_split": "분할 비교",
            "seg_side": "나란히 보기",
            "btn_done": "완료",
            "tag_before_t": "원본 · 4.82 MB",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "압축 후 · 640 KB",
            "tag_after_s": "WebP · 87% 절감",
            "hint": "슬라이더를 움직여 디테일 비교 · 이미지 / 동영상 / PDF 지원",
            "engines": ["PNG 스마트 &amp; 무손실", "MozJPEG", "HEIC / WebP", "안전 SVG 경량화"],
        },
        "s5": {
            "kicker": "내장 동영상 빠른 편집",
            "headline": "녹화 영상을 고화질 GIF로,<br>구간만 쏙 잘라 압축",
            "subtitle": "원하는 구간만 자르기, 1~30 fps 부드러운 GIF 내보내기, 깨끗한 M4A 오디오 추출 지원",
            "bullets": [
                {"t": "1~30 fps 선명한 GIF", "d": "정지 프레임 중복 제거로 가볍고 부드러운 움직임"},
                {"t": "0.1초 단위 구간 자르기", "d": "핵심 장면만 정확하게 선택해 용량 최적화"},
                {"t": "깔끔한 M4A 오디오 추출", "d": "원본 손상 없이 오디오 트랙만 단독 저장"},
            ],
            "win_title": "동영상 빠른 편집",
            "win_sub": "구간을 선택해 압축, GIF 변환 또는 오디오 추출을 실행하세요. 원본은 그대로 유지됩니다.",
            "clip_file": "인터랙션_데모.mov",
            "clip_dur": "00:18.0",
            "trim_title": "구간 범위",
            "trim_val": "00:03.2 – 00:11.6 · 총 8.4초",
            "tabs": ["선택 구간 압축", "GIF 내보내기", "M4A 추출"],
            "param_fps": "프레임률 · 24 fps",
            "param_size": "긴 변 · 960 px",
            "export_ok": "내보내기 완료: 인터랙션_데모.gif · 1.8 MB (82% 절감)",
        },
        "s6": {
            "kicker": "Pro 자동화 &amp; 일괄 워크플로",
            "headline": "감시 폴더로, 대량 파일도 완전 자동화",
            "subtitle": "20개 자동화 레시피, 파일명 필터, 출력 템플릿으로 백그라운드 무인 압축",
            "left_title": "실시간 감시 폴더 &amp; 일괄 대기열",
            "left_badge": "3개 폴더 실행 중",
            "queue_banner_l": "백그라운드 일괄 큐 · 오늘 101건 자동 완료",
            "queue_banner_r": "1.94 GB 절감",
            "folders": [
                {"name": "스크린샷 보관함", "rule": "2× 고해상도를 1× 축소 · EXIF 자동 제거", "stat": "오늘 28건", "status": "감시 중"},
                {"name": "디자인 에셋 내보내기", "rule": "일괄 WebP 변환 · 하위 폴더 유지", "stat": "오늘 64건", "status": "감시 중"},
                {"name": "튜토리얼 녹화", "rule": "무음 ≤ 25 MB · 자동 GIF 변환", "stat": "오늘 9건", "status": "감시 중"},
            ],
            "left_footer": ["폴더 통째로 드롭", "동시 일괄 처리", "PDF 이미지 최적화"],
            "right_title": "폴더 규칙 설정 · 디자인 에셋",
            "right_badge": "20개 재사용 레시피",
            "rules": [
                {"k": "적용된 레시피", "v": "웹 이미지 고속 WebP 변환"},
                {"k": "처리 대상", "v": "이미지, 동영상 및 PDF"},
                {"k": "하위 폴더", "v": "재귀 감시 · 켜짐"},
                {"k": "용량 제한", "v": "이미지 ≤ 2 MB · 영상 ≤ 25 MB"},
                {"k": "출력 이름 템플릿", "v": "{name}-compressed"},
                {"k": "시스템 연동", "v": "단축어 &amp; 빠른 동작 지원"},
            ],
        },
        "s7": {
            "kicker": "100% 로컬 개인정보 보호 · 절감 리포트",
            "headline": "100% 오프라인 보안,<br>아낀 용량을 한눈에",
            "subtitle": "계정 불필요, 외부 전송 제로, EXIF/GPS 일괄 삭제 및 공유 가능한 절감 통계 카드",
            "pillars": [
                {"t": "100% 온디바이스 연산", "d": "이미지 양자화, 영상 인코딩, OCR 모두 오프라인 처리"},
                {"t": "EXIF / GPS 즉시 삭제", "d": "공유 전 촬영 기기 및 위치 메타데이터 완벽 제거"},
                {"t": "화면 가장자리 도킹", "d": "모서리에 숨어 있다가 파일 드래그 시 즉시 호출"},
                {"t": "Pro 무제한 자동화", "d": "무제한 압축, 다중 폴더 감시, WebP / GIF / PDF 잠금 해제"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "절감 리포트",
            "card_label": "총 확보한 저장 공간",
            "card_hero": "18.42 GB",
            "card_stats": [
                {"k": "총 처리 항목", "v": "1,286 건"},
                {"k": "이번 주 절감", "v": "2.84 GB"},
                {"k": "원본 사진 환산", "v": "약 3,680 장"},
            ],
            "card_foot_l": "100% 로컬 연산 · 클라우드 업로드 없음",
            "card_foot_r": "무소음 초고속 미디어 압축기",
        },
    },
    "de": {
        "common": {"brand": "DropSqueeze", "app_name": "DropSqueeze", "pro": "PRO"},
        "s1": {
            "kicker": "DropSqueeze",
            "headline": "Ablegen. Schrumpfen.<br>Bis zu 85 % kleiner.",
            "subtitle": "Bilder, Videos, GIFs, SVGs &amp; PDFs zu 100 % lokal komprimieren.<br>Jedes Original bleibt geschützt.",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100 % Offline"],
            "pod_badge": "Originale sicher · Stapel",
            "pod_title": "DropSqueeze Ablage",
            "pod_summary": "4 Dateien · 116,8 MB gespart",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "Produkt_Demo_2026.mov", "sizes": "128,4 MB → 18,2 MB", "pct": "−86%"},
                {"kind": "image", "name": "Hero_Entwurf_2x.png", "sizes": "6,4 MB → 820 KB", "pct": "−87%"},
                {"kind": "pdf", "name": "Q4_Katalog_Ansicht.pdf", "sizes": "18,6 MB → 3,1 MB", "pct": "−83%"},
                {"kind": "svg", "name": "Marken_Vektor.svg", "sizes": "412 KB → 98 KB", "pct": "−76%"},
            ],
            "btn_drag": "Alle herausziehen",
            "btn_compare": "Vergleich",
            "btn_copy": "Kopieren",
            "modes": ["Ausgewogen", "Kleiner", "Top-Qualität", "Eigen"],
        },
        "s2": {
            "kicker": "Menüleiste · Nahtloser Ablauf",
            "headline": "Kopieren &amp; Schrumpfen,<br>Text direkt erfassen",
            "subtitle": "Zwischenablage im Hintergrund verkleinern – mit 1-Klick-Rückgängig und Offline-OCR",
            "pill_title": "Komprimiert",
            "pill_pct": "−84%",
            "pill_sub": "Zwischenablage aktualisiert · ⌘V zum Einfügen",
            "pill_ocr": "Text kopieren",
            "pill_re": "Kleiner",
            "pill_undo": "Zurück",
            "ocr_badge": "Offline-OCR auf dem Gerät",
            "ocr_copied": "In Zwischenablage kopiert",
            "ocr_time": "0,3 s Erkennung · Ohne Cloud",
            "ocr_source_tag": "Automatisch im Screenshot erkannt",
            "ocr_source_sub": "Extrahiert DE / EN / ZH / JA Text komplett lokal",
            "ocr_lines": [
                "2026 Q4 Produkt-Fahrplan",
                "1. Native Codec-Engine lokal aktiv",
                "2. Offline-OCR liest Text in Sekunden",
                "3. Originale sicher · 1-Klick-Rückgängig",
            ],
            "mb_sub": "Stiller Medien-Kompressor",
            "mb_tab0": "Übersicht",
            "mb_tab1": "Optionen",
            "mb_pulse": "84 % gespart · 4,8 MB → 780 KB",
            "mb_c1_label": "Heute verarbeitet",
            "mb_c1_val": "42 Dateien",
            "mb_c1_sub": "Unbegrenzt",
            "mb_c2_label": "Gesamt gespart",
            "mb_c2_val": "14,6 GB",
            "mb_c2_sub": "2,84 GB diese Woche",
            "mb_shelf_title": "Zwischenablage-Sammelfach",
            "mb_shelf_sub": "12 Objekte gemerkt · Jederzeit mit ⌘V",
            "mb_shelf_state": "Aktiv",
        },
        "s3": {
            "kicker": "Hardware-Transcodierung · Ziel-MB",
            "headline": "Exakte MB-Limits,<br>Aufnahmen stumm in 1 Klick",
            "subtitle": "H.264 &amp; HEVC Multipass-Bitraten plus Lautlos-Tutorial ohne Störgeräusche",
            "metrics": [
                {"val": "≤ 10 MB", "label": "Passend für E-Mail-Anhänge"},
                {"val": "≤ 25 MB", "label": "Ideal für Messenger-Uploads"},
                {"val": "Ton entfernen", "label": "Ohne Mikrofonspur bis 40 % kleiner"},
            ],
            "panel_title": "Exakte Zielgröße &amp; Lautlos-Export",
            "file_name": "Feature_Rundgang_4K.mov",
            "orig_label": "Original",
            "orig_val": "146,2 MB",
            "out_label": "Ergebnis",
            "out_val": "23,8 MB",
            "pass_badge": "Unter 25 MB",
            "pct_badge": "−84%",
            "ruler_left": "0 MB",
            "ruler_target": "Limit 25 MB",
            "ruler_max": "Eigen 0,1–5000 MB",
            "specs": ["Ohne Tonspur", "HEVC-Hardware", "720p · 30 fps", "Multipass-Bitrate"],
            "presets_title": "8 Ein-Klick-Profile",
            "presets": [
                {"name": "Ausgewogen", "active": False},
                {"name": "Chat-Freigabe", "active": False},
                {"name": "Hohe Qualität", "active": False},
                {"name": "E-Mail-Anhang", "active": False},
                {"name": "Web-Export", "active": False},
                {"name": "Lautlos-Tutorial", "active": True},
                {"name": "Klares Archiv", "active": False},
                {"name": "Eigenes MB-Limit", "active": False},
            ],
        },
        "s4": {
            "kicker": "Visuelle Qualitätsprüfung",
            "headline": "Scharfe Details im Direktvergleich",
            "subtitle": "Natives PNG-Tuning, MozJPEG &amp; WebP mit interaktivem Schieberegler prüfen",
            "win_title": "Qualitäts- &amp; Detailvergleich",
            "win_badge": "4,18 MB gespart",
            "win_file": "Kuesten_Sonnenuntergang_2880x1800.png",
            "seg_split": "Schieberegler",
            "seg_side": "Nebeneinander",
            "btn_done": "Fertig",
            "tag_before_t": "Original · 4,82 MB",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "Komprimiert · 640 KB",
            "tag_after_s": "WebP · 87 % kleiner",
            "hint": "Regler ziehen für Details · Bilder, Videos &amp; PDFs",
            "engines": ["Smart &amp; Lossless PNG", "MozJPEG", "HEIC / WebP", "Sicheres SVG"],
        },
        "s5": {
            "kicker": "Integrierte Video-Schnellbearbeitung",
            "headline": "Clips als GIF sichern,<br>blitzschnell zuschneiden",
            "subtitle": "Bereiche trimmen, flüssige 1–30 fps GIFs exportieren oder reines M4A-Audio extrahieren",
            "bullets": [
                {"t": "1–30 fps klare GIFs", "d": "Entfernt statische Doppelbilder für leichte Loops"},
                {"t": "Präziser Zuschnitt", "d": "Start &amp; Ende auf 0,1 s genau festlegen"},
                {"t": "Reines M4A-Audio", "d": "Tonspur verlustfrei und blitzschnell extrahieren"},
            ],
            "win_title": "Video-Schnellbearbeitung",
            "win_sub": "Bereich wählen für Kompression, GIF-Export oder Audio. Original bleibt unberührt.",
            "clip_file": "UI_Animation_Demo.mov",
            "clip_dur": "00:18.0",
            "trim_title": "Clip-Bereich",
            "trim_val": "00:03.2 – 00:11.6 · 8,4 s",
            "tabs": ["Clip komprimieren", "GIF exportieren", "M4A extrahieren"],
            "param_fps": "Bildrate · 24 fps",
            "param_size": "Längste Seite · 960 px",
            "export_ok": "Exportiert: UI_Animation_Demo.gif · 1,8 MB (82 % kleiner)",
        },
        "s6": {
            "kicker": "Pro-Automation &amp; Stapelverarbeitung",
            "headline": "Ordner überwachen, Stapel automatisieren",
            "subtitle": "20 wiederverwendbare Rezepte, Dateifilter und Namensvorlagen für den Hintergrund",
            "left_title": "Überwachte Ordner &amp; Stapel",
            "left_badge": "3 Ordner aktiv",
            "queue_banner_l": "Hintergrund-Warteschlange · 101 heute erledigt",
            "queue_banner_r": "1,94 GB gespart",
            "folders": [
                {"name": "Screenshot-Archiv", "rule": "2× HiDPI auf 1× skalieren · Ohne EXIF", "stat": "28 heute", "status": "Aktiv"},
                {"name": "Design-Exporte", "rule": "Stapel-WebP · Unterordner behalten", "stat": "64 heute", "status": "Aktiv"},
                {"name": "Tutorial-Clips", "rule": "Stumm ≤ 25 MB · Auto-GIF", "stat": "9 heute", "status": "Aktiv"},
            ],
            "left_footer": ["Ganze Ordner ablegen", "Parallele Queue", "PDF-Optimierung"],
            "right_title": "Ordnerregeln · Design-Exporte",
            "right_badge": "20 fertige Rezepte",
            "rules": [
                {"k": "Aktives Rezept", "v": "Web-Grafiken schnell zu WebP"},
                {"k": "Medienbereich", "v": "Bilder, Videos &amp; PDFs"},
                {"k": "Unterordner", "v": "Rekursiv überwachen · Ein"},
                {"k": "Größenlimit", "v": "Bilder ≤ 2 MB · Video ≤ 25 MB"},
                {"k": "Namensvorlage", "v": "{name}-compressed"},
                {"k": "System-Aktionen", "v": "Kurzbefehle &amp; Schnellaktionen"},
            ],
        },
        "s7": {
            "kicker": "100 % Lokal &amp; Privat",
            "headline": "100 % Offline-Schutz.<br>Jedes MB im Blick.",
            "subtitle": "Ohne Konto, ohne Cloud-Upload, mit EXIF/GPS-Entfernung und Speicher-Statistik",
            "pillars": [
                {"t": "100 % Lokale Verarbeitung", "d": "Kompression, Video-Encoding &amp; OCR komplett offline"},
                {"t": "EXIF &amp; GPS entfernen", "d": "Kamera- und Standortdaten vor dem Teilen löschen"},
                {"t": "Rand-Dock &amp; Schüttel-Geste", "d": "Dezent am Rand angedockt, beim Ziehen sofort bereit"},
                {"t": "Volle Pro-Automation", "d": "Unbegrenzte Läufe, Stapel-Ordner, WebP, GIF &amp; PDF"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "Spar-Statistik",
            "card_label": "Gesamt gesparter Speicher",
            "card_hero": "18,42 GB",
            "card_stats": [
                {"k": "Dateien gesamt", "v": "1.286"},
                {"k": "Diese Woche", "v": "2,84 GB"},
                {"k": "Foto-Äquivalent", "v": "~3.680"},
            ],
            "card_foot_l": "100 % Lokal · Kein Cloud-Upload",
            "card_foot_r": "Stiller Medien-Kompressor",
        },
    },
    "fr": {
        "common": {"brand": "DropSqueeze", "app_name": "DropSqueeze", "pro": "PRO"},
        "s1": {
            "kicker": "DropSqueeze",
            "headline": "Déposez. Réduisez.<br>Jusqu'à −85 % de poids.",
            "subtitle": "Images, vidéos, GIF, SVG et PDF compressés 100 % en local.<br>Vos originaux restent intacts.",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100 % Hors ligne"],
            "pod_badge": "Originaux intacts · Lots",
            "pod_title": "Zone DropSqueeze",
            "pod_summary": "4 fichiers · 116,8 Mo gagnés",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "Demo_Produit_2026.mov", "sizes": "128,4 Mo → 18,2 Mo", "pct": "−86%"},
                {"kind": "image", "name": "Maquette_Hero_2x.png", "sizes": "6,4 Mo → 820 Ko", "pct": "−87%"},
                {"kind": "pdf", "name": "Catalogue_T4.pdf", "sizes": "18,6 Mo → 3,1 Mo", "pct": "−83%"},
                {"kind": "svg", "name": "Logo_Vectoriel.svg", "sizes": "412 Ko → 98 Ko", "pct": "−76%"},
            ],
            "btn_drag": "Tout glisser",
            "btn_compare": "Comparer",
            "btn_copy": "Tout copier",
            "modes": ["Équilibré", "Compact", "Haute qualité", "Perso"],
        },
        "s2": {
            "kicker": "Barre de menus · Sans effort",
            "headline": "Copiez pour réduire,<br>extrayez le texte en 1 clic",
            "subtitle": "Allège le presse-papiers en silence avec annulation rapide et OCR hors ligne",
            "pill_title": "Compression terminée",
            "pill_pct": "−84%",
            "pill_sub": "Presse-papiers prêt · ⌘V pour coller",
            "pill_ocr": "Lire texte",
            "pill_re": "Réduire",
            "pill_undo": "Annuler",
            "ocr_badge": "OCR hors ligne local",
            "ocr_copied": "Copié automatiquement",
            "ocr_time": "0,3 s · Sans connexion",
            "ocr_source_tag": "Zone détectée sur la capture",
            "ocr_source_sub": "Extrait FR / EN / ZH / JA localement",
            "ocr_lines": [
                "Feuille de route T4 2026",
                "1. Moteur natif 100 % hors ligne actif",
                "2. Extraction de texte OCR instantanée",
                "3. Originaux intacts · Annulation 1 clic",
            ],
            "mb_sub": "Compresseur média discret",
            "mb_tab0": "Aperçu",
            "mb_tab1": "Réglages",
            "mb_pulse": "−84 % · 4,8 Mo → 780 Ko",
            "mb_c1_label": "Traités aujourd'hui",
            "mb_c1_val": "42",
            "mb_c1_sub": "Illimité",
            "mb_c2_label": "Espace libéré",
            "mb_c2_val": "14,6 Go",
            "mb_c2_sub": "2,84 Go cette semaine",
            "mb_shelf_title": "Historique presse-papiers",
            "mb_shelf_sub": "12 éléments prêts · ⌘V à tout moment",
            "mb_shelf_state": "Actif",
        },
        "s3": {
            "kicker": "Encodage matériel · Limite en Mo",
            "headline": "Visez le Mo exact,<br>coupez le son en 1 clic",
            "subtitle": "Débit multipasse H.264 et HEVC et mode Tutoriel Muet pour réussir chaque envoi",
            "metrics": [
                {"val": "≤ 10 Mo", "label": "Idéal pour pièces jointes e-mail"},
                {"val": "≤ 25 Mo", "label": "Passe les limites des messageries"},
                {"val": "Piste muette", "label": "Retire le micro, −40 % en plus"},
            ],
            "panel_title": "Plafond en Mo &amp; Export muet",
            "file_name": "Tutoriel_Produit_4K.mov",
            "orig_label": "Original",
            "orig_val": "146,2 Mo",
            "out_label": "Résultat",
            "out_val": "23,8 Mo",
            "pass_badge": "Sous 25 Mo",
            "pct_badge": "−84%",
            "ruler_left": "0 Mo",
            "ruler_target": "Plafond 25 Mo",
            "ruler_max": "Perso 0,1–5000 Mo",
            "specs": ["Muet · Sans audio", "HEVC Matériel", "720p · 30 ips", "Débit multipasse"],
            "presets_title": "8 profils en un clic",
            "presets": [
                {"name": "Équilibré", "active": False},
                {"name": "Partage Chat", "active": False},
                {"name": "Haute qualité", "active": False},
                {"name": "Pièce jointe", "active": False},
                {"name": "Publication Web", "active": False},
                {"name": "Tutoriel Muet", "active": True},
                {"name": "Archive nette", "active": False},
                {"name": "Plafond Mo perso", "active": False},
            ],
        },
        "s4": {
            "kicker": "Studio de vérification visuelle",
            "headline": "Netteté préservée, vérifiée à l'œil",
            "subtitle": "Quantification PNG native, MozJPEG et WebP avec curseur de comparaison en direct",
            "win_title": "Contrôle qualité et détails",
            "win_badge": "4,18 Mo gagnés",
            "win_file": "Coucher_Soleil_Baie_2880x1800.png",
            "seg_split": "Curseur",
            "seg_side": "Côte à côte",
            "btn_done": "Terminé",
            "tag_before_t": "Original · 4,82 Mo",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "Compressé · 640 Ko",
            "tag_after_s": "WebP · −87 %",
            "hint": "Glissez le curseur pour inspecter · Images, Vidéos et PDF",
            "engines": ["PNG Smart &amp; Sans perte", "MozJPEG", "HEIC / WebP", "SVG vérifié"],
        },
        "s5": {
            "kicker": "Atelier vidéo rapide intégré",
            "headline": "Vos captures en GIF,<br>découpées en secondes",
            "subtitle": "Découpez un extrait, exportez des GIF fluides (1–30 ips) ou extrayez l'audio en M4A",
            "bullets": [
                {"t": "GIF nets 1–30 ips", "d": "Supprime les images fixes répétées pour plus de légèreté"},
                {"t": "Découpe à 0,1 s près", "d": "Ne compressez que le passage essentiel"},
                {"t": "Extraction audio M4A", "d": "Isolez la piste audio sans toucher à l'original"},
            ],
            "win_title": "Atelier vidéo rapide",
            "win_sub": "Sélectionnez un extrait à compresser, exporter en GIF ou en M4A. Original conservé.",
            "clip_file": "Demo_Interaction.mov",
            "clip_dur": "00:18.0",
            "trim_title": "Plage sélectionnée",
            "trim_val": "00:03.2 – 00:11.6 · 8,4 s",
            "tabs": ["Compresser", "Exporter GIF", "Extraire M4A"],
            "param_fps": "Cadence · 24 ips",
            "param_size": "Côté max · 960 px",
            "export_ok": "Exporté : Demo_Interaction.gif · 1,8 Mo (−82 %)",
        },
        "s6": {
            "kicker": "Automatisation Pro &amp; Lots",
            "headline": "Dossiers surveillés, lots automatisés",
            "subtitle": "20 recettes réutilisables, filtres de noms et modèles de sortie en tâche de fond",
            "left_title": "Dossiers surveillés &amp; Lots",
            "left_badge": "3 dossiers actifs",
            "queue_banner_l": "File d'arrière-plan · 101 traités aujourd'hui",
            "queue_banner_r": "1,94 Go gagnés",
            "folders": [
                {"name": "Archives Captures", "rule": "Réduction 2× HiDPI → 1× · Sans EXIF", "stat": "28 ajd.", "status": "Actif"},
                {"name": "Exports Design", "rule": "Lots WebP · Sous-dossiers conservés", "stat": "64 ajd.", "status": "Actif"},
                {"name": "Captures Tutoriels", "rule": "Muet ≤ 25 Mo · Conversion GIF", "stat": "9 ajd.", "status": "Actif"},
            ],
            "left_footer": ["Dossiers entiers", "File parallèle", "PDF optimisés"],
            "right_title": "Règles · Exports Design",
            "right_badge": "20 recettes Pro",
            "rules": [
                {"k": "Recette appliquée", "v": "Visuels Web en WebP rapide"},
                {"k": "Types traités", "v": "Images, Vidéos et PDF"},
                {"k": "Sous-dossiers", "v": "Surveillance récursive · Oui"},
                {"k": "Plafonds", "v": "Images ≤ 2 Mo · Vidéo ≤ 25 Mo"},
                {"k": "Modèle de nom", "v": "{name}-compressed"},
                {"k": "Liens système", "v": "Raccourcis &amp; Actions rapides"},
            ],
        },
        "s7": {
            "kicker": "100 % Confidentiel &amp; Suivi",
            "headline": "100 % Local et privé.<br>Chaque Mo compté.",
            "subtitle": "Sans compte, sans serveur externe, suppression EXIF/GPS et carte d'économie à partager",
            "pillars": [
                {"t": "100 % Traitement local", "d": "Compression, encodage vidéo et OCR exécutés hors ligne"},
                {"t": "Suppression EXIF / GPS", "d": "Effacez appareil et localisation avant tout partage"},
                {"t": "Tiroir ancrable sur bord", "d": "Discret au bord de l'écran, réactif au glisser-déposer"},
                {"t": "Automatisation Pro complète", "d": "Illimité, dossiers multiples, WebP, GIF et PDF"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "Bilan d'espace",
            "card_label": "Espace total récupéré",
            "card_hero": "18,42 Go",
            "card_stats": [
                {"k": "Éléments traités", "v": "1 286"},
                {"k": "Cette semaine", "v": "2,84 Go"},
                {"k": "Équiv. photos", "v": "~3 680"},
            ],
            "card_foot_l": "100 % Local · Zéro envoi cloud",
            "card_foot_r": "Compresseur média silencieux",
        },
    },
    "es-ES": {
        "common": {"brand": "DropSqueeze", "app_name": "DropSqueeze", "pro": "PRO"},
        "s1": {
            "kicker": "DropSqueeze",
            "headline": "Suelta y comprime.<br>Hasta un 85 % menos.",
            "subtitle": "Imágenes, videos, GIF, SVG y PDF comprimidos 100 % en local.<br>Cada original se mantiene intacto.",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100 % Sin conexión"],
            "pod_badge": "Originales intactos · Lotes",
            "pod_title": "Bandeja DropSqueeze",
            "pod_summary": "4 archivos · 116,8 MB ahorrados",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "Demo_Producto_2026.mov", "sizes": "128,4 MB → 18,2 MB", "pct": "−86%"},
                {"kind": "image", "name": "Portada_Diseno_2x.png", "sizes": "6,4 MB → 820 KB", "pct": "−87%"},
                {"kind": "pdf", "name": "Catalogo_T4.pdf", "sizes": "18,6 MB → 3,1 MB", "pct": "−83%"},
                {"kind": "svg", "name": "Icono_Marca.svg", "sizes": "412 KB → 98 KB", "pct": "−76%"},
            ],
            "btn_drag": "Arrastrar todo",
            "btn_compare": "Comparar",
            "btn_copy": "Copiar todo",
            "modes": ["Equilibrado", "Menor", "Alta calidad", "Perso"],
        },
        "s2": {
            "kicker": "Barra de menú · Flujo automático",
            "headline": "Copia y comprime,<br>extrae texto al instante",
            "subtitle": "Reduce capturas del portapapeles en segundo plano con deshacer y OCR sin conexión",
            "pill_title": "Comprimido",
            "pill_pct": "−84%",
            "pill_sub": "Portapapeles listo · Pulsa ⌘V para pegar",
            "pill_ocr": "Copiar texto",
            "pill_re": "Reducir",
            "pill_undo": "Deshacer",
            "ocr_badge": "OCR sin conexión local",
            "ocr_copied": "Copiado al portapapeles",
            "ocr_time": "0,3 s · Sin internet",
            "ocr_source_tag": "Detectado en la captura",
            "ocr_source_sub": "Reconoce texto ES / EN / ZH / JA en tu equipo",
            "ocr_lines": [
                "Hoja de ruta T4 2026",
                "1. Motor nativo local activo",
                "2. Lectura OCR al instante y sin red",
                "3. Originales a salvo · Deshacer en 1 clic",
            ],
            "mb_sub": "Compresor multimedia silencioso",
            "mb_tab0": "Resumen",
            "mb_tab1": "Ajustes",
            "mb_pulse": "−84 % · 4,8 MB → 780 KB",
            "mb_c1_label": "Procesados hoy",
            "mb_c1_val": "42",
            "mb_c1_sub": "Sin límites",
            "mb_c2_label": "Espacio recuperado",
            "mb_c2_val": "14,6 GB",
            "mb_c2_sub": "2,84 GB esta semana",
            "mb_shelf_title": "Historial del portapapeles",
            "mb_shelf_sub": "12 elementos guardados · Pega con ⌘V",
            "mb_shelf_state": "Activo",
        },
        "s3": {
            "kicker": "Hardware H.264 / HEVC · Límites MB",
            "headline": "Clava el límite en MB,<br>silencia clips en 1 clic",
            "subtitle": "Tasa de bits multipase por hardware y modo Tutorial Silencioso sin ruido de micro",
            "metrics": [
                {"val": "≤ 10 MB", "label": "Listo para adjuntos de correo"},
                {"val": "≤ 25 MB", "label": "Cabe en envíos de chat"},
                {"val": "Sin audio", "label": "Quita pistas y reduce un 40 % más"},
            ],
            "panel_title": "Límite exacto en MB y vídeo mudo",
            "file_name": "Guia_Producto_4K.mov",
            "orig_label": "Original",
            "orig_val": "146,2 MB",
            "out_label": "Resultado",
            "out_val": "23,8 MB",
            "pass_badge": "Cabe en ≤ 25 MB",
            "pct_badge": "−84%",
            "ruler_left": "0 MB",
            "ruler_target": "Tope 25 MB",
            "ruler_max": "Perso 0,1–5000 MB",
            "specs": ["Mudo · Sin audio", "HEVC Hardware", "720p · 30 fps", "Tasa multipase"],
            "presets_title": "8 perfiles en un clic",
            "presets": [
                {"name": "Equilibrado", "active": False},
                {"name": "Chat rápido", "active": False},
                {"name": "Alta calidad", "active": False},
                {"name": "Adjunto correo", "active": False},
                {"name": "Publicar Web", "active": False},
                {"name": "Tutorial Silencioso", "active": True},
                {"name": "Archivo nítido", "active": False},
                {"name": "Tope MB perso", "active": False},
            ],
        },
        "s4": {
            "kicker": "Mesa de comparación visual",
            "headline": "Detalle intacto, verificado al instante",
            "subtitle": "Cuantización PNG nativa, MozJPEG y WebP con comparador deslizante en tiempo real",
            "win_title": "Calidad y detalles",
            "win_badge": "4,18 MB ahorrados",
            "win_file": "Atardecer_Bahia_2880x1800.png",
            "seg_split": "Cortinilla",
            "seg_side": "Lado a lado",
            "btn_done": "Listo",
            "tag_before_t": "Original · 4,82 MB",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "Comprimido · 640 KB",
            "tag_after_s": "WebP · 87 % menos",
            "hint": "Mueve el divisor para comparar · Imágenes, Vídeos y PDF",
            "engines": ["PNG Smart y Sin pérdida", "MozJPEG", "HEIC / WebP", "SVG seguro"],
        },
        "s5": {
            "kicker": "Edición rápida de vídeo integrada",
            "headline": "Graba y exporta GIF,<br>recorta en segundos",
            "subtitle": "Recorta cualquier tramo, genera GIF fluidos (1–30 fps) o extrae audio M4A limpio",
            "bullets": [
                {"t": "GIF nítidos 1–30 fps", "d": "Deduplica fotogramas fijos para lograr menos peso"},
                {"t": "Recorte de 0,1 s", "d": "Comprime solo el segmento que necesitas"},
                {"t": "Extraer audio M4A", "d": "Separa la pista de audio sin tocar el vídeo"},
            ],
            "win_title": "Edición rápida de vídeo",
            "win_sub": "Elige un tramo para comprimir, exportar GIF o extraer audio. El original queda intacto.",
            "clip_file": "Demo_Interaccion.mov",
            "clip_dur": "00:18.0",
            "trim_title": "Rango del clip",
            "trim_val": "00:03.2 – 00:11.6 · 8,4 s",
            "tabs": ["Comprimir clip", "Exportar GIF", "Extraer M4A"],
            "param_fps": "FPS · 24 fps",
            "param_size": "Lado máx · 960 px",
            "export_ok": "Exportado: Demo_Interaccion.gif · 1,8 MB (82 % menos)",
        },
        "s6": {
            "kicker": "Automatización Pro y Lotes",
            "headline": "Carpetas vigiladas, lotes sin esperas",
            "subtitle": "20 recetas reutilizables, filtros por nombre y plantillas en segundo plano",
            "left_title": "Carpetas vigiladas y Lotes",
            "left_badge": "3 carpetas activas",
            "queue_banner_l": "Cola en segundo plano · 101 listos hoy",
            "queue_banner_r": "1,94 GB ahorrados",
            "folders": [
                {"name": "Archivo Capturas", "rule": "Escala 2× HiDPI a 1× · Quita EXIF", "stat": "28 hoy", "status": "Vigilando"},
                {"name": "Recursos Diseño", "rule": "WebP por lotes · Mantiene carpetas", "stat": "64 hoy", "status": "Vigilando"},
                {"name": "Clips Tutoriales", "rule": "Mudo ≤ 25 MB · Auto GIF", "stat": "9 hoy", "status": "Vigilando"},
            ],
            "left_footer": ["Carpetas enteras", "Cola paralela", "Optimización PDF"],
            "right_title": "Reglas · Recursos Diseño",
            "right_badge": "20 recetas Pro",
            "rules": [
                {"k": "Receta aplicada", "v": "Recursos Web a WebP veloz"},
                {"k": "Tipos incluidos", "v": "Imágenes, Vídeos y PDF"},
                {"k": "Subcarpetas", "v": "Vigilancia recursiva · Sí"},
                {"k": "Topes de tamaño", "v": "Imagen ≤ 2 MB · Vídeo ≤ 25 MB"},
                {"k": "Plantilla salida", "v": "{name}-compressed"},
                {"k": "Integración", "v": "Atajos y Acciones rápidas"},
            ],
        },
        "s7": {
            "kicker": "100 % Privacidad local",
            "headline": "100 % Sin conexión.<br>Cada MB bajo control.",
            "subtitle": "Sin cuentas, sin envíos externos, borrado EXIF/GPS y tarjeta resumen de ahorro",
            "pillars": [
                {"t": "100 % Proceso local", "d": "Cuantización, vídeo y OCR funcionan sin red"},
                {"t": "Borra EXIF y GPS", "d": "Elimina datos de cámara y ubicación al compartir"},
                {"t": "Bandeja acoplable", "d": "Se oculta en el borde y aparece al arrastrar"},
                {"t": "Automatización Pro total", "d": "Sin límites diarios, lotes, WebP, GIF y PDF"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "Resumen ahorro",
            "card_label": "Espacio total recuperado",
            "card_hero": "18,42 GB",
            "card_stats": [
                {"k": "Archivos", "v": "1.286"},
                {"k": "Esta semana", "v": "2,84 GB"},
                {"k": "Equiv. fotos", "v": "~3.680"},
            ],
            "card_foot_l": "100 % Local · Cero subidas externas",
            "card_foot_r": "Compresor silencioso local",
        },
    },
    "it": {
        "common": {"brand": "DropSqueeze", "app_name": "DropSqueeze", "pro": "PRO"},
        "s1": {
            "kicker": "DropSqueeze",
            "headline": "Trascina e riduci.<br>Fino all'85% più leggero.",
            "subtitle": "Immagini, video, GIF, SVG e PDF compressi al 100% in locale.<br>Ogni originale resta intatto.",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100% Offline"],
            "pod_badge": "Originali protetti · Lotti",
            "pod_title": "Mensola DropSqueeze",
            "pod_summary": "4 file · 116,8 MB risparmiati",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "Demo_Prodotto_2026.mov", "sizes": "128,4 MB → 18,2 MB", "pct": "−86%"},
                {"kind": "image", "name": "Layout_Hero_2x.png", "sizes": "6,4 MB → 820 KB", "pct": "−87%"},
                {"kind": "pdf", "name": "Catalogo_Q4.pdf", "sizes": "18,6 MB → 3,1 MB", "pct": "−83%"},
                {"kind": "svg", "name": "Marchio_Vettoriale.svg", "sizes": "412 KB → 98 KB", "pct": "−76%"},
            ],
            "btn_drag": "Trascina fuori tutto",
            "btn_compare": "Confronta",
            "btn_copy": "Copia tutto",
            "modes": ["Bilanciato", "Compatto", "Alta qualità", "Pers."],
        },
        "s2": {
            "kicker": "Barra menu · Flusso automatico",
            "headline": "Copia per ridurre,<br>estrai testo in 1 clic",
            "subtitle": "Alleggerisce gli appunti in silenzio con annullamento rapido e OCR offline",
            "pill_title": "Compresso",
            "pill_pct": "−84%",
            "pill_sub": "Appunti aggiornati · Premi ⌘V per incollare",
            "pill_ocr": "Copia testo",
            "pill_re": "Riduci",
            "pill_undo": "Annulla",
            "ocr_badge": "OCR offline sul dispositivo",
            "ocr_copied": "Copiato negli appunti",
            "ocr_time": "0,3 s · Zero rete",
            "ocr_source_tag": "Rilevato dallo screenshot",
            "ocr_source_sub": "Estrae testo IT / EN / ZH / JA in locale",
            "ocr_lines": [
                "Piano rilascio Q4 2026",
                "1. Motore nativo locale attivo",
                "2. Riconoscimento OCR istantaneo offline",
                "3. Originali intatti · Annulla in 1 clic",
            ],
            "mb_sub": "Compressore silenzioso",
            "mb_tab0": "Panoramica",
            "mb_tab1": "Opzioni",
            "mb_pulse": "−84% · 4,8 MB → 780 KB",
            "mb_c1_label": "Elaborati oggi",
            "mb_c1_val": "42 file",
            "mb_c1_sub": "Illimitati",
            "mb_c2_label": "Spazio recuperato",
            "mb_c2_val": "14,6 GB",
            "mb_c2_sub": "2,84 GB questa settimana",
            "mb_shelf_title": "Raccolta appunti",
            "mb_shelf_sub": "12 elementi pronti · ⌘V quando vuoi",
            "mb_shelf_state": "Attivo",
        },
        "s3": {
            "kicker": "Codifica hardware · Limiti MB",
            "headline": "Centra il limite in MB,<br>silenzia clip in 1 clic",
            "subtitle": "Bitrate multipass H.264 &amp; HEVC e profilo Tutorial Muto senza rumori di fondo",
            "metrics": [
                {"val": "≤ 10 MB", "label": "Pronto per allegati e-mail"},
                {"val": "≤ 25 MB", "label": "Rispetta i limiti delle chat"},
                {"val": "Audio muto", "label": "Rimuove l'audio, −40% extra"},
            ],
            "panel_title": "Limite MB esatto e video muto",
            "file_name": "Guida_Prodotto_4K.mov",
            "orig_label": "Originale",
            "orig_val": "146,2 MB",
            "out_label": "Risultato",
            "out_val": "23,8 MB",
            "pass_badge": "Sotto 25 MB",
            "pct_badge": "−84%",
            "ruler_left": "0 MB",
            "ruler_target": "Limite 25 MB",
            "ruler_max": "Pers. 0,1–5000 MB",
            "specs": ["Muto · Senza audio", "HEVC Hardware", "720p · 30 fps", "Bitrate multipass"],
            "presets_title": "8 profili in un clic",
            "presets": [
                {"name": "Bilanciato", "active": False},
                {"name": "Condivisione chat", "active": False},
                {"name": "Alta qualità", "active": False},
                {"name": "Allegato e-mail", "active": False},
                {"name": "Pubblica Web", "active": False},
                {"name": "Tutorial Muto", "active": True},
                {"name": "Archivio nitido", "active": False},
                {"name": "Limite MB pers.", "active": False},
            ],
        },
        "s4": {
            "kicker": "Confronto visivo interattivo",
            "headline": "Dettagli nitidi, verifica immediata",
            "subtitle": "Quantizzazione PNG nativa, MozJPEG e WebP con tendina scorrevole in tempo reale",
            "win_title": "Verifica qualità e dettagli",
            "win_badge": "4,18 MB risparmiati",
            "win_file": "Tramonto_Baia_2880x1800.png",
            "seg_split": "Tendina",
            "seg_side": "Affiancato",
            "btn_done": "Fine",
            "tag_before_t": "Originale · 4,82 MB",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "Compresso · 640 KB",
            "tag_after_s": "WebP · −87%",
            "hint": "Trascina il cursore per ispezionare · Immagini, Video e PDF",
            "engines": ["PNG Smart e Lossless", "MozJPEG", "HEIC / WebP", "SVG sicuro"],
        },
        "s5": {
            "kicker": "Editor video rapido integrato",
            "headline": "Da clip a GIF nitide,<br>taglia in un attimo",
            "subtitle": "Ritaglia intervalli, esporta GIF fluide (1–30 fps) o estrai audio M4A pulito",
            "bullets": [
                {"t": "GIF fluide 1–30 fps", "d": "Elimina fotogrammi duplicati per peso minimo"},
                {"t": "Taglio preciso 0,1 s", "d": "Comprimi solo la sequenza che ti serve"},
                {"t": "Estrai audio M4A", "d": "Separa la traccia audio lasciando intatto il video"},
            ],
            "win_title": "Editor video rapido",
            "win_sub": "Scegli un intervallo per comprimere, esportare GIF o estrarre audio. Originale protetto.",
            "clip_file": "Demo_Interazione.mov",
            "clip_dur": "00:18.0",
            "trim_title": "Intervallo clip",
            "trim_val": "00:03.2 – 00:11.6 · 8,4 s",
            "tabs": ["Comprimi clip", "Esporta GIF", "Estrai M4A"],
            "param_fps": "FPS · 24 fps",
            "param_size": "Lato max · 960 px",
            "export_ok": "Esportato: Demo_Interazione.gif · 1,8 MB (−82%)",
        },
        "s6": {
            "kicker": "Automazione Pro e Lotti",
            "headline": "Cartelle monitorate, lotti automatici",
            "subtitle": "20 ricette riutilizzabili, filtri file e modelli di output in background",
            "left_title": "Cartelle monitorate e Lotti",
            "left_badge": "3 cartelle attive",
            "queue_banner_l": "Coda in background · 101 completati oggi",
            "queue_banner_r": "1,94 GB risparmiati",
            "folders": [
                {"name": "Archivio Screenshot", "rule": "Scala 2× HiDPI a 1× · Via EXIF", "stat": "28 oggi", "status": "Attiva"},
                {"name": "Esportazioni Design", "rule": "Lotti WebP · Mantieni sottocartelle", "stat": "64 oggi", "status": "Attiva"},
                {"name": "Clip Tutorial", "rule": "Muto ≤ 25 MB · Auto GIF", "stat": "9 oggi", "status": "Attiva"},
            ],
            "left_footer": ["Intere cartelle", "Coda parallela", "Ottimizza PDF"],
            "right_title": "Regole · Esportazioni Design",
            "right_badge": "20 ricette Pro",
            "rules": [
                {"k": "Ricetta applicata", "v": "Asset Web in WebP veloce"},
                {"k": "Tipi inclusi", "v": "Immagini, Video e PDF"},
                {"k": "Sottocartelle", "v": "Monitoraggio ricorsivo · Sì"},
                {"k": "Limiti dimensione", "v": "Immagini ≤ 2 MB · Video ≤ 25 MB"},
                {"k": "Modello nome", "v": "{name}-compressed"},
                {"k": "Azioni rapide", "v": "Comandi Rapidi e Azioni"},
            ],
        },
        "s7": {
            "kicker": "100% Privacy locale",
            "headline": "100% Offline e sicuro.<br>Ogni MB tracciato.",
            "subtitle": "Nessun account, zero upload, rimozione EXIF/GPS e scheda riepilogo da condividere",
            "pillars": [
                {"t": "100% Elaborazione locale", "d": "Immagini, video e OCR girano interamente offline"},
                {"t": "Rimozione EXIF e GPS", "d": "Cancella metadati di fotocamera e posizione"},
                {"t": "Mensola agganciabile", "d": "Nascosta sui bordi, pronta al trascinamento"},
                {"t": "Automazione Pro completa", "d": "Lotti, più cartelle, WebP, GIF e PDF sbloccati"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "Scheda risparmio",
            "card_label": "Spazio totale recuperato",
            "card_hero": "18,42 GB",
            "card_stats": [
                {"k": "Elementi totali", "v": "1.286"},
                {"k": "Questa settimana", "v": "2,84 GB"},
                {"k": "Foto equivalenti", "v": "~3.680"},
            ],
            "card_foot_l": "100% Locale · Zero upload cloud",
            "card_foot_r": "Compressore silenzioso",
        },
    },
    "pt-BR": {
        "common": {"brand": "DropSqueeze", "app_name": "DropSqueeze", "pro": "PRO"},
        "s1": {
            "kicker": "DropSqueeze",
            "headline": "Solte e comprima.<br>Até 85% menor.",
            "subtitle": "Imagens, vídeos, GIFs, SVGs e PDFs comprimidos 100% no dispositivo.<br>Originais sempre intactos.",
            "chips": ["PNG / JPG / WebP / HEIC", "MP4 / MOV / GIF / PDF", "100% Offline"],
            "pod_badge": "Originais intactos · Lotes",
            "pod_title": "Bandeja DropSqueeze",
            "pod_summary": "4 arquivos · 116,8 MB economizados",
            "pod_pct": "−85%",
            "rows": [
                {"kind": "video", "name": "Demo_Produto_2026.mov", "sizes": "128,4 MB → 18,2 MB", "pct": "−86%"},
                {"kind": "image", "name": "Hero_Layout_2x.png", "sizes": "6,4 MB → 820 KB", "pct": "−87%"},
                {"kind": "pdf", "name": "Catalogo_T4.pdf", "sizes": "18,6 MB → 3,1 MB", "pct": "−83%"},
                {"kind": "svg", "name": "Marca_Vetorial.svg", "sizes": "412 KB → 98 KB", "pct": "−76%"},
            ],
            "btn_drag": "Arrastar tudo",
            "btn_compare": "Comparar",
            "btn_copy": "Copiar tudo",
            "modes": ["Equilibrado", "Menor", "Alta qualidade", "Perso"],
        },
        "s2": {
            "kicker": "Barra de menus · Sem esforço",
            "headline": "Copie e comprima,<br>extraia texto na hora",
            "subtitle": "Reduz capturas da área de transferência em segundo plano com Desfazer e OCR offline",
            "pill_title": "Comprimido",
            "pill_pct": "−84%",
            "pill_sub": "Pronto na área de transferência · ⌘V para colar",
            "pill_ocr": "Copiar texto",
            "pill_re": "Menor",
            "pill_undo": "Desfazer",
            "ocr_badge": "OCR offline no dispositivo",
            "ocr_copied": "Copiado automaticamente",
            "ocr_time": "0,3 s · Sem internet",
            "ocr_source_tag": "Detectado na captura",
            "ocr_source_sub": "Extrai texto PT / EN / ZH / JA 100% local",
            "ocr_lines": [
                "Roteiro de lançamento T4 2026",
                "1. Motor nativo local ativo",
                "2. Leitura OCR instantânea offline",
                "3. Originais seguros · Desfazer em 1 clique",
            ],
            "mb_sub": "Compressor de mídia silencioso",
            "mb_tab0": "Resumo",
            "mb_tab1": "Ajustes",
            "mb_pulse": "−84% · 4,8 MB → 780 KB",
            "mb_c1_label": "Processados hoje",
            "mb_c1_val": "42 itens",
            "mb_c1_sub": "Sem limites",
            "mb_c2_label": "Espaço recuperado",
            "mb_c2_val": "14,6 GB",
            "mb_c2_sub": "2,84 GB esta semana",
            "mb_shelf_title": "Coleção da área de transferência",
            "mb_shelf_sub": "12 itens salvos · Use ⌘V a qualquer hora",
            "mb_shelf_state": "Ativo",
        },
        "s3": {
            "kicker": "Hardware H.264 / HEVC · Metas em MB",
            "headline": "Acerte o limite em MB,<br>silencie vídeos em 1 clique",
            "subtitle": "Bitrate multipasse por hardware e modo Tutorial Mudo para caber em qualquer envio",
            "metrics": [
                {"val": "≤ 10 MB", "label": "Pronto para anexos de e-mail"},
                {"val": "≤ 25 MB", "label": "Passa nos limites de chat"},
                {"val": "Sem áudio", "label": "Remove ruídos, reduz 40% mais"},
            ],
            "panel_title": "Limite exato em MB e vídeo mudo",
            "file_name": "Tutorial_Produto_4K.mov",
            "orig_label": "Original",
            "orig_val": "146,2 MB",
            "out_label": "Resultado",
            "out_val": "23,8 MB",
            "pass_badge": "Dentro de 25 MB",
            "pct_badge": "−84%",
            "ruler_left": "0 MB",
            "ruler_target": "Meta 25 MB",
            "ruler_max": "Perso 0,1–5000 MB",
            "specs": ["Mudo · Sem áudio", "HEVC Hardware", "720p · 30 fps", "Bitrate multipasse"],
            "presets_title": "8 perfis em um clique",
            "presets": [
                {"name": "Equilibrado", "active": False},
                {"name": "Chat rápido", "active": False},
                {"name": "Alta qualidade", "active": False},
                {"name": "Anexo de e-mail", "active": False},
                {"name": "Web (WebP)", "active": False},
                {"name": "Tutorial Mudo", "active": True},
                {"name": "Arquivo nítido", "active": False},
                {"name": "Meta MB perso", "active": False},
            ],
        },
        "s4": {
            "kicker": "Estúdio de comparação visual",
            "headline": "Detalhes intactos, conferidos na hora",
            "subtitle": "Quantização PNG nativa, MozJPEG e WebP com controle deslizante em tempo real",
            "win_title": "Qualidade e detalhes",
            "win_badge": "4,18 MB economizados",
            "win_file": "Por_do_Sol_Baia_2880x1800.png",
            "seg_split": "Deslizante",
            "seg_side": "Lado a lado",
            "btn_done": "Concluir",
            "tag_before_t": "Original · 4,82 MB",
            "tag_before_s": "PNG · 2880 × 1800",
            "tag_after_t": "Comprimido · 640 KB",
            "tag_after_s": "WebP · −87%",
            "hint": "Arraste o divisor para comparar · Imagens, Vídeos e PDFs",
            "engines": ["PNG Smart e Sem perdas", "MozJPEG", "HEIC / WebP", "SVG seguro"],
        },
        "s5": {
            "kicker": "Edição rápida de vídeo integrada",
            "headline": "Vire GIF em segundos,<br>recorte o trecho ideal",
            "subtitle": "Recorte trechos, exporte GIFs fluidos (1–30 fps) ou extraia áudio M4A limpo",
            "bullets": [
                {"t": "GIFs nítidos 1–30 fps", "d": "Remove quadros repetidos para arquivos leves"},
                {"t": "Recorte de 0,1 s", "d": "Comprima apenas o trecho que você precisa"},
                {"t": "Extrair áudio M4A", "d": "Separe a faixa de áudio sem alterar o vídeo"},
            ],
            "win_title": "Edição rápida de vídeo",
            "win_sub": "Escolha um trecho para comprimir, exportar GIF ou extrair áudio. Original preservado.",
            "clip_file": "Demo_Interacao.mov",
            "clip_dur": "00:18.0",
            "trim_title": "Intervalo",
            "trim_val": "00:03.2 – 00:11.6 · 8,4 s",
            "tabs": ["Comprimir", "Exportar GIF", "Extrair M4A"],
            "param_fps": "FPS · 24 fps",
            "param_size": "Lado máx · 960 px",
            "export_ok": "Exportado: Demo_Interacao.gif · 1,8 MB (82% menor)",
        },
        "s6": {
            "kicker": "Automação Pro e Lotes",
            "headline": "Pastas monitoradas, lotes automáticos",
            "subtitle": "20 receitas reutilizáveis, filtros de nome e modelos de saída em segundo plano",
            "left_title": "Pastas monitoradas e Lotes",
            "left_badge": "3 pastas ativas",
            "queue_banner_l": "Fila em segundo plano · 101 feitos hoje",
            "queue_banner_r": "1,94 GB salvos",
            "folders": [
                {"name": "Arquivo Capturas", "rule": "Reduz 2× HiDPI para 1× · Remove EXIF", "stat": "28 hoje", "status": "Ativa"},
                {"name": "Exports Design", "rule": "WebP em lote · Mantém subpastas", "stat": "64 hoje", "status": "Ativa"},
                {"name": "Clipes Tutoriais", "rule": "Mudo ≤ 25 MB · Auto GIF", "stat": "9 hoje", "status": "Ativa"},
            ],
            "left_footer": ["Pastas inteiras", "Fila paralela", "Otimização PDF"],
            "right_title": "Regras · Exports Design",
            "right_badge": "20 receitas Pro",
            "rules": [
                {"k": "Receita aplicada", "v": "Ativos Web para WebP rápido"},
                {"k": "Tipos incluídos", "v": "Imagens, Vídeos e PDFs"},
                {"k": "Subpastas", "v": "Monitoramento recursivo · Sim"},
                {"k": "Limites", "v": "Imagens ≤ 2 MB · Vídeo ≤ 25 MB"},
                {"k": "Modelo de nome", "v": "{name}-compressed"},
                {"k": "Integrações", "v": "Atalhos e Ações rápidas"},
            ],
        },
        "s7": {
            "kicker": "100% Privacidade local",
            "headline": "100% Offline e seguro.<br>Cada MB visível.",
            "subtitle": "Sem contas, zero uploads, limpeza de EXIF/GPS e cartão de economia compartilhável",
            "pillars": [
                {"t": "100% Local no dispositivo", "d": "Compressão, vídeo e OCR rodam totalmente offline"},
                {"t": "Limpe EXIF e GPS", "d": "Remova dados de câmera e local antes de enviar"},
                {"t": "Bandeja acoplável", "d": "Fica nas bordas e abre ao arrastar arquivos"},
                {"t": "Automação Pro completa", "d": "Lotes ilimitados, várias pastas, WebP, GIF e PDF"},
            ],
            "card_app": "DropSqueeze",
            "card_badge": "Cartão economia",
            "card_label": "Espaço total recuperado",
            "card_hero": "18,42 GB",
            "card_stats": [
                {"k": "Total de itens", "v": "1.286"},
                {"k": "Esta semana", "v": "2,84 GB"},
                {"k": "Equiv. fotos", "v": "~3.680"},
            ],
            "card_foot_l": "100% Local · Zero envio para nuvem",
            "card_foot_r": "Compressor silencioso",
        },
    },
}


BASE_CSS = """
* {
  box-sizing: border-box;
  -webkit-font-smoothing: antialiased;
  -moz-osx-font-smoothing: grayscale;
}
html, body {
  margin: 0;
  padding: 0;
  width: 1440px;
  height: 900px;
  overflow: hidden;
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang SC", "Hiragino Sans GB", "Helvetica Neue", sans-serif;
  font-variant-numeric: tabular-nums;
}
.canvas {
  position: relative;
  width: 1440px;
  height: 900px;
  overflow: hidden;
  display: flex;
  flex-direction: column;
}
/* Background Themes */
.theme-cobalt {
  background: radial-gradient(circle at 82% 20%, rgba(120, 232, 255, 0.35), transparent 44%),
              radial-gradient(circle at 12% 85%, rgba(0, 210, 255, 0.25), transparent 42%),
              linear-gradient(135deg, #00B8FF 0%, #006CF2 48%, #0035B8 100%);
  color: #FFFFFF;
}
.theme-mist {
  background: radial-gradient(circle at 85% 15%, rgba(0, 150, 255, 0.14), transparent 45%),
              radial-gradient(circle at 15% 90%, rgba(46, 199, 115, 0.10), transparent 40%),
              linear-gradient(160deg, #F5F9FF 0%, #E4F0FF 55%, #D3E6FF 100%);
  color: #0B172E;
}
.theme-midnight {
  background: radial-gradient(circle at 75% 24%, rgba(0, 180, 255, 0.28), transparent 46%),
              radial-gradient(circle at 18% 82%, rgba(46, 199, 115, 0.16), transparent 42%),
              linear-gradient(145deg, #050F26 0%, #0A2257 52%, #0C3B8E 100%);
  color: #FFFFFF;
}
.theme-arctic {
  background: radial-gradient(circle at 50% 0%, rgba(0, 132, 255, 0.12), transparent 55%),
              linear-gradient(175deg, #F8FBFF 0%, #EAF3FF 58%, #DCEBFF 100%);
  color: #0B172E;
}
.theme-azure {
  background: radial-gradient(circle at 80% 78%, rgba(0, 224, 255, 0.28), transparent 44%),
              radial-gradient(circle at 20% 18%, rgba(46, 199, 115, 0.14), transparent 40%),
              linear-gradient(135deg, #0094FF 0%, #0054E3 50%, #082B8A 100%);
  color: #FFFFFF;
}
.theme-slate {
  background: radial-gradient(circle at 15% 15%, rgba(0, 122, 255, 0.14), transparent 45%),
              radial-gradient(circle at 88% 85%, rgba(46, 199, 115, 0.12), transparent 40%),
              linear-gradient(160deg, #F1F6FF 0%, #E1ECFF 52%, #D4E4FF 100%);
  color: #0B172E;
}
.theme-horizon {
  background: radial-gradient(circle at 72% 44%, rgba(0, 196, 255, 0.34), transparent 48%),
              radial-gradient(circle at 22% 85%, rgba(46, 199, 115, 0.16), transparent 40%),
              linear-gradient(135deg, #04122E 0%, #0042C2 54%, #0092FF 100%);
  color: #FFFFFF;
}

/* Signature Icon Chevron Watermarks */
.chevron-bg {
  position: absolute;
  inset: 0;
  pointer-events: none;
  z-index: 0;
}

.stage {
  position: relative;
  z-index: 1;
  width: 100%;
  height: 100%;
  padding: 58px 68px;
}

/* Typography */
.kicker {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  padding: 7px 14px;
  border-radius: 999px;
  font-size: 14px;
  font-weight: 700;
  letter-spacing: 0.02em;
}
.kicker-on-dark {
  background: rgba(255, 255, 255, 0.16);
  border: 1px solid rgba(255, 255, 255, 0.28);
  color: #FFFFFF;
  backdrop-filter: blur(12px);
}
.kicker-on-light {
  background: rgba(0, 108, 242, 0.10);
  border: 1px solid rgba(0, 108, 242, 0.22);
  color: #0058CC;
}

h1.hero-title {
  margin: 18px 0 16px 0;
  font-size: 66px;
  line-height: 1.09;
  font-weight: 800;
  letter-spacing: -0.025em;
}
h1.top-title {
  margin: 12px 0 10px 0;
  font-size: 56px;
  line-height: 1.1;
  font-weight: 800;
  letter-spacing: -0.025em;
}
p.hero-sub {
  margin: 0;
  font-size: 22px;
  line-height: 1.48;
  font-weight: 500;
}
.sub-on-dark { color: rgba(255, 255, 255, 0.88); }
.sub-on-light { color: rgba(11, 23, 46, 0.72); }

/* Chips */
.chip-row {
  display: flex;
  flex-wrap: wrap;
  gap: 10px;
  margin-top: 26px;
}
.spec-chip {
  padding: 9px 15px;
  border-radius: 12px;
  font-size: 14px;
  font-weight: 700;
}
.spec-chip-dark {
  background: rgba(255, 255, 255, 0.14);
  border: 1px solid rgba(255, 255, 255, 0.24);
  color: #FFFFFF;
}
.spec-chip-light {
  background: rgba(255, 255, 255, 0.78);
  border: 1px solid rgba(11, 23, 46, 0.10);
  color: #0B172E;
}

/* Native Dark Glass Panels (faithful to DesignSystem.swift) */
.glass-window {
  background: rgba(20, 22, 28, 0.92);
  border-radius: 22px;
  border: 1px solid rgba(255, 255, 255, 0.16);
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.22),
    0 34px 72px rgba(3, 10, 28, 0.44),
    0 10px 24px rgba(3, 10, 28, 0.24);
  color: #F5F7FB;
  overflow: hidden;
}
.sub-card {
  background: rgba(255, 255, 255, 0.065);
  border: 1px solid rgba(255, 255, 255, 0.11);
  border-radius: 13px;
}
.emerald-pill {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 5px 11px;
  border-radius: 999px;
  background: rgba(46, 199, 115, 0.18);
  border: 1px solid rgba(46, 199, 115, 0.42);
  color: #42DF89;
  font-size: 13px;
  font-weight: 800;
}
.cobalt-pill {
  display: inline-flex;
  align-items: center;
  gap: 6px;
  padding: 5px 11px;
  border-radius: 999px;
  background: rgba(10, 132, 255, 0.22);
  border: 1px solid rgba(72, 168, 255, 0.45);
  color: #70BDFF;
  font-size: 12.5px;
  font-weight: 700;
}
.cobalt-btn {
  background: linear-gradient(180deg, #1E90FF 0%, #0066EE 100%);
  border: 1px solid rgba(255, 255, 255, 0.30);
  color: #FFFFFF;
  border-radius: 10px;
  font-weight: 700;
  box-shadow: 0 6px 16px rgba(0, 102, 238, 0.38);
}
.soft-btn {
  background: rgba(255, 255, 255, 0.09);
  border: 1px solid rgba(255, 255, 255, 0.14);
  color: #F2F5FA;
  border-radius: 10px;
  font-weight: 600;
}
.app-icon-img {
  border-radius: 22.4%;
  box-shadow: 0 10px 24px rgba(0, 20, 60, 0.32);
}

/* Locale Font Stacks & Latin Responsive Adjustments */
body.locale-zh-Hant {
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "PingFang TC", "Hiragino Sans CNS", "Helvetica Neue", sans-serif;
}
body.locale-ja {
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Hiragino Sans", "Hiragino Kaku Gothic ProN", "Helvetica Neue", sans-serif;
}
body.locale-ko {
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Apple SD Gothic Neo", "Helvetica Neue", sans-serif;
}
body.locale-latin {
  font-family: -apple-system, BlinkMacSystemFont, "SF Pro Display", "Helvetica Neue", sans-serif;
}
body.locale-latin h1.hero-title {
  font-size: 52px !important;
  line-height: 1.08 !important;
}
body.locale-latin h1.top-title {
  font-size: 46px !important;
  line-height: 1.1 !important;
}
body.locale-latin p.hero-sub {
  font-size: 19px !important;
  line-height: 1.44 !important;
}
body.locale-latin .spec-chip {
  font-size: 13px;
  padding: 8px 13px;
}
body.locale-ja h1.hero-title {
  font-size: 56px !important;
  line-height: 1.1 !important;
}
body.locale-ja h1.top-title {
  font-size: 48px !important;
}
body.locale-ko h1.hero-title {
  font-size: 58px !important;
}
body.locale-ko h1.top-title {
  font-size: 50px !important;
}
"""


def chevron_watermark_svg(opacity: float = 0.09, color: str = "#FFFFFF") -> str:
    return f"""
    <svg class="chevron-bg" viewBox="0 0 1440 900" fill="none" xmlns="http://www.w3.org/2000/svg">
      <path d="M-40 160 L190 450 L-40 740" stroke="{color}" stroke-opacity="{opacity}" stroke-width="76" stroke-linecap="round" stroke-linejoin="round"/>
      <path d="M1480 160 L1250 450 L1480 740" stroke="{color}" stroke-opacity="{opacity}" stroke-width="76" stroke-linecap="round" stroke-linejoin="round"/>
    </svg>
    """


def sf_svg(name: str, color: str = "currentColor", size: int = 16) -> str:
    paths = {
        "drag": f'<svg width="{size}" height="{size}" viewBox="0 0 20 20" fill="none"><path d="M10 3v14M3 10h14M10 3L7.5 5.5M10 3l2.5 2.5M10 17l-2.5-2.5M10 17l2.5-2.5M3 10l2.5-2.5M3 10l2.5 2.5M17 10l-2.5-2.5M17 10l-2.5 2.5" stroke="{color}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>',
        "ocr": f'<svg width="{size}" height="{size}" viewBox="0 0 20 20" fill="none"><path d="M3 6.5V4.5A1.5 1.5 0 0 1 4.5 3h2M13.5 3h2A1.5 1.5 0 0 1 17 4.5v2M17 13.5v2a1.5 1.5 0 0 1-1.5 1.5h-2M6.5 17h-2A1.5 1.5 0 0 1 3 15.5v-2" stroke="{color}" stroke-width="1.8" stroke-linecap="round"/><path d="M6.5 8h7M6.5 11.5h4.5" stroke="{color}" stroke-width="1.8" stroke-linecap="round"/></svg>',
        "mute": f'<svg width="{size}" height="{size}" viewBox="0 0 20 20" fill="none"><path d="M3.5 8.2h2.8l4.2-3.4v10.4L6.3 11.8H3.5a1 1 0 0 1-1-1V9.2a1 1 0 0 1 1-1Z" fill="{color}"/><path d="M14 7.5l4 5M18 7.5l-4 5" stroke="{color}" stroke-width="1.8" stroke-linecap="round"/></svg>',
        "scissors": f'<svg width="{size}" height="{size}" viewBox="0 0 20 20" fill="none"><circle cx="5.5" cy="6" r="2.3" stroke="{color}" stroke-width="1.7"/><circle cx="5.5" cy="14" r="2.3" stroke="{color}" stroke-width="1.7"/><path d="M7.5 7.2L16.5 14M7.5 12.8L16.5 6" stroke="{color}" stroke-width="1.8" stroke-linecap="round"/></svg>',
        "film": f'<svg width="{size}" height="{size}" viewBox="0 0 20 20" fill="none"><rect x="2.5" y="4" width="15" height="12" rx="2.2" stroke="{color}" stroke-width="1.7"/><path d="M6 4v12M14 4v12M2.5 8h3.5M2.5 12h3.5M14 8h3.5M14 12h3.5" stroke="{color}" stroke-width="1.5"/></svg>',
        "folder": f'<svg width="{size}" height="{size}" viewBox="0 0 20 20" fill="none"><path d="M2.5 5.5A1.5 1.5 0 0 1 4 4h4l1.6 1.8H16A1.5 1.5 0 0 1 17.5 7.3v7.2A1.5 1.5 0 0 1 16 16H4a1.5 1.5 0 0 1-1.5-1.5V5.5Z" fill="{color}" fill-opacity="0.22" stroke="{color}" stroke-width="1.6" stroke-linejoin="round"/></svg>',
        "lock": f'<svg width="{size}" height="{size}" viewBox="0 0 20 20" fill="none"><rect x="4" y="8.5" width="12" height="8.5" rx="2.2" stroke="{color}" stroke-width="1.7"/><path d="M6.8 8.5V6.3a3.2 3.2 0 1 1 6.4 0v2.2" stroke="{color}" stroke-width="1.7" stroke-linecap="round"/></svg>',
        "compress": f'<svg width="{size}" height="{size}" viewBox="0 0 20 20" fill="none"><path d="M4 16L8.5 11.5M8.5 11.5H5M8.5 11.5V15M16 4l-4.5 4.5M11.5 8.5H15M11.5 8.5V5" stroke="{color}" stroke-width="1.9" stroke-linecap="round" stroke-linejoin="round"/></svg>',
    }
    return paths[name]


def thumb_svg(kind: str) -> str:
    if kind == "video":
        return """
        <svg width="52" height="52" viewBox="0 0 52 52" fill="none" xmlns="http://www.w3.org/2000/svg">
          <defs>
            <linearGradient id="tv" x1="0" y1="0" x2="52" y2="52" gradientUnits="userSpaceOnUse">
              <stop stop-color="#00AEFF"/><stop offset="1" stop-color="#0044CC"/>
            </linearGradient>
          </defs>
          <rect width="52" height="52" rx="11" fill="url(#tv)"/>
          <rect x="7" y="10" width="38" height="22" rx="4" fill="rgba(255,255,255,0.16)"/>
          <circle cx="26" cy="21" r="9" fill="rgba(0,0,0,0.45)"/>
          <path d="M23.5 16.8 L30.5 21 L23.5 25.2 Z" fill="#FFFFFF"/>
          <rect x="8" y="38" width="24" height="3.5" rx="1.75" fill="rgba(255,255,255,0.65)"/>
          <rect x="35" y="38" width="9" height="3.5" rx="1.75" fill="#42DF89"/>
        </svg>"""
    if kind == "image":
        return """
        <svg width="52" height="52" viewBox="0 0 52 52" fill="none" xmlns="http://www.w3.org/2000/svg">
          <defs>
            <linearGradient id="ti" x1="0" y1="0" x2="52" y2="52" gradientUnits="userSpaceOnUse">
              <stop stop-color="#FF9A5A"/><stop offset="0.55" stop-color="#FF5E7E"/><stop offset="1" stop-color="#5D4BFF"/>
            </linearGradient>
          </defs>
          <rect width="52" height="52" rx="11" fill="url(#ti)"/>
          <circle cx="17" cy="17" r="5" fill="#FFE07D"/>
          <path d="M4 40 L18 25 L29 36 L37 28 L48 40 V44 C48 46.2 46.2 48 44 48 H8 C5.8 48 4 46.2 4 44 Z" fill="rgba(16,20,38,0.55)"/>
        </svg>"""
    if kind == "pdf":
        return """
        <svg width="52" height="52" viewBox="0 0 52 52" fill="none" xmlns="http://www.w3.org/2000/svg">
          <rect width="52" height="52" rx="11" fill="#2A2033"/>
          <rect x="11" y="8" width="30" height="36" rx="5" fill="#FF5C6C"/>
          <rect x="16" y="15" width="20" height="3.5" rx="1.75" fill="#FFFFFF"/>
          <rect x="16" y="22" width="14" height="3" rx="1.5" fill="rgba(255,255,255,0.72)"/>
          <text x="26" y="38" text-anchor="middle" fill="#FFFFFF" font-size="10" font-weight="800" font-family="-apple-system,sans-serif">PDF</text>
        </svg>"""
    return """
    <svg width="52" height="52" viewBox="0 0 52 52" fill="none" xmlns="http://www.w3.org/2000/svg">
      <rect width="52" height="52" rx="11" fill="#172A3A"/>
      <polygon points="26,11 40,36 12,36" fill="none" stroke="#38D6FF" stroke-width="3" stroke-linejoin="round"/>
      <circle cx="26" cy="11" r="3" fill="#42DF89"/>
      <circle cx="40" cy="36" r="3" fill="#42DF89"/>
      <circle cx="12" cy="36" r="3" fill="#42DF89"/>
    </svg>"""


def wrap_doc(body_html: str, lang: str = "zh-Hans", extra_css: str = "") -> str:
    latin_cls = " locale-latin" if lang in LATIN_LOCALES else ""
    return f"""<!DOCTYPE html>
<html lang="{lang}">
<head>
<meta charset="utf-8">
<style>
{BASE_CSS}
{extra_css}
</style>
</head>
<body class="locale-{lang}{latin_cls}">
{body_html}
</body>
</html>"""


def render_slide_1(t: dict, icon_uri: str, lang: str) -> str:
    s = t["s1"]
    chips_html = "".join(f'<div class="spec-chip spec-chip-dark">{c}</div>' for c in s["chips"])
    rows_html = ""
    for r in s["rows"]:
        rows_html += f"""
        <div class="sub-card" style="display:flex;align-items:center;gap:14px;padding:12px 15px;">
          <div style="flex-shrink:0;">{thumb_svg(r["kind"])}</div>
          <div style="flex:1;min-width:0;">
            <div style="font-size:16px;font-weight:700;color:#F7F9FC;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">{r["name"]}</div>
            <div style="font-size:13.5px;color:rgba(255,255,255,0.62);margin-top:3px;font-weight:500;">{r["sizes"]}</div>
          </div>
          <div class="emerald-pill" style="font-size:14.5px;padding:6px 12px;">{r["pct"]}</div>
        </div>
        """
    modes_html = ""
    for i, m in enumerate(s["modes"]):
        bg = "background:rgba(255,255,255,0.16);color:#FFF;box-shadow:inset 0 1px 0 rgba(255,255,255,0.22);" if i == 1 else "color:rgba(255,255,255,0.65);"
        modes_html += f'<div style="flex:1;text-align:center;padding:8px 4px;border-radius:9px;font-size:13px;font-weight:700;{bg}">{m}</div>'

    body = f"""
    <div class="canvas theme-cobalt">
      {chevron_watermark_svg(0.08, "#FFFFFF")}
      <div class="stage" style="display:flex;align-items:center;gap:54px;">
        <!-- Left Hero Copy -->
        <div style="width:580px;flex-shrink:0;">
          <div style="display:flex;align-items:center;gap:16px;margin-bottom:24px;">
            <img src="{icon_uri}" class="app-icon-img" width="76" height="76" alt="icon" />
            <div class="kicker kicker-on-dark" style="font-size:16px;padding:9px 18px;">{s["kicker"]}</div>
          </div>
          <h1 class="hero-title" style="font-size:70px;">{s["headline"]}</h1>
          <p class="hero-sub sub-on-dark" style="font-size:23px;">{s["subtitle"]}</p>
          <div class="chip-row">{chips_html}</div>
        </div>

        <!-- Right Oversized DropZone Pod -->
        <div style="flex:1;position:relative;display:flex;justify-content:center;align-items:center;">
          <!-- Ambient glow behind pod -->
          <div style="position:absolute;width:540px;height:520px;background:radial-gradient(circle, rgba(95,255,176,0.24) 0%, rgba(0,210,255,0.18) 45%, transparent 72%);filter:blur(20px);"></div>

          <div style="position:relative;width:640px;">
            <!-- Floating benefit pill -->
            <div style="position:absolute;top:-22px;right:24px;z-index:5;background:linear-gradient(135deg,#2EC773,#15A658);color:#FFFFFF;padding:9px 18px;border-radius:999px;font-size:14.5px;font-weight:800;box-shadow:0 12px 28px rgba(10,45,25,0.36);border:1px solid rgba(255,255,255,0.35);">
              ✓ {s["pod_badge"]}
            </div>

            <div class="glass-window" style="padding:22px 24px 20px 24px;">
              <!-- Top drag handle -->
              <div style="width:48px;height:4px;border-radius:999px;background:rgba(255,255,255,0.26);margin:0 auto 16px auto;"></div>

              <!-- Pod Header -->
              <div style="display:flex;align-items:center;gap:12px;margin-bottom:18px;">
                <img src="{icon_uri}" width="38" height="38" style="border-radius:9px;" alt="app" />
                <div style="flex:1;">
                  <div style="font-size:17px;font-weight:800;color:#FFFFFF;">{s["pod_title"]}</div>
                  <div style="font-size:13.5px;color:rgba(255,255,255,0.68);margin-top:1px;">{s["pod_summary"]}</div>
                </div>
                <div class="emerald-pill" style="font-size:15px;padding:6px 14px;">{s["pod_pct"]}</div>
              </div>

              <!-- 4 Batch Compressed Rows -->
              <div style="display:flex;flex-direction:column;gap:10px;">
                {rows_html}
              </div>

              <!-- Actions -->
              <div style="display:flex;gap:10px;margin-top:16px;">
                <div class="cobalt-btn" style="flex:2.2;display:flex;align-items:center;justify-content:center;gap:8px;padding:12px 14px;font-size:15px;">{sf_svg("drag", "#FFFFFF", 16)}<span>{s["btn_drag"]}</span></div>
                <div class="soft-btn" style="flex:0.9;display:flex;align-items:center;justify-content:center;padding:12px 10px;font-size:14.5px;">{s["btn_compare"]}</div>
                <div class="soft-btn" style="flex:1.1;display:flex;align-items:center;justify-content:center;padding:12px 10px;font-size:14.5px;">{s["btn_copy"]}</div>
              </div>

              <!-- Mode Strip -->
              <div style="display:flex;gap:4px;padding:4px;margin-top:14px;background:rgba(255,255,255,0.06);border:1px solid rgba(255,255,255,0.10);border-radius:12px;">
                {modes_html}
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>"""
    return wrap_doc(body, lang)


def render_slide_2(t: dict, icon_uri: str, lang: str) -> str:
    s = t["s2"]
    ocr_lines_html = "".join(
        f'<div style="padding:10px 14px;border-radius:10px;background:rgba(255,255,255,0.06);border:1px solid rgba(255,255,255,0.09);font-size:15px;font-weight:600;color:#EFF4FC;">{line}</div>'
        for line in s["ocr_lines"]
    )
    body = f"""
    <div class="canvas theme-mist">
      {chevron_watermark_svg(0.065, "#006CF2")}
      <div class="stage" style="padding:46px 64px;display:flex;flex-direction:column;">
        <!-- Top Header -->
        <div style="display:flex;align-items:flex-end;justify-content:space-between;margin-bottom:26px;">
          <div style="max-width:760px;">
            <div class="kicker kicker-on-light">{s["kicker"]}</div>
            <h1 class="top-title" style="font-size:58px;margin-bottom:8px;">{s["headline"]}</h1>
          </div>
          <div style="max-width:480px;padding-bottom:10px;">
            <p class="hero-sub sub-on-light" style="font-size:21px;">{s["subtitle"]}</p>
          </div>
        </div>

        <!-- Abstract Menu Bar Strip + Floating Pill HUD -->
        <div style="display:flex;flex-direction:column;align-items:center;gap:16px;margin-bottom:24px;">
          <!-- Abstract top bar -->
          <div style="width:100%;height:38px;border-radius:12px;background:rgba(16,22,34,0.88);border:1px solid rgba(255,255,255,0.18);box-shadow:0 10px 24px rgba(10,30,70,0.16);display:flex;align-items:center;justify-content:flex-end;padding:0 18px;gap:18px;color:rgba(255,255,255,0.85);font-size:13.5px;font-weight:600;">
            <div style="margin-right:auto;display:flex;align-items:center;gap:10px;">
              <span style="width:10px;height:10px;border-radius:50%;background:#2EC773;display:inline-block;"></span>
              <span style="color:rgba(255,255,255,0.92);font-weight:700;">DropSqueeze</span>
            </div>
            <!-- Highlighted menu bar droplet icon -->
            <div style="display:flex;align-items:center;gap:7px;padding:4px 10px;border-radius:7px;background:rgba(0,132,255,0.34);border:1px solid rgba(72,180,255,0.6);">
              <img src="{icon_uri}" width="18" height="18" style="border-radius:4px;" alt="mb" />
              <span style="font-size:12.5px;font-weight:700;color:#FFF;">−84%</span>
            </div>
            <svg width="16" height="14" viewBox="0 0 16 14" fill="none"><path d="M1 4.5C4.8 1 11.2 1 15 4.5M3.5 7.5C6 5.2 10 5.2 12.5 7.5M6.2 10.5C7.2 9.5 8.8 9.5 9.8 10.5" stroke="white" stroke-width="1.6" stroke-linecap="round"/></svg>
            <span>15:14</span>
          </div>

          <!-- Floating Pill HUD -->
          <div class="glass-window" style="width:940px;border-radius:999px;padding:15px 24px;display:flex;align-items:center;gap:16px;box-shadow:0 24px 52px rgba(5,25,65,0.30);">
            <div style="width:44px;height:44px;border-radius:50%;background:rgba(46,199,115,0.20);border:1px solid rgba(46,199,115,0.45);display:flex;align-items:center;justify-content:center;flex-shrink:0;">
              <svg width="20" height="20" viewBox="0 0 20 20" fill="none"><path d="M4.5 10.5L8.2 14.2L15.5 6.5" stroke="#42DF89" stroke-width="2.6" stroke-linecap="round" stroke-linejoin="round"/></svg>
            </div>
            <div style="flex:1;">
              <div style="display:flex;align-items:center;gap:10px;">
                <span style="font-size:18px;font-weight:800;color:#FFF;">{s["pill_title"]}</span>
                <span class="emerald-pill" style="font-size:14px;padding:4px 10px;">{s["pill_pct"]}</span>
              </div>
              <div style="font-size:14px;color:rgba(255,255,255,0.68);margin-top:2px;">{s["pill_sub"]}</div>
            </div>
            <div class="cobalt-btn" style="display:inline-flex;align-items:center;gap:7px;padding:10px 18px;font-size:14.5px;border-radius:999px;">{sf_svg("ocr", "#FFFFFF", 15)}<span>{s["pill_ocr"]}</span></div>
            <div class="soft-btn" style="padding:10px 16px;font-size:14px;border-radius:999px;">{s["pill_re"]}</div>
            <div class="soft-btn" style="padding:10px 16px;font-size:14px;border-radius:999px;">{s["pill_undo"]}</div>
          </div>
        </div>

        <!-- Bottom Dual Cards: OCR Result + MenuBar Overview -->
        <div style="display:flex;gap:28px;flex:1;min-height:0;">
          <!-- Left: Offline OCR Card -->
          <div class="glass-window" style="flex:1.05;padding:26px;display:flex;flex-direction:column;justify-content:space-between;">
            <div style="display:flex;align-items:center;justify-content:space-between;">
              <div style="display:flex;align-items:center;gap:10px;">
                <div style="width:38px;height:38px;border-radius:10px;background:rgba(0,132,255,0.22);border:1px solid rgba(72,168,255,0.45);display:flex;align-items:center;justify-content:center;">{sf_svg("ocr", "#70BDFF", 20)}</div>
                <div>
                  <div style="font-size:18px;font-weight:800;color:#FFF;">{s["ocr_badge"]}</div>
                  <div style="font-size:13px;color:rgba(255,255,255,0.58);">{s["ocr_time"]}</div>
                </div>
              </div>
              <div class="emerald-pill" style="font-size:13px;">✓ {s["ocr_copied"]}</div>
            </div>

            <!-- Compact Visual Screenshot -> OCR Preview Strip -->
            <div class="sub-card" style="padding:12px 14px;display:flex;align-items:center;gap:14px;">
              <div style="width:128px;height:68px;border-radius:9px;background:linear-gradient(135deg,#13284E,#1D4587);border:1px solid rgba(112,189,255,0.40);padding:8px 10px;display:flex;flex-direction:column;justify-content:space-between;flex-shrink:0;">
                <div style="height:6px;width:62%;border-radius:3px;background:rgba(112,189,255,0.85);"></div>
                <div style="height:5px;width:88%;border-radius:3px;background:rgba(66,223,137,0.75);"></div>
                <div style="height:5px;width:78%;border-radius:3px;background:rgba(255,255,255,0.45);"></div>
                <div style="height:5px;width:70%;border-radius:3px;background:rgba(112,189,255,0.65);"></div>
              </div>
              <div style="flex:1;">
                <div style="font-size:14px;font-weight:800;color:#70BDFF;">{s["ocr_source_tag"]}</div>
                <div style="font-size:12.5px;color:rgba(255,255,255,0.65);margin-top:4px;">{s["ocr_source_sub"]}</div>
              </div>
            </div>

            <div style="display:flex;flex-direction:column;gap:9px;">
              {ocr_lines_html}
            </div>
          </div>

          <!-- Right: MenuBar Popover Overview (PRO state, zero price/free words) -->
          <div class="glass-window" style="flex:0.95;padding:24px 26px;display:flex;flex-direction:column;justify-content:space-between;">
            <div style="display:flex;align-items:center;gap:12px;">
              <img src="{icon_uri}" width="40" height="40" style="border-radius:10px;" alt="app" />
              <div style="flex:1;">
                <div style="display:flex;align-items:center;gap:8px;">
                  <span style="font-size:17px;font-weight:800;">{t["common"]["app_name"]}</span>
                  <span class="cobalt-pill" style="font-size:11px;padding:3px 9px;">✦ {t["common"]["pro"]}</span>
                </div>
                <div style="font-size:12.5px;color:rgba(255,255,255,0.62);margin-top:2px;">{s["mb_sub"]}</div>
              </div>
              <div style="display:flex;gap:4px;padding:4px;border-radius:10px;background:rgba(255,255,255,0.07);">
                <span style="padding:5px 12px;border-radius:7px;background:rgba(255,255,255,0.16);font-size:12.5px;font-weight:700;">{s["mb_tab0"]}</span>
                <span style="padding:5px 12px;font-size:12.5px;color:rgba(255,255,255,0.65);font-weight:600;">{s["mb_tab1"]}</span>
              </div>
            </div>

            <div class="sub-card" style="padding:11px 14px;display:flex;align-items:center;gap:10px;">
              <span style="width:9px;height:9px;border-radius:50%;background:#2EC773;box-shadow:0 0 8px #2EC773;"></span>
              <span style="font-size:14px;font-weight:600;color:#EAEFF8;">{s["mb_pulse"]}</span>
            </div>

            <div style="display:flex;gap:12px;">
              <div class="sub-card" style="flex:1;padding:14px;">
                <div style="font-size:12.5px;color:rgba(255,255,255,0.62);">{s["mb_c1_label"]}</div>
                <div style="font-size:26px;font-weight:800;margin:4px 0 2px 0;">{s["mb_c1_val"]}</div>
                <div style="font-size:12.5px;color:#42DF89;font-weight:700;">{s["mb_c1_sub"]}</div>
              </div>
              <div class="sub-card" style="flex:1;padding:14px;">
                <div style="font-size:12.5px;color:rgba(255,255,255,0.62);">{s["mb_c2_label"]}</div>
                <div style="font-size:26px;font-weight:800;color:#4DA6FF;margin:4px 0 2px 0;">{s["mb_c2_val"]}</div>
                <div style="font-size:12.5px;color:rgba(255,255,255,0.65);">{s["mb_c2_sub"]}</div>
              </div>
            </div>

            <div class="sub-card" style="padding:12px 14px;display:flex;align-items:center;justify-content:space-between;">
              <div>
                <div style="font-size:14px;font-weight:700;">{s["mb_shelf_title"]}</div>
                <div style="font-size:12.5px;color:rgba(255,255,255,0.60);margin-top:2px;">{s["mb_shelf_sub"]}</div>
              </div>
              <div class="emerald-pill" style="font-size:12.5px;">● {s["mb_shelf_state"]}</div>
            </div>
          </div>
        </div>
      </div>
    </div>"""
    return wrap_doc(body, lang)


def render_slide_3(t: dict, icon_uri: str, lang: str) -> str:
    s = t["s3"]
    metrics_html = ""
    for m in s["metrics"]:
        metrics_html += f"""
        <div style="background:rgba(255,255,255,0.09);border:1px solid rgba(255,255,255,0.16);border-radius:16px;padding:16px 18px;display:flex;align-items:center;justify-content:space-between;">
          <div style="font-size:24px;font-weight:800;color:#4DA6FF;">{m["val"]}</div>
          <div style="font-size:16px;font-weight:600;color:rgba(255,255,255,0.90);">{m["label"]}</div>
        </div>"""

    presets_html = ""
    for p in s["presets"]:
        if p["active"]:
            presets_html += f'<div class="cobalt-btn" style="display:flex;align-items:center;justify-content:center;gap:6px;padding:11px 10px;font-size:13.5px;text-align:center;">{sf_svg("mute", "#FFFFFF", 14)}<span>{p["name"]}</span></div>'
        else:
            presets_html += f'<div class="soft-btn" style="display:flex;align-items:center;justify-content:center;padding:11px 10px;font-size:13.5px;text-align:center;color:rgba(255,255,255,0.82);">{p["name"]}</div>'

    specs_html = "".join(
        f'<div class="cobalt-pill" style="font-size:13px;padding:6px 12px;">{sp}</div>'
        for sp in s["specs"]
    )

    body = f"""
    <div class="canvas theme-midnight">
      {chevron_watermark_svg(0.06, "#4DA6FF")}
      <div class="stage" style="display:flex;align-items:center;gap:52px;">
        <!-- Left Copy & Metric Cards -->
        <div style="width:540px;flex-shrink:0;">
          <div class="kicker kicker-on-dark">{s["kicker"]}</div>
          <h1 class="hero-title" style="font-size:62px;">{s["headline"]}</h1>
          <p class="hero-sub sub-on-dark" style="font-size:21px;">{s["subtitle"]}</p>
          <div style="display:flex;flex-direction:column;gap:12px;margin-top:28px;">
            {metrics_html}
          </div>
        </div>

        <!-- Right Video Target MB & Silent Panel -->
        <div style="flex:1;">
          <div class="glass-window" style="padding:28px;">
            <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:20px;">
              <div style="display:flex;align-items:center;gap:12px;">
                <img src="{icon_uri}" width="36" height="36" style="border-radius:9px;" alt="app" />
                <div style="font-size:18px;font-weight:800;">{s["panel_title"]}</div>
              </div>
              <div class="emerald-pill" style="font-size:14.5px;">✓ {s["pass_badge"]} · {s["pct_badge"]}</div>
            </div>

            <!-- File Size Transformation Card -->
            <div class="sub-card" style="padding:20px;margin-bottom:18px;">
              <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:16px;">
                <div style="display:flex;align-items:center;gap:12px;">
                  {thumb_svg("video")}
                  <div>
                    <div style="font-size:17px;font-weight:800;">{s["file_name"]}</div>
                    <div style="font-size:13px;color:rgba(255,255,255,0.62);margin-top:3px;">3840 × 2160 → 1280 × 720 · 30 fps</div>
                  </div>
                </div>
              </div>

              <div style="display:flex;align-items:center;gap:16px;margin-bottom:18px;">
                <div style="flex:1;background:rgba(255,255,255,0.05);border-radius:12px;padding:12px 16px;">
                  <div style="font-size:12.5px;color:rgba(255,255,255,0.60);">{s["orig_label"]}</div>
                  <div style="font-size:28px;font-weight:800;color:rgba(255,255,255,0.65);text-decoration:line-through;margin-top:2px;">{s["orig_val"]}</div>
                </div>
                <div style="font-size:26px;font-weight:800;color:#4DA6FF;">→</div>
                <div style="flex:1;background:rgba(46,199,115,0.14);border:1px solid rgba(46,199,115,0.38);border-radius:12px;padding:12px 16px;">
                  <div style="font-size:12.5px;color:#42DF89;font-weight:700;">{s["out_label"]}</div>
                  <div style="font-size:30px;font-weight:800;color:#42DF89;margin-top:2px;">{s["out_val"]}</div>
                </div>
              </div>

              <!-- Target MB Ruler -->
              <div style="position:relative;padding-top:26px;">
                <div style="position:absolute;top:0;left:78%;transform:translateX(-50%);font-size:12.5px;font-weight:800;color:#70BDFF;white-space:nowrap;">▼ {s["ruler_target"]}</div>
                <div style="height:14px;border-radius:999px;background:rgba(255,255,255,0.10);position:relative;overflow:hidden;">
                  <div style="width:74%;height:100%;border-radius:999px;background:linear-gradient(90deg, #0094FF 0%, #2EC773 100%);"></div>
                </div>
                <div style="position:absolute;top:22px;left:78%;width:2.5px;height:22px;background:#70BDFF;"></div>
                <div style="display:flex;justify-content:space-between;font-size:12px;color:rgba(255,255,255,0.58);margin-top:8px;">
                  <span>{s["ruler_left"]}</span>
                  <span>{s["ruler_max"]}</span>
                </div>
              </div>
            </div>

            <!-- Active Specs -->
            <div style="display:flex;flex-wrap:wrap;gap:8px;margin-bottom:18px;">
              {specs_html}
            </div>

            <!-- 8 Presets Grid -->
            <div style="font-size:13.5px;font-weight:700;color:rgba(255,255,255,0.72);margin-bottom:10px;">{s["presets_title"]}</div>
            <div style="display:grid;grid-template-columns:repeat(2, 1fr);gap:9px;">
              {presets_html}
            </div>
          </div>
        </div>
      </div>
    </div>"""
    return wrap_doc(body, lang)


def comparison_artwork_svg() -> str:
    # Crisp, detailed architectural coastal dusk scene for OutputComparisonView
    return """
    <svg viewBox="0 0 1160 460" preserveAspectRatio="xMidYMid slice" width="100%" height="100%" xmlns="http://www.w3.org/2000/svg">
      <defs>
        <linearGradient id="sky" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="#0E1D45"/>
          <stop offset="48%" stop-color="#2255A4"/>
          <stop offset="82%" stop-color="#FF7F6B"/>
          <stop offset="100%" stop-color="#FFD185"/>
        </linearGradient>
        <radialGradient id="sun" cx="56%" cy="58%" r="34%">
          <stop offset="0%" stop-color="#FFF7D1" stop-opacity="0.98"/>
          <stop offset="45%" stop-color="#FF9E6D" stop-opacity="0.55"/>
          <stop offset="100%" stop-color="#FF7F6B" stop-opacity="0"/>
        </radialGradient>
        <linearGradient id="sea" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0%" stop-color="#1E3F7A"/>
          <stop offset="100%" stop-color="#09152E"/>
        </linearGradient>
        <linearGradient id="glass" x1="0" y1="0" x2="1" y2="1">
          <stop offset="0%" stop-color="#87DCFF" stop-opacity="0.55"/>
          <stop offset="100%" stop-color="#194B94" stop-opacity="0.72"/>
        </linearGradient>
      </defs>
      <rect width="1160" height="310" fill="url(#sky)"/>
      <rect width="1160" height="310" fill="url(#sun)"/>
      <!-- Distant mountains -->
      <path d="M0 285 L165 205 L310 250 L490 185 L680 255 L890 198 L1040 245 L1160 212 V310 H0 Z" fill="#173063" opacity="0.78"/>
      <path d="M0 298 L240 242 L430 276 L620 228 L830 278 L1020 248 L1160 272 V310 H0 Z" fill="#0F224A" opacity="0.88"/>
      <!-- Sun disc -->
      <circle cx="650" cy="240" r="46" fill="#FFE6A8"/>
      <!-- Sea -->
      <rect y="302" width="1160" height="158" fill="url(#sea)"/>
      <!-- Water shimmer lines -->
      <g fill="#FFD394" opacity="0.75">
        <rect x="590" y="316" width="120" height="3" rx="1.5"/>
        <rect x="610" y="328" width="90" height="3" rx="1.5" opacity="0.8"/>
        <rect x="575" y="342" width="150" height="2.5" rx="1.25" opacity="0.6"/>
        <rect x="615" y="358" width="80" height="2.5" rx="1.25" opacity="0.45"/>
        <rect x="595" y="376" width="110" height="2" rx="1" opacity="0.35"/>
      </g>
      <!-- Modern Glass Pavilion (sharp architectural lines to showcase crisp detail) -->
      <g transform="translate(210,148)">
        <rect x="0" y="128" width="420" height="14" rx="2" fill="#0D1930"/>
        <rect x="24" y="18" width="372" height="110" fill="url(#glass)" stroke="#C8EEFF" stroke-width="2"/>
        <rect x="10" y="10" width="400" height="12" rx="3" fill="#EBF6FF"/>
        <line x1="117" y1="22" x2="117" y2="128" stroke="#D9F2FF" stroke-width="2"/>
        <line x1="210" y1="22" x2="210" y2="128" stroke="#D9F2FF" stroke-width="2"/>
        <line x1="303" y1="22" x2="303" y2="128" stroke="#D9F2FF" stroke-width="2"/>
        <!-- Warm interior glow -->
        <rect x="128" y="48" width="72" height="78" fill="#FFB86B" opacity="0.36"/>
        <circle cx="164" cy="40" r="6" fill="#FFF3C4"/>
        <circle cx="256" cy="40" r="6" fill="#FFF3C4"/>
      </g>
      <!-- Foreground crisp geometric coastal deck -->
      <path d="M0 390 L1160 356 V460 H0 Z" fill="#0B1426"/>
      <line x1="0" y1="390" x2="1160" y2="356" stroke="#38A8FF" stroke-opacity="0.45" stroke-width="2"/>
      <!-- Fine detail chart overlay badge inside artwork -->
      <g transform="translate(820,115)">
        <rect width="230" height="118" rx="14" fill="rgba(12,18,32,0.72)" stroke="rgba(255,255,255,0.28)"/>
        <rect x="18" y="20" width="84" height="8" rx="4" fill="#70BDFF"/>
        <rect x="18" y="38" width="142" height="6" rx="3" fill="rgba(255,255,255,0.45)"/>
        <path d="M18 96 L58 72 L96 84 L138 56 L176 64 L212 36" stroke="#42DF89" stroke-width="3" fill="none" stroke-linecap="round"/>
        <circle cx="212" cy="36" r="4.5" fill="#42DF89"/>
      </g>
    </svg>"""


def render_slide_4(t: dict, icon_uri: str, lang: str) -> str:
    s = t["s4"]
    engines_html = "".join(
        f'<div class="cobalt-pill" style="font-size:13px;padding:6px 13px;">{e}</div>'
        for e in s["engines"]
    )
    body = f"""
    <div class="canvas theme-arctic">
      {chevron_watermark_svg(0.06, "#0058CC")}
      <div class="stage" style="padding:44px 64px;display:flex;flex-direction:column;">
        <!-- Centered Header -->
        <div style="text-align:center;max-width:960px;margin:0 auto 24px auto;">
          <div class="kicker kicker-on-light">{s["kicker"]}</div>
          <h1 class="top-title" style="font-size:56px;">{s["headline"]}</h1>
          <p class="hero-sub sub-on-light" style="font-size:21px;">{s["subtitle"]}</p>
        </div>

        <!-- OutputComparisonView Window -->
        <div class="glass-window" style="flex:1;padding:22px 26px;display:flex;flex-direction:column;">
          <!-- Window Header -->
          <div style="display:flex;align-items:center;gap:14px;margin-bottom:16px;">
            <img src="{icon_uri}" width="34" height="34" style="border-radius:8px;" alt="app" />
            <div style="flex:1;">
              <div style="display:flex;align-items:center;gap:10px;">
                <span style="font-size:18px;font-weight:800;">{s["win_title"]}</span>
                <span class="cobalt-pill" style="font-size:13px;padding:4px 11px;">✦ {s["win_badge"]}</span>
              </div>
              <div style="font-size:13px;color:rgba(255,255,255,0.60);margin-top:2px;">{s["win_file"]}</div>
            </div>
            <!-- Segmented Control -->
            <div style="display:flex;padding:4px;border-radius:10px;background:rgba(255,255,255,0.08);border:1px solid rgba(255,255,255,0.12);width:260px;">
              <div style="flex:1;text-align:center;padding:6px 10px;border-radius:7px;background:rgba(255,255,255,0.18);font-size:13.5px;font-weight:700;color:#FFF;">{s["seg_split"]}</div>
              <div style="flex:1;text-align:center;padding:6px 10px;font-size:13.5px;font-weight:600;color:rgba(255,255,255,0.65);">{s["seg_side"]}</div>
            </div>
            <div class="cobalt-btn" style="padding:8px 18px;font-size:14px;">{s["btn_done"]}</div>
          </div>

          <!-- Split-screen Comparison Stage -->
          <div style="position:relative;flex:1;border-radius:16px;overflow:hidden;border:1px solid rgba(255,255,255,0.16);background:#0A1224;">
            {comparison_artwork_svg()}

            <!-- Split Divider at 52% -->
            <div style="position:absolute;top:0;bottom:0;left:52%;width:3px;background:#FFFFFF;box-shadow:0 0 18px rgba(0,150,255,0.85);"></div>
            <div style="position:absolute;top:50%;left:52%;transform:translate(-50%,-50%);width:48px;height:48px;border-radius:50%;background:rgba(16,22,34,0.88);border:2px solid #FFFFFF;display:flex;align-items:center;justify-content:center;font-size:18px;font-weight:800;color:#FFFFFF;box-shadow:0 8px 24px rgba(0,0,0,0.45);">
              ‹ ›
            </div>

            <!-- Top-left Original Pill -->
            <div style="position:absolute;top:18px;left:18px;background:rgba(14,18,26,0.82);backdrop-filter:blur(12px);border:1px solid rgba(255,255,255,0.20);border-radius:12px;padding:10px 16px;">
              <div style="font-size:16px;font-weight:800;color:#FFFFFF;">{s["tag_before_t"]}</div>
              <div style="font-size:13px;color:rgba(255,255,255,0.70);margin-top:2px;">{s["tag_before_s"]}</div>
            </div>

            <!-- Top-right Compressed Pill -->
            <div style="position:absolute;top:18px;right:18px;background:rgba(14,18,26,0.84);backdrop-filter:blur(12px);border:1px solid rgba(46,199,115,0.50);border-radius:12px;padding:10px 16px;text-align:right;">
              <div style="font-size:16px;font-weight:800;color:#42DF89;">{s["tag_after_t"]}</div>
              <div style="font-size:13px;color:rgba(255,255,255,0.78);margin-top:2px;">{s["tag_after_s"]}</div>
            </div>
          </div>

          <!-- Footer Hint & Engine Chips -->
          <div style="display:flex;align-items:center;justify-content:space-between;margin-top:16px;">
            <div style="font-size:14px;color:rgba(255,255,255,0.68);font-weight:500;">{s["hint"]}</div>
            <div style="display:flex;gap:8px;">{engines_html}</div>
          </div>
        </div>
      </div>
    </div>"""
    return wrap_doc(body, lang)


def render_slide_5(t: dict, icon_uri: str, lang: str) -> str:
    s = t["s5"]
    bullets_html = ""
    for b in s["bullets"]:
        bullets_html += f"""
        <div style="background:rgba(255,255,255,0.12);border:1px solid rgba(255,255,255,0.22);border-radius:14px;padding:14px 18px;">
          <div style="font-size:18px;font-weight:800;color:#FFF;">✦ {b["t"]}</div>
          <div style="font-size:15px;color:rgba(255,255,255,0.84);margin-top:4px;">{b["d"]}</div>
        </div>"""

    tabs_html = ""
    for i, tb in enumerate(s["tabs"]):
        if i == 1:
            tabs_html += f'<div style="flex:1;text-align:center;padding:10px 8px;border-radius:9px;background:rgba(255,255,255,0.18);border:1px solid rgba(255,255,255,0.24);font-size:14px;font-weight:800;color:#FFF;">{tb}</div>'
        else:
            tabs_html += f'<div style="flex:1;text-align:center;padding:10px 8px;font-size:14px;font-weight:600;color:rgba(255,255,255,0.65);">{tb}</div>'

    filmstrip_blocks = "".join(
        f'<div style="flex:1;height:44px;border-radius:6px;background:linear-gradient(135deg, rgba(0,160,255,{0.28 + (i%3)*0.14}), rgba(46,199,115,{0.20 + (i%2)*0.15}));border:1px solid rgba(255,255,255,0.12);"></div>'
        for i in range(10)
    )

    body = f"""
    <div class="canvas theme-azure">
      {chevron_watermark_svg(0.08, "#FFFFFF")}
      <div class="stage" style="display:flex;align-items:center;gap:52px;">
        <!-- Left Copy -->
        <div style="width:520px;flex-shrink:0;">
          <div class="kicker kicker-on-dark">{s["kicker"]}</div>
          <h1 class="hero-title" style="font-size:60px;">{s["headline"]}</h1>
          <p class="hero-sub sub-on-dark" style="font-size:21px;">{s["subtitle"]}</p>
          <div style="display:flex;flex-direction:column;gap:12px;margin-top:26px;">
            {bullets_html}
          </div>
        </div>

        <!-- Right VideoQuickEditView Window -->
        <div style="flex:1;">
          <div class="glass-window" style="padding:24px;">
            <!-- Header -->
            <div style="display:flex;align-items:center;gap:14px;margin-bottom:18px;">
              <div style="width:42px;height:42px;border-radius:11px;background:linear-gradient(135deg,#1E90FF,#0058DD);display:flex;align-items:center;justify-content:center;box-shadow:0 6px 14px rgba(0,88,221,0.4);">{sf_svg("scissors", "#FFFFFF", 20)}</div>
              <div style="flex:1;">
                <div style="font-size:18px;font-weight:800;">{s["win_title"]}</div>
                <div style="font-size:13px;color:rgba(255,255,255,0.65);margin-top:2px;">{s["win_sub"]}</div>
              </div>
              <img src="{icon_uri}" width="30" height="30" style="border-radius:7px;" alt="app" />
            </div>

            <!-- Video Preview Stage -->
            <div style="position:relative;height:230px;border-radius:14px;overflow:hidden;border:1px solid rgba(255,255,255,0.14);background:linear-gradient(145deg,#111A2E,#1B2C4D);margin-bottom:12px;display:flex;align-items:center;justify-content:center;">
              <!-- Stylized UI interaction mockup inside player -->
              <svg width="560" height="210" viewBox="0 0 560 210" fill="none" xmlns="http://www.w3.org/2000/svg">
                <rect x="44" y="18" width="472" height="174" rx="16" fill="rgba(255,255,255,0.07)" stroke="rgba(255,255,255,0.18)"/>
                <circle cx="72" cy="40" r="5" fill="#FF5F57"/><circle cx="90" cy="40" r="5" fill="#FEBC2E"/><circle cx="108" cy="40" r="5" fill="#28C840"/>
                <rect x="70" y="64" width="180" height="96" rx="12" fill="rgba(0,148,255,0.22)" stroke="#38A8FF"/>
                <circle cx="160" cy="112" r="24" fill="#0094FF"/>
                <path d="M153 101L173 112L153 123Z" fill="#FFF"/>
                <rect x="272" y="68" width="214" height="18" rx="9" fill="rgba(255,255,255,0.18)"/>
                <rect x="272" y="98" width="160" height="12" rx="6" fill="rgba(255,255,255,0.12)"/>
                <rect x="272" y="126" width="128" height="30" rx="8" fill="#2EC773"/>
              </svg>
              <div style="position:absolute;bottom:12px;left:16px;right:16px;height:6px;border-radius:999px;background:rgba(255,255,255,0.18);">
                <div style="width:46%;height:100%;border-radius:999px;background:#4DA6FF;"></div>
              </div>
            </div>

            <!-- File strip -->
            <div class="sub-card" style="padding:10px 14px;display:flex;justify-content:space-between;align-items:center;margin-bottom:14px;">
              <div style="display:flex;align-items:center;gap:8px;font-size:14px;font-weight:700;">{sf_svg("film", "#4DA6FF", 16)}<span>{s["clip_file"]}</span></div>
              <span style="font-size:13px;color:rgba(255,255,255,0.65);font-weight:600;">{s["clip_dur"]}</span>
            </div>

            <!-- Trim Timeline Card -->
            <div class="sub-card" style="padding:14px 16px;margin-bottom:14px;">
              <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:10px;">
                <span style="font-size:14px;font-weight:700;">{s["trim_title"]}</span>
                <span style="font-size:13px;color:#70BDFF;font-weight:700;">{s["trim_val"]}</span>
              </div>
              <div style="position:relative;display:flex;gap:4px;">
                {filmstrip_blocks}
                <div style="position:absolute;top:-3px;bottom:-3px;left:18%;width:46%;border:3px solid #29A3FF;border-radius:8px;box-shadow:0 0 0 1px rgba(255,255,255,0.35), 0 0 16px rgba(41,163,255,0.45);background:rgba(41,163,255,0.10);">
                  <div style="position:absolute;left:-6px;top:50%;transform:translateY(-50%);width:10px;height:24px;border-radius:4px;background:#FFFFFF;box-shadow:0 2px 6px rgba(0,0,0,0.4);"></div>
                  <div style="position:absolute;right:-6px;top:50%;transform:translateY(-50%);width:10px;height:24px;border-radius:4px;background:#FFFFFF;box-shadow:0 2px 6px rgba(0,0,0,0.4);"></div>
                </div>
              </div>
            </div>

            <!-- 3-Tab Action Bar -->
            <div style="display:flex;gap:4px;padding:4px;background:rgba(255,255,255,0.06);border:1px solid rgba(255,255,255,0.11);border-radius:12px;margin-bottom:12px;">
              {tabs_html}
            </div>

            <!-- Params + Result Banner -->
            <div style="display:flex;align-items:center;gap:10px;margin-bottom:12px;">
              <div class="soft-btn" style="padding:7px 14px;font-size:13px;">{s["param_fps"]}</div>
              <div class="soft-btn" style="padding:7px 14px;font-size:13px;">{s["param_size"]}</div>
            </div>
            <div class="emerald-pill" style="width:100%;justify-content:center;padding:11px 16px;border-radius:12px;font-size:14.5px;">
              ✓ {s["export_ok"]}
            </div>
          </div>
        </div>
      </div>
    </div>"""
    return wrap_doc(body, lang)


def render_slide_6(t: dict, icon_uri: str, lang: str) -> str:
    s = t["s6"]
    folders_html = ""
    for f in s["folders"]:
        folders_html += f"""
        <div class="sub-card" style="padding:18px 18px;display:flex;align-items:center;gap:14px;">
          <div style="width:46px;height:46px;border-radius:12px;background:rgba(0,132,255,0.20);border:1px solid rgba(72,168,255,0.40);display:flex;align-items:center;justify-content:center;flex-shrink:0;">{sf_svg("folder", "#70BDFF", 22)}</div>
          <div style="flex:1;min-width:0;">
            <div style="display:flex;align-items:center;gap:10px;">
              <span style="font-size:17px;font-weight:800;color:#FFF;">{f["name"]}</span>
              <span class="emerald-pill" style="font-size:12px;padding:3px 9px;">● {f["status"]}</span>
            </div>
            <div style="font-size:13.5px;color:rgba(255,255,255,0.68);margin-top:4px;">{f["rule"]}</div>
          </div>
          <div style="font-size:13px;font-weight:700;color:#70BDFF;white-space:nowrap;">{f["stat"]}</div>
        </div>"""

    footer_chips = "".join(
        f'<div class="cobalt-pill" style="font-size:13px;padding:7px 13px;">✓ {fc}</div>'
        for fc in s["left_footer"]
    )

    rules_html = ""
    for i, r in enumerate(s["rules"]):
        val_style = "color:#42DF89;font-weight:800;" if i in (0, 2) else "color:#F2F6FC;font-weight:700;"
        rules_html += f"""
        <div class="sub-card" style="padding:14px 16px;display:flex;align-items:center;justify-content:space-between;gap:16px;">
          <span style="font-size:14.5px;color:rgba(255,255,255,0.68);font-weight:600;">{r["k"]}</span>
          <span style="font-size:14.5px;{val_style}">{r["v"]}</span>
        </div>"""

    body = f"""
    <div class="canvas theme-slate">
      {chevron_watermark_svg(0.065, "#0058CC")}
      <div class="stage" style="padding:46px 64px;display:flex;flex-direction:column;">
        <!-- Top Header -->
        <div style="text-align:center;max-width:980px;margin:0 auto 28px auto;">
          <div class="kicker kicker-on-light">{s["kicker"]}</div>
          <h1 class="top-title" style="font-size:56px;">{s["headline"]}</h1>
          <p class="hero-sub sub-on-light" style="font-size:21px;">{s["subtitle"]}</p>
        </div>

        <!-- Two Side-by-Side Glass Panels -->
        <div style="display:flex;gap:28px;flex:1;min-height:0;">
          <!-- Left: Watched Folders -->
          <div class="glass-window" style="flex:1;padding:26px;display:flex;flex-direction:column;justify-content:space-between;">
            <div style="display:flex;align-items:center;justify-content:space-between;">
              <div style="display:flex;align-items:center;gap:10px;">
                <img src="{icon_uri}" width="32" height="32" style="border-radius:8px;" alt="app" />
                <span style="font-size:18px;font-weight:800;">{s["left_title"]}</span>
              </div>
              <span class="emerald-pill" style="font-size:13px;">{s["left_badge"]}</span>
            </div>
            <!-- Live Queue Summary Banner -->
            <div style="background:rgba(10,132,255,0.12);border:1px solid rgba(10,132,255,0.30);border-radius:13px;padding:13px 16px;display:flex;align-items:center;justify-content:space-between;">
              <div style="display:flex;align-items:center;gap:10px;">
                <span style="width:9px;height:9px;border-radius:50%;background:#4DA6FF;box-shadow:0 0 8px #4DA6FF;"></span>
                <span style="font-size:14.5px;font-weight:700;color:#EAF2FF;">{s["queue_banner_l"]}</span>
              </div>
              <span style="font-size:13.5px;font-weight:800;color:#42DF89;">{s["queue_banner_r"]}</span>
            </div>
            <div style="display:flex;flex-direction:column;gap:11px;">
              {folders_html}
            </div>
            <div style="display:flex;flex-wrap:wrap;gap:8px;">
              {footer_chips}
            </div>
          </div>

          <!-- Right: 20 Automation Recipes Editor -->
          <div class="glass-window" style="flex:1;padding:26px;display:flex;flex-direction:column;justify-content:space-between;">
            <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:14px;">
              <span style="font-size:18px;font-weight:800;">{s["right_title"]}</span>
              <span class="cobalt-pill" style="font-size:13px;">✦ {s["right_badge"]}</span>
            </div>
            <div style="display:flex;flex-direction:column;gap:10px;flex:1;justify-content:space-between;">
              {rules_html}
            </div>
          </div>
        </div>
      </div>
    </div>"""
    return wrap_doc(body, lang)


def render_slide_7(t: dict, icon_uri: str, lang: str) -> str:
    s = t["s7"]
    pillars_html = ""
    for p in s["pillars"]:
        pillars_html += f"""
        <div style="background:rgba(255,255,255,0.10);border:1px solid rgba(255,255,255,0.18);border-radius:14px;padding:14px 18px;">
          <div style="font-size:17px;font-weight:800;color:#FFFFFF;">✓ {p["t"]}</div>
          <div style="font-size:14.5px;color:rgba(255,255,255,0.82);margin-top:4px;">{p["d"]}</div>
        </div>"""

    stats_html = ""
    for st in s["card_stats"]:
        stats_html += f"""
        <div style="flex:1;background:rgba(255,255,255,0.08);border:1px solid rgba(255,255,255,0.14);border-radius:14px;padding:16px 14px;">
          <div style="font-size:13px;color:rgba(255,255,255,0.68);font-weight:600;">{st["k"]}</div>
          <div style="font-size:24px;font-weight:800;color:#FFFFFF;margin-top:6px;">{st["v"]}</div>
        </div>"""

    body = f"""
    <div class="canvas theme-horizon">
      {chevron_watermark_svg(0.08, "#FFFFFF")}
      <div class="stage" style="display:flex;align-items:center;gap:54px;">
        <!-- Left Privacy & Pro Pillars -->
        <div style="width:580px;flex-shrink:0;">
          <div style="display:flex;align-items:center;gap:14px;margin-bottom:18px;">
            <img src="{icon_uri}" class="app-icon-img" width="64" height="64" alt="icon" />
            <div class="kicker kicker-on-dark">{s["kicker"]}</div>
          </div>
          <h1 class="hero-title" style="font-size:58px;">{s["headline"]}</h1>
          <p class="hero-sub sub-on-dark" style="font-size:20px;">{s["subtitle"]}</p>
          <div style="display:flex;flex-direction:column;gap:10px;margin-top:24px;">
            {pillars_html}
          </div>
        </div>

        <!-- Right Upgraded SavingsCardGraphic -->
        <div style="flex:1;display:flex;justify-content:center;align-items:center;position:relative;">
          <div style="position:absolute;width:540px;height:400px;background:radial-gradient(circle, rgba(46,199,115,0.28) 0%, rgba(0,180,255,0.25) 45%, transparent 72%);filter:blur(26px);"></div>

          <div style="position:relative;width:620px;border-radius:26px;padding:34px;background:radial-gradient(circle at 18% 12%, rgba(0,115,255,0.34), transparent 55%), radial-gradient(circle at 86% 88%, rgba(46,199,115,0.20), transparent 52%), #0B1120;border:1px solid rgba(255,255,255,0.22);box-shadow:inset 0 1px 0 rgba(255,255,255,0.28), 0 36px 74px rgba(2,10,30,0.52);color:#FFFFFF;">
            <!-- Top Row -->
            <div style="display:flex;align-items:center;justify-content:space-between;margin-bottom:28px;">
              <div style="display:flex;align-items:center;gap:14px;">
                <img src="{icon_uri}" width="46" height="46" style="border-radius:11px;box-shadow:0 6px 16px rgba(0,0,0,0.35);" alt="app" />
                <span style="font-size:22px;font-weight:800;">{s["card_app"]}</span>
              </div>
              <div class="cobalt-pill" style="font-size:14.5px;padding:7px 15px;">✦ {s["card_badge"]}</div>
            </div>

            <!-- Hero Metric -->
            <div style="font-size:17px;color:rgba(255,255,255,0.72);font-weight:600;">{s["card_label"]}</div>
            <div style="font-size:74px;font-weight:900;letter-spacing:-0.03em;margin:4px 0 28px 0;background:linear-gradient(135deg,#FFFFFF 25%,#8AE2FF 100%);-webkit-background-clip:text;-webkit-text-fill-color:transparent;">{s["card_hero"]}</div>

            <!-- 3 Stat Tiles -->
            <div style="display:flex;gap:14px;margin-bottom:28px;">
              {stats_html}
            </div>

            <!-- Compliant Footer (NO macOS / Mac word) -->
            <div style="display:flex;align-items:center;justify-content:space-between;padding-top:18px;border-top:1px solid rgba(255,255,255,0.12);font-size:13.5px;color:rgba(255,255,255,0.72);font-weight:600;">
              <span style="display:inline-flex;align-items:center;gap:7px;">{sf_svg("lock", "#42DF89", 15)}<span>{s["card_foot_l"]}</span></span>
              <span style="color:#70BDFF;">{s["card_foot_r"]}</span>
            </div>
          </div>
        </div>
      </div>
    </div>"""
    return wrap_doc(body, lang)


def paywall_window_html(icon_uri: str, standalone: bool) -> str:
    # Faithful to DropSqueeze/Views/PaywallView.swift + en.lproj/Localizable.strings + AppStoreConnect_Config.md
    window_markup = f"""
    <div style="width:460px;background:#1A1C22;border-radius:16px;border:1px solid rgba(255,255,255,0.16);box-shadow:0 36px 80px rgba(0,0,0,0.58), inset 0 1px 0 rgba(255,255,255,0.18);overflow:hidden;color:#F5F7FA;">
      <!-- Native Window Title Bar -->
      <div style="height:36px;background:#22252D;border-bottom:1px solid rgba(255,255,255,0.08);display:flex;align-items:center;padding:0 14px;position:relative;">
        <div style="display:flex;gap:8px;">
          <span style="width:12px;height:12px;border-radius:50%;background:#FF5F57;display:inline-block;"></span>
          <span style="width:12px;height:12px;border-radius:50%;background:#FEBC2E;display:inline-block;"></span>
          <span style="width:12px;height:12px;border-radius:50%;background:#28C840;display:inline-block;"></span>
        </div>
        <div style="position:absolute;left:50%;transform:translateX(-50%);font-size:13px;font-weight:600;color:rgba(255,255,255,0.86);">DropSqueeze Pro</div>
      </div>

      <!-- Paywall Body (22px padding matching PaywallView.swift) -->
      <div style="padding:22px;display:flex;flex-direction:column;align-items:center;gap:14px;">
        <!-- Hero Brand Badge -->
        <div style="position:relative;width:64px;height:64px;display:flex;align-items:center;justify-content:center;">
          <div style="position:absolute;inset:0;border-radius:50%;background:rgba(10,132,255,0.28);filter:blur(8px);"></div>
          <div style="position:relative;width:50px;height:50px;border-radius:50%;background:linear-gradient(135deg,#0A84FF,#0055D4);border:1px solid rgba(255,255,255,0.32);box-shadow:0 6px 14px rgba(10,132,255,0.42);display:flex;align-items:center;justify-content:center;">
            <svg width="24" height="24" viewBox="0 0 24 24" fill="none"><path d="M12 2L14.3 9.1L21.5 11.5L14.3 13.9L12 21L9.7 13.9L2.5 11.5L9.7 9.1L12 2Z" fill="white"/></svg>
          </div>
        </div>

        <!-- Headline & Subtitle -->
        <div style="text-align:center;">
          <div style="font-size:20px;font-weight:800;letter-spacing:-0.01em;color:#FFFFFF;">Unlock DropSqueeze Pro</div>
          <div style="font-size:12px;line-height:1.45;color:rgba(255,255,255,0.62);margin-top:5px;padding:0 12px;">
            Unlimited silent compression, platform presets, on-device OCR &amp; multi-folder watching.
          </div>
        </div>

        <!-- Weekly Savings Banner -->
        <div style="width:100%;display:flex;align-items:center;justify-content:space-between;padding:10px 13px;border-radius:10px;background:rgba(10,132,255,0.12);border:1px solid rgba(10,132,255,0.30);">
          <div style="display:flex;align-items:center;gap:8px;font-size:11.5px;font-weight:600;color:#EAEFF8;">
            {sf_svg("compress", "#2E9BFF", 14)}
            <span>Saved for you this week</span>
          </div>
          <span style="font-size:14px;font-weight:800;color:#2E9BFF;">2.84 GB</span>
        </div>

        <!-- 4 Feature Highlight Pills -->
        <div style="width:100%;display:grid;grid-template-columns:repeat(4,1fr);gap:7px;">
          <div style="background:rgba(255,255,255,0.06);border:1px solid rgba(255,255,255,0.11);border-radius:8px;padding:8px 4px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:4px;text-align:center;">
            <div style="font-size:14px;line-height:14px;color:#2E9BFF;font-weight:800;">∞</div>
            <div style="font-size:9.5px;color:rgba(255,255,255,0.68);line-height:1.25;">Unlimited Silent</div>
          </div>
          <div style="background:rgba(255,255,255,0.06);border:1px solid rgba(255,255,255,0.11);border-radius:8px;padding:8px 4px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:4px;text-align:center;">
            {sf_svg("mute", "#2E9BFF", 14)}
            <div style="font-size:9.5px;color:rgba(255,255,255,0.68);line-height:1.25;">Mute Screencast</div>
          </div>
          <div style="background:rgba(255,255,255,0.06);border:1px solid rgba(255,255,255,0.11);border-radius:8px;padding:8px 4px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:4px;text-align:center;">
            {sf_svg("ocr", "#2E9BFF", 14)}
            <div style="font-size:9.5px;color:rgba(255,255,255,0.68);line-height:1.25;">On-Device OCR</div>
          </div>
          <div style="background:rgba(255,255,255,0.06);border:1px solid rgba(255,255,255,0.11);border-radius:8px;padding:8px 4px;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:4px;text-align:center;">
            {sf_svg("folder", "#2E9BFF", 14)}
            <div style="font-size:9.5px;color:rgba(255,255,255,0.68);line-height:1.25;">Multi-Folder Watch</div>
          </div>
        </div>

        <!-- Loaded Product Options (NO loading spinner, NO Debug button) -->
        <div style="width:100%;display:flex;flex-direction:column;gap:9px;">
          <!-- Lifetime Card -->
          <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;padding:11px 13px;border-radius:10px;background:rgba(10,132,255,0.10);border:1.5px solid rgba(10,132,255,0.62);">
            <div style="text-align:left;">
              <div style="display:flex;align-items:center;gap:7px;">
                <span style="font-size:12.5px;font-weight:800;color:#FFFFFF;">Pro lifetime purchase</span>
                <span style="font-size:10px;font-weight:700;color:#3BA4FF;background:rgba(10,132,255,0.20);border:1px solid rgba(10,132,255,0.38);padding:2px 7px;border-radius:999px;">Lifetime</span>
              </div>
              <div style="font-size:10.5px;color:rgba(255,255,255,0.64);margin-top:3px;">Buy once and enjoy all Pro features for life.</div>
              <div style="font-size:10px;color:rgba(255,255,255,0.58);font-weight:600;margin-top:2px;">One-time purchase, lifetime access</div>
            </div>
            <div style="font-size:16px;font-weight:800;color:#2E9BFF;white-space:nowrap;">$16.99</div>
          </div>

          <!-- Annual Card -->
          <div style="display:flex;align-items:center;justify-content:space-between;gap:10px;padding:11px 13px;border-radius:10px;background:rgba(255,255,255,0.065);border:1px solid rgba(255,255,255,0.12);">
            <div style="text-align:left;">
              <div style="font-size:12.5px;font-weight:800;color:#FFFFFF;">Pro annual subscription</div>
              <div style="font-size:10.5px;color:rgba(255,255,255,0.64);margin-top:3px;">Enjoy all Pro features while subscribed.</div>
              <div style="font-size:10px;color:rgba(255,255,255,0.58);font-weight:600;margin-top:2px;">Renews yearly</div>
            </div>
            <div style="font-size:16px;font-weight:800;color:#FFFFFF;white-space:nowrap;">$9.99</div>
          </div>
        </div>

        <!-- Restore & Auto-Renewal Disclosure & Legal Links -->
        <div style="font-size:11.5px;font-weight:600;color:rgba(255,255,255,0.68);margin-top:2px;">Restore Purchases</div>
        <div style="font-size:9.8px;line-height:1.4;color:rgba(255,255,255,0.54);text-align:center;padding:0 6px;">
          Subscriptions renew automatically at the interval shown in the App Store. Cancel anytime in Apple ID subscription settings.
        </div>
        <div style="display:flex;align-items:center;gap:12px;font-size:10.5px;color:#2E9BFF;font-weight:600;">
          <span>Terms of Use (EULA)</span>
          <span style="color:rgba(255,255,255,0.30);">·</span>
          <span>Privacy Policy</span>
        </div>
      </div>
    </div>
    """

    if standalone:
        return f"""<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><style>
{BASE_CSS}
html, body {{ width: 520px; height: 700px; background: #0E131E; display:flex; align-items:center; justify-content:center; }}
</style></head>
<body>{window_markup}</body>
</html>"""

    # Full 16:10 review screenshot stage (1440x900 @2x = 2880x1800)
    return f"""<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><style>{BASE_CSS}</style></head>
<body>
  <div class="canvas" style="background:radial-gradient(circle at 25% 20%, rgba(0,132,255,0.22), transparent 45%), linear-gradient(145deg, #090F1D 0%, #0E1A33 52%, #11244A 100%);align-items:center;justify-content:center;flex-direction:row;gap:76px;padding:64px 96px;">
    <div style="max-width:460px;color:#FFFFFF;">
      <div style="display:flex;align-items:center;gap:14px;margin-bottom:22px;">
        <img src="{icon_uri}" class="app-icon-img" width="68" height="68" alt="DropSqueeze" />
        <div>
          <div style="font-size:24px;font-weight:800;">DropSqueeze</div>
          <div style="font-size:14px;color:rgba(255,255,255,0.68);font-weight:600;">In-App Purchase &amp; Subscription Review</div>
        </div>
      </div>
      <div style="font-size:44px;font-weight:800;line-height:1.12;letter-spacing:-0.02em;margin-bottom:16px;">Upgrade to DropSqueeze Pro</div>
      <div style="font-size:18px;line-height:1.5;color:rgba(255,255,255,0.78);margin-bottom:24px;">
        Clean StoreKit 2 paywall presenting both the Pro lifetime purchase ($16.99) and Pro annual subscription ($9.99) with auto-renewal terms and legal links.
      </div>
      <div style="display:flex;flex-direction:column;gap:10px;">
        <div style="padding:12px 16px;border-radius:12px;background:rgba(255,255,255,0.08);border:1px solid rgba(255,255,255,0.14);font-size:14px;">
          <strong style="color:#4DA6FF;">com.muzi.dropsqueeze.pro.lifetime</strong> · Non-Consumable ($16.99)
        </div>
        <div style="padding:12px 16px;border-radius:12px;background:rgba(255,255,255,0.08);border:1px solid rgba(255,255,255,0.14);font-size:14px;">
          <strong style="color:#4DA6FF;">com.muzi.dropsqueeze.pro.annual</strong> · 1-Year Auto-Renewable ($9.99)
        </div>
      </div>
    </div>
    <div style="transform:scale(1.18);transform-origin:center;">
      {window_markup}
    </div>
  </div>
</body>
</html>"""


def render_with_chrome(html_content: str, output_png: Path, width: int, height: int) -> None:
    output_png.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile("w", suffix=".html", delete=False, encoding="utf-8") as tmp:
        tmp.write(html_content)
        tmp_path = Path(tmp.name)
    profile_dir = Path(tempfile.mkdtemp(prefix="ds_chrome_"))
    try:
        cmd = [
            CHROME_BIN,
            "--headless=new",
            "--disable-gpu",
            "--hide-scrollbars",
            "--no-first-run",
            "--no-default-browser-check",
            f"--user-data-dir={profile_dir}",
            "--force-device-scale-factor=2",
            f"--window-size={width},{height}",
            f"--screenshot={output_png}",
            tmp_path.as_uri(),
        ]
        res = subprocess.run(cmd, capture_output=True, text=True, check=False)
        if res.returncode != 0 or not output_png.exists():
            raise RuntimeError(
                f"Chrome failed ({res.returncode}) for {output_png}:\n{res.stderr}"
            )
    finally:
        tmp_path.unlink(missing_ok=True)
        shutil.rmtree(profile_dir, ignore_errors=True)


def build_language_slides(lang: str, icon_uri: str) -> List[Tuple[Path, str]]:
    if lang not in LOCALES:
        raise ValueError(f"Unsupported language '{lang}'. Available: {', '.join(LOCALES.keys())}")
    t = LOCALES[lang]
    slides: List[Tuple[str, str]] = [
        ("01_hero_dropzone.png", render_slide_1(t, icon_uri, lang)),
        ("02_clipboard_ocr.png", render_slide_2(t, icon_uri, lang)),
        ("03_video_target_mb.png", render_slide_3(t, icon_uri, lang)),
        ("04_visual_comparison.png", render_slide_4(t, icon_uri, lang)),
        ("05_video_quick_edit.png", render_slide_5(t, icon_uri, lang)),
        ("06_automation_batch.png", render_slide_6(t, icon_uri, lang)),
        ("07_privacy_savings.png", render_slide_7(t, icon_uri, lang)),
    ]

    all_violations: List[str] = []
    for name, doc in slides:
        all_violations.extend(lint_marketing_text(lang, name, doc))
    if all_violations:
        for v in all_violations:
            print(f"COMPLIANCE ERROR: {v}", file=sys.stderr)
        raise SystemExit(2)

    out_dir = ROOT_DIR / "AppStore/Marketing/screenshots" / lang
    return [(out_dir / name, doc) for name, doc in slides]


def compress_pngs_lossless(paths: List[Path]) -> Tuple[int, int]:
    if not Path(OXIPNG_BIN).exists():
        raise FileNotFoundError(f"oxipng not found at {OXIPNG_BIN}")
    before_bytes = sum(p.stat().st_size for p in paths)
    cmd = [OXIPNG_BIN, "-o", "4", "--strip", "safe", "--threads", "8", "--quiet"] + [str(p) for p in paths]
    res = subprocess.run(cmd, capture_output=True, text=True, check=False)
    if res.returncode != 0:
        raise RuntimeError(f"oxipng failed ({res.returncode}):\n{res.stderr}")
    after_bytes = sum(p.stat().st_size for p in paths)
    return before_bytes, after_bytes


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate DropSqueeze App Store marketing screenshots.")
    parser.add_argument("--lang", default="zh-Hans", help="Language code to render (default: zh-Hans)")
    parser.add_argument("--all", action="store_true", help="Render all 10 languages")
    parser.add_argument("--paywall", action="store_true", help="Also generate English paywall review screenshots")
    parser.add_argument("--compress", action="store_true", help="Losslessly compress output PNGs with oxipng")
    parser.add_argument("--workers", type=int, default=4, help="Parallel Chrome workers (default: 4)")
    args = parser.parse_args()

    icon_uri = load_icon_data_uri()
    target_langs = list(LOCALES.keys()) if args.all else [args.lang]

    jobs: List[Tuple[Path, str, int, int]] = []
    for lang in target_langs:
        for out_path, doc in build_language_slides(lang, icon_uri):
            jobs.append((out_path, doc, 1440, 900))

    if args.paywall:
        review_dir = ROOT_DIR / "AppStore/Marketing/review"
        jobs.append((review_dir / "en_paywall_review.png", paywall_window_html(icon_uri, standalone=False), 1440, 900))
        jobs.append((review_dir / "en_paywall_window.png", paywall_window_html(icon_uri, standalone=True), 520, 700))

    if args.workers > 1:
        with concurrent.futures.ThreadPoolExecutor(max_workers=args.workers) as pool:
            futures = [pool.submit(render_with_chrome, doc, path, w, h) for path, doc, w, h in jobs]
            for fut in concurrent.futures.as_completed(futures):
                fut.result()
    else:
        for path, doc, w, h in jobs:
            render_with_chrome(doc, path, w, h)

    generated = [path for path, _, _, _ in jobs]
    print(f"Successfully generated {len(generated)} images across {len(target_langs)} locale(s) (0 compliance violations).")

    if args.compress:
        before_b, after_b = compress_pngs_lossless(generated)
        saved_b = before_b - after_b
        pct = (saved_b / before_b * 100.0) if before_b else 0.0
        print(
            f"Lossless PNG compression (oxipng -o 4 --strip safe): "
            f"{before_b / (1024*1024):.2f} MB -> {after_b / (1024*1024):.2f} MB "
            f"(saved {saved_b / (1024*1024):.2f} MB, -{pct:.1f}%)"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
