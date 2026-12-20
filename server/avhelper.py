# -*- coding: utf-8 -*-
"""AV 媒体库 · 本地资源管理器助手
   在 127.0.0.1 上提供极小的 HTTP 接口，让目录总览.html 能真正调用 Windows 资源管理器：
     GET  /api/ping              探活与版本信息
     GET  /api/quit              关闭助手
     GET  /api/open?path=...     用资源管理器打开文件夹
     GET  /api/select?path=...   在资源管理器中定位（选中）某个文件
     GET  /api/run?path=...      用系统默认程序打开（视频/图片/压缩包）
     GET  /api/term?path=...     在该目录打开命令行
     GET  /api/thumb?path=...    视频缩略图（ffmpeg 抽帧 + 本地缓存 JPEG）
     GET  /api/media?path=...    支持 Range 字节流式播放视频/媒体
     GET  /api/playinfo?path=... 判断视频能否由浏览器直接网页播放（依据封装与音视频编码）
     GET  /api/list?path=...     扫描指定目录实时文件明细
     GET  /api/views             获取全部文件的查看记录（最近/首次查看时间、次数）
     POST /api/view              记录某个文件被查看（网页内播放器触发）
     POST /api/rename            重命名文件夹（同步刷新目录总览.html、查看记录与路径引用）
     POST /api/delete            删除文件或文件夹（默认移入 Windows 回收站）并同步更新目录总览.html
   安全：仅监听 127.0.0.1；所有路径必须位于 F:\\AV 之下，且受保护的系统文件不可删除。
"""
import http.server
import socketserver
import urllib.parse
import os
import re
import subprocess
import json
import sys
import threading
import hashlib
import hmac
import gzip
import html as html_mod
import secrets
import socket
import ctypes
import ctypes.wintypes as wt
import mimetypes
import shutil
import time
import uuid

try:
    from PIL import Image, ImageOps
    PIL_AVAILABLE = True
except Exception:
    PIL_AVAILABLE = False

_SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)
try:
    import qr_svg as _qr_svg
except Exception:
    _qr_svg = None

ROOT = os.environ.get("AV_ROOT") or os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
HOST = os.environ.get("AV_HELPER_HOST", "0.0.0.0")
PORT = int(os.environ.get("AV_HELPER_PORT", "8765"))
UDP_PORT = int(os.environ.get("AV_UDP_PORT", "8766"))
ALLOW = os.path.normcase(os.path.abspath(ROOT))
PAGE = "目录总览.html"
OVERVIEW_PATH = os.path.join(ROOT, PAGE)
TOOLS_DIR = os.path.normcase(os.path.abspath(os.path.join(ROOT, "_工具")))
APP_PROJECT_DIR = os.path.normcase(os.path.abspath(os.path.join(ROOT, "av_pocket")))
APK_PATH = os.path.join(ROOT, "_工具", "AV_Pocket.apk")
APP_VERSION_PATH = os.path.join(ROOT, "_工具", "app_version.json")
PROTECTED_FILES = {
    os.path.normcase(os.path.abspath(OVERVIEW_PATH)),
    os.path.normcase(os.path.abspath(os.path.join(ROOT, "启动助手.bat"))),
}
THUMB_DIR = os.path.join(os.environ.get("LOCALAPPDATA", r"C:\Windows\Temp"), "AVThumbCache")
IMG_THUMB_DIR = os.path.join(THUMB_DIR, "img")
IMG_THUMB_VERSION = "imgv1"
IMG_THUMB_BUCKETS = (240, 480, 720, 1200, 1600)
THUMB_WIDTH = 640
THUMB_VERSION = "w%d-q3" % THUMB_WIDTH
VIDEO_EXT = {".mp4", ".avi", ".mov", ".mkv", ".wmv", ".flv", ".m4v", ".ts", ".webm", ".rmvb", ".mpeg", ".mpg", ".asf"}
IMAGE_EXT = {".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".avif", ".svg", ".heic", ".heif"}
# 浏览器网页播放能力探测：只对可能是 ISO BMFF / WebM 的扩展名调用 ffprobe，其余格式直接判为系统播放器
WEB_CONTAINER_EXT = {".mp4", ".m4v", ".mov", ".webm"}
WEB_MP4_VIDEO_CODECS = {"h264", "vp8", "vp9", "av1"}
WEB_MP4_AUDIO_CODECS = {"aac", "mp3", "opus", "vorbis", "flac"}
WEB_WEBM_VIDEO_CODECS = {"vp8", "vp9", "av1"}
WEB_WEBM_AUDIO_CODECS = {"opus", "vorbis"}
PLAY_INFO_CACHE = {}
PLAY_INFO_LOCK = threading.Lock()
PLAY_PROBE_SEM = threading.Semaphore(3)
os.makedirs(THUMB_DIR, exist_ok=True)
os.makedirs(IMG_THUMB_DIR, exist_ok=True)

# 抽帧并发上限：ffmpeg 是重 CPU 任务，限制同时最多 3 个在跑；图片缩放最多 4 个并发
THUMB_SEM = threading.Semaphore(3)
THUMB_LOCK = threading.Lock()
IMG_THUMB_SEM = threading.Semaphore(4)
IMG_THUMB_LOCK = threading.Lock()
OVERVIEW_LOCK = threading.Lock()
CATALOG_LOCK = threading.Lock()
CATALOG_CACHE = {
    "key": None,
    "etag": "",
    "raw": b"",
    "gz": b"",
}
VIEW_LOG_PATH = os.environ.get("AV_VIEW_LOG_PATH") or os.path.join(ROOT, "_工具", "view_history.json")
FAV_PATH = os.environ.get("AV_FAV_PATH") or os.path.join(ROOT, "_工具", "favorites.json")
AUTH_PATH = os.environ.get("AV_AUTH_PATH") or os.path.join(ROOT, "_工具", "mobile_auth.json")
VIEW_LOCK = threading.Lock()
FAV_LOCK = threading.Lock()
AUTH_LOCK = threading.Lock()
PAIR_RATE_LOCK = threading.Lock()
PAIR_FAILURES = {}  # ip -> [timestamps]
FORCE_REMOTE_TEST = os.environ.get("AV_FORCE_REMOTE_TEST", "0") == "1"

GROUPS_DEF = [
    {"key": "all", "label": "全部"},
    {"key": "gal", "label": "★ 有3×3预览画廊"},
    {"key": "jav", "label": "01_JAV番号"},
    {"key": "cn_series", "label": "国产 · 博主系列"},
    {"key": "cn_event", "label": "国产 · 题材事件"},
    {"key": "cn_people", "label": "国产 · 人物玩法"},
    {"key": "cn_other", "label": "国产 · 零散其他"},
    {"key": "pic_pure", "label": "写真 · 纯图集"},
    {"key": "pic_mix", "label": "写真 · 视图混合"},
]

SERVER_FEATURES = [
    "delete", "media", "playinfo", "list", "delete_dir", "views", "rename",
    "catalog", "progress", "favorites", "imgthumb", "gallery", "pair", "app_version",
]

# 助手由 pythonw 启动（自身没有控制台），子进程若不加这个标志会各弹一个黑框
NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)

EXTRA_MIME = {
    ".mp4": "video/mp4",
    ".m4v": "video/mp4",
    ".webm": "video/webm",
    ".mov": "video/quicktime",
    ".mkv": "video/x-matroska",
    ".avi": "video/x-msvideo",
    ".wmv": "video/x-ms-wmv",
    ".flv": "video/x-flv",
    ".ts": "video/mp2t",
    ".mpeg": "video/mpeg",
    ".mpg": "video/mpeg",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".png": "image/png",
    ".gif": "image/gif",
    ".webp": "image/webp",
    ".bmp": "image/bmp",
    ".avif": "image/avif",
    ".heic": "image/heic",
    ".heif": "image/heif",
    ".svg": "image/svg+xml",
    ".html": "text/html; charset=utf-8",
    ".htm": "text/html; charset=utf-8",
    ".json": "application/json; charset=utf-8",
    ".apk": "application/vnd.android.package-archive",
}


def safe_path(p):
    if not isinstance(p, str):
        raise ValueError("无效路径")
    s = p.strip()
    if not s:
        raise ValueError("路径不能为空")
    expanded = os.path.expandvars(os.path.expanduser(s))
    if not os.path.isabs(expanded):
        rel = expanded.lstrip("/\\").replace("/", os.sep)
        ap = os.path.abspath(os.path.join(ROOT, rel))
    else:
        ap = os.path.abspath(expanded)
    if os.path.normcase(ap) != ALLOW and not os.path.normcase(ap).startswith(ALLOW + os.sep):
        raise ValueError("路径超出允许范围：%s" % p)
    return ap


def is_protected_path(ap):
    nc = os.path.normcase(os.path.abspath(ap))
    if nc == ALLOW or nc in PROTECTED_FILES:
        return True
    if nc == TOOLS_DIR or nc.startswith(TOOLS_DIR + os.sep):
        return True
    if nc == APP_PROJECT_DIR or nc.startswith(APP_PROJECT_DIR + os.sep):
        return True
    return False


def invalidate_catalog_cache():
    with CATALOG_LOCK:
        CATALOG_CACHE["key"] = None
        CATALOG_CACHE["etag"] = ""
        CATALOG_CACHE["raw"] = b""
        CATALOG_CACHE["gz"] = b""


def get_lan_ips():
    ips = []
    seen = set()
    def _add(ip):
        if ip and not ip.startswith("127.") and ip != "0.0.0.0" and not ip.startswith("169.254.") and ip not in seen:
            seen.add(ip)
            ips.append(ip)
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("10.255.255.255", 1))
            _add(s.getsockname()[0])
        finally:
            s.close()
    except Exception:
        pass
    try:
        for info in socket.getaddrinfo(socket.gethostname(), None, socket.AF_INET):
            _add(info[4][0])
    except Exception:
        pass
    if not ips:
        ips.append("127.0.0.1")
    return ips


def best_ip_for_peer(peer_ip):
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect((peer_ip, 80))
            ip = s.getsockname()[0]
            if ip and not ip.startswith("127."):
                return ip
        finally:
            s.close()
    except Exception:
        pass
    return get_lan_ips()[0]


# ---------------- 局域网配对鉴权（PIN -> Token） ----------------
def _gen_pin():
    return "%06d" % secrets.randbelow(1000000)


def _load_auth_store_unlocked():
    try:
        with open(AUTH_PATH, "r", encoding="utf-8-sig") as f:
            obj = json.load(f)
        if isinstance(obj, dict):
            dirty = False
            if not obj.get("server_id"):
                obj["server_id"] = str(uuid.uuid4())
                dirty = True
            pin = str(obj.get("pin", "")).strip()
            if not re.fullmatch(r"\d{6}", pin):
                obj["pin"] = _gen_pin()
                dirty = True
            if not isinstance(obj.get("tokens"), dict):
                obj["tokens"] = {}
                dirty = True
            obj.setdefault("version", 1)
            if dirty:
                _save_auth_store_unlocked(obj)
            return obj
    except FileNotFoundError:
        pass
    except Exception:
        pass
    obj = {
        "version": 1,
        "server_id": str(uuid.uuid4()),
        "pin": _gen_pin(),
        "tokens": {},
    }
    _save_auth_store_unlocked(obj)
    return obj


def _save_auth_store_unlocked(obj):
    os.makedirs(os.path.dirname(AUTH_PATH), exist_ok=True)
    tmp = AUTH_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, indent=2)
    os.replace(tmp, AUTH_PATH)


def get_auth_info():
    with AUTH_LOCK:
        st = _load_auth_store_unlocked()
        return {
            "server_id": st["server_id"],
            "pin": st["pin"],
            "tokens": dict(st.get("tokens", {})),
        }


def reset_auth_pin():
    with AUTH_LOCK:
        st = _load_auth_store_unlocked()
        st["pin"] = _gen_pin()
        _save_auth_store_unlocked(st)
        return st["pin"]


def verify_pin(pin_str):
    if not isinstance(pin_str, str):
        return False
    cand = pin_str.strip()
    if not cand:
        return False
    with AUTH_LOCK:
        st = _load_auth_store_unlocked()
        return hmac.compare_digest(st["pin"], cand)


def issue_auth_token(device_name):
    tok = secrets.token_hex(32)
    now = int(time.time() * 1000)
    with AUTH_LOCK:
        st = _load_auth_store_unlocked()
        st.setdefault("tokens", {})[tok] = {
            "device_name": str(device_name or "Android 设备")[:80],
            "created_at": now,
            "last_used_at": now,
        }
        _save_auth_store_unlocked(st)
        return tok, st["server_id"]


def verify_auth_token(token_str):
    if not token_str or not isinstance(token_str, str):
        return False
    cand = token_str.strip()
    if not cand:
        return False
    now = int(time.time() * 1000)
    with AUTH_LOCK:
        st = _load_auth_store_unlocked()
        tokens = st.get("tokens", {})
        matched_key = None
        for k in tokens.keys():
            if hmac.compare_digest(k, cand):
                matched_key = k
        if matched_key is None:
            return False
        info = tokens.get(matched_key)
        if isinstance(info, dict):
            prev = int(info.get("last_used_at") or 0)
            if now - prev > 60000:
                info["last_used_at"] = now
                try:
                    _save_auth_store_unlocked(st)
                except Exception:
                    pass
        return True


def revoke_auth_token(token_prefix_or_full):
    if not token_prefix_or_full:
        return False
    with AUTH_LOCK:
        st = _load_auth_store_unlocked()
        tokens = st.get("tokens", {})
        removed = False
        if token_prefix_or_full in tokens:
            tokens.pop(token_prefix_or_full, None)
            removed = True
        else:
            for k in list(tokens.keys()):
                if k.startswith(token_prefix_or_full) or hashlib.sha1(k.encode("utf-8")).hexdigest()[:12] == token_prefix_or_full:
                    tokens.pop(k, None)
                    removed = True
        if removed:
            _save_auth_store_unlocked(st)
        return removed


def check_pair_rate_limit(ip):
    now = time.time()
    with PAIR_RATE_LOCK:
        arr = [t for t in PAIR_FAILURES.get(ip, []) if now - t < 60.0]
        PAIR_FAILURES[ip] = arr
        return len(arr) < 10


def record_pair_failure(ip):
    now = time.time()
    with PAIR_RATE_LOCK:
        arr = [t for t in PAIR_FAILURES.get(ip, []) if now - t < 60.0]
        arr.append(now)
        PAIR_FAILURES[ip] = arr


def clear_pair_failures(ip):
    with PAIR_RATE_LOCK:
        PAIR_FAILURES.pop(ip, None)


def run_detached(cmd):
    subprocess.Popen(cmd, shell=False, close_fds=True,
                     creationflags=NO_WINDOW)


def fmt_size(b):
    if b >= 1073741824:
        return "%.2f GB" % (b / 1073741824.0)
    if b >= 1048576:
        return "%.1f MB" % (b / 1048576.0)
    return "%d KB" % round(b / 1024.0)


# ---------------- Windows 回收站删除 ----------------
class SHFILEOPSTRUCTW(ctypes.Structure):
    _fields_ = [
        ("hwnd", wt.HWND),
        ("wFunc", wt.UINT),
        ("pFrom", wt.LPCWSTR),
        ("pTo", wt.LPCWSTR),
        ("fFlags", wt.WORD),
        ("fAnyOperationsAborted", wt.BOOL),
        ("hNameMappings", ctypes.c_void_p),
        ("lpszProgressTitle", wt.LPCWSTR),
    ]


def recycle_file(path):
    """将文件移入 Windows 回收站（静默无弹窗）"""
    p = os.path.abspath(path) + "\0\0"
    op = SHFILEOPSTRUCTW()
    op.hwnd = None
    op.wFunc = 3  # FO_DELETE
    op.pFrom = p
    op.pTo = None
    # FOF_ALLOWUNDO(0x40) | FOF_NOCONFIRMATION(0x10) | FOF_NOERRORUI(0x400) | FOF_SILENT(0x04)
    op.fFlags = 0x0040 | 0x0010 | 0x0400 | 0x0004
    res = ctypes.windll.shell32.SHFileOperationW(ctypes.byref(op))
    if res != 0 or op.fAnyOperationsAborted:
        raise OSError("移入回收站失败（错误码 %s）" % res)


# ---------------- 同步更新 目录总览.html ----------------
def _classify_ext(name):
    ext = os.path.splitext(name)[1].lower()
    if ext in VIDEO_EXT:
        return "vids"
    if ext in IMAGE_EXT:
        return "imgs"
    return "other"


def _apply_delta(node, kind, file_size):
    """只对受影响的节点做增量扣除，保留其它既有统计与既有排版"""
    if kind == "vids":
        node["vids"] = max(0, int(node.get("vids", 0)) - 1)
    elif kind == "imgs":
        node["imgs"] = max(0, int(node.get("imgs", 0)) - 1)
    else:
        node["other"] = max(0, int(node.get("other", 0)) - 1)
    node["size"] = max(0, int(node.get("size", 0)) - int(file_size))
    node["size_str"] = fmt_size(node["size"])
    node["total_files"] = max(0, int(node.get("total_files", len(node.get("files", [])))) - 1)


def sync_overview_after_delete(deleted_abs_path, file_size, file_name):
    """删除文件后同步更新 目录总览.html 中的 DATA、TREE 与顶部统计（增量更新）"""
    if not os.path.isfile(OVERVIEW_PATH):
        return False
    target_nc = os.path.normcase(os.path.abspath(deleted_abs_path))
    kind = _classify_ext(file_name)
    with OVERVIEW_LOCK:
        with open(OVERVIEW_PATH, "r", encoding="utf-8") as f:
            html = f.read()
        m_data = re.search(r"const DATA = (\[.*?\]);", html)
        m_tree = re.search(r"const TREE = (\{.*?\});", html)
        if not m_data or not m_tree:
            return False
        data = json.loads(m_data.group(1))
        tree = json.loads(m_tree.group(1))

        matched_col = None
        matched_node = None
        rel_in_node = None
        for col in data:
            candidates = [col] + list(col.get("children", []))
            # 优先匹配最深的那个节点
            best = None
            for node in candidates:
                wp = node.get("win_path", "")
                if not wp:
                    continue
                wp_nc = os.path.normcase(os.path.abspath(wp))
                if target_nc.startswith(wp_nc + os.sep):
                    if best is None or len(wp_nc) > len(os.path.normcase(os.path.abspath(best.get("win_path", "")))):
                        best = node
            if best is not None:
                rel = os.path.relpath(deleted_abs_path, best["win_path"]).replace("/", "\\")
                rel_nc = os.path.normcase(rel)
                files = best.get("files", [])
                if any(os.path.normcase(item[0].replace("/", "\\")) == rel_nc for item in files):
                    matched_col = col
                    matched_node = best
                    rel_in_node = rel
                    break

        if matched_node is None:
            return False

        rel_nc = os.path.normcase(rel_in_node)
        matched_node["files"] = [item for item in matched_node.get("files", [])
                                 if os.path.normcase(item[0].replace("/", "\\")) != rel_nc]
        _apply_delta(matched_node, kind, file_size)
        if matched_col is not matched_node:
            _apply_delta(matched_col, kind, file_size)

        # TREE 中对应节点及所有祖先按同一增量扣减（保留原有口径）
        node_path = matched_node.get("rel_path", "")
        path_stack = []

        def find_tree_node(tn, target_path):
            path_stack.append(tn)
            if tn.get("path", "") == target_path:
                return tn
            for ch in tn.get("children", []):
                r = find_tree_node(ch, target_path)
                if r is not None:
                    return r
            path_stack.pop()
            return None

        hit = find_tree_node(tree, node_path)
        if hit is not None:
            for tn in path_stack:
                tn["size"] = max(0, int(tn.get("size", 0)) - int(file_size))

        total_vids = sum(int(c.get("vids", 0)) for c in data)
        total_imgs = sum(int(c.get("imgs", 0)) for c in data)
        total_size = sum(int(c.get("size", 0)) for c in data)

        data_json = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
        tree_json = json.dumps(tree, ensure_ascii=False, separators=(",", ":"))

        html = html[:m_data.start(1)] + data_json + html[m_data.end(1):]
        # 重新定位 TREE（因为 DATA 长度已变）
        m_tree2 = re.search(r"const TREE = (\{.*?\});", html)
        if m_tree2:
            html = html[:m_tree2.start(1)] + tree_json + html[m_tree2.end(1):]

        html = re.sub(r"<span>视频：<b>[^<]*</b></span>",
                      lambda _: "<span>视频：<b>%s</b></span>" % f"{total_vids:,}", html, count=1)
        html = re.sub(r"<span>图片：<b>[^<]*</b></span>",
                      lambda _: "<span>图片：<b>%s</b></span>" % f"{total_imgs:,}", html, count=1)
        html = re.sub(r"<span>总占用：<b>[^<]*</b></span>",
                      lambda _: "<span>总占用：<b>%s</b></span>" % fmt_size(total_size), html, count=1)

        tmp_path = OVERVIEW_PATH + ".tmp"
        with open(tmp_path, "w", encoding="utf-8") as f:
            f.write(html)
        os.replace(tmp_path, OVERVIEW_PATH)
        invalidate_catalog_cache()
        return True


def _norm_abs(p):
    return os.path.normcase(os.path.abspath(p))


def _is_within(child_path, parent_dir):
    """child_path 等于 parent_dir 或位于其内部"""
    cn = _norm_abs(child_path)
    pn = _norm_abs(parent_dir)
    return cn == pn or cn.startswith(pn + os.sep)


def _apply_counts_delta(node, dv=0, di=0, do=0, ds=0, dt=0):
    node["vids"] = max(0, int(node.get("vids", 0)) + int(dv))
    node["imgs"] = max(0, int(node.get("imgs", 0)) + int(di))
    node["other"] = max(0, int(node.get("other", 0)) + int(do))
    node["size"] = max(0, int(node.get("size", 0)) + int(ds))
    node["size_str"] = fmt_size(node["size"])
    if "total_files" in node or dt:
        node["total_files"] = max(0, int(node.get("total_files", 0)) + int(dt))


def _stats_for_file_entries(entries):
    """统计一批 [rel, size] 条目：返回 (vids, imgs, other, size, count)"""
    vids = imgs = other = size = 0
    for rel, sz in entries:
        k = _classify_ext(rel)
        if k == "vids":
            vids += 1
        elif k == "imgs":
            imgs += 1
        else:
            other += 1
        size += int(sz)
    return vids, imgs, other, size, len(entries)


def _refresh_subdir_names(node):
    """按磁盘实际子目录刷新 subdir_names / subs"""
    wp = node.get("win_path", "")
    if not wp or not os.path.isdir(wp):
        return
    try:
        actual = {e.name for e in os.scandir(wp) if e.is_dir()}
    except OSError:
        return
    old = [n for n in node.get("subdir_names", []) if n in actual]
    for a in sorted(actual):
        if a not in old:
            old.append(a)
    node["subdir_names"] = old
    if "subs" in node:
        node["subs"] = len(old)


def _prune_missing_gallery_refs(node):
    """清理指向已删除文件的封面/画廊引用"""
    def exists(href):
        if not href:
            return False
        try:
            rel = urllib.parse.unquote(urllib.parse.urlsplit(href).path).lstrip("/")
            full = os.path.abspath(os.path.join(ROOT, rel.replace("/", os.sep)))
            return os.path.exists(full)
        except Exception:
            return True  # 无法解析时保留原值
    if node.get("cover_href") and not exists(node["cover_href"]):
        node["cover_href"] = ""
    if node.get("gallery_href") and not exists(node["gallery_href"]):
        node["gallery_href"] = ""
    if node.get("gallery_images"):
        node["gallery_images"] = [g for g in node["gallery_images"] if exists(g)]


def _find_tree_with_parent(tree, rel_path_slash):
    """在 TREE 中按 path 查找节点，返回 (node, parent, ancestors, index) 或 None"""
    target_nc = os.path.normcase(rel_path_slash.replace("/", os.sep))

    def walk(node, parent, ancestors):
        p = node.get("path", "")
        if p and os.path.normcase(p.replace("/", os.sep)) == target_nc:
            idx = ancestors[-1].get("children", []).index(node) if parent is not None else -1
            return node, parent, ancestors, idx
        for ch in node.get("children", []):
            r = walk(ch, node, ancestors + [node])
            if r is not None:
                return r
        return None

    return walk(tree, None, [])


def _tree_chain(tree, rel_path_slash):
    """返回从 TREE 根到指定 path 的节点链（含端点），找不到返回 []"""
    target_nc = os.path.normcase(rel_path_slash.replace("/", os.sep))
    chain = []

    def walk(node):
        chain.append(node)
        p = node.get("path", "")
        if p and os.path.normcase(p.replace("/", os.sep)) == target_nc:
            return True
        for ch in node.get("children", []):
            if walk(ch):
                return True
        chain.pop()
        return False

    return chain if walk(tree) else []


def sync_overview_after_dir_delete(deleted_abs_path, deleted_name=None):
    """删除文件夹后同步更新 目录总览.html 中的 DATA、TREE 与顶部统计。
    支持：删除合集文件夹（含其 _预览图集/子合集）、删除子合集文件夹、删除合集内部任意子目录。
    """
    if not os.path.isfile(OVERVIEW_PATH):
        return False
    target_abs = os.path.abspath(deleted_abs_path)
    with OVERVIEW_LOCK:
        with open(OVERVIEW_PATH, "r", encoding="utf-8") as f:
            html = f.read()
        m_data = re.search(r"const DATA = (\[.*?\]);", html)
        m_tree = re.search(r"const TREE = (\{.*?\});", html)
        if not m_data or not m_tree:
            return False
        data = json.loads(m_data.group(1))
        tree = json.loads(m_tree.group(1))

        def file_is_in_target(node, rel):
            wp = node.get("win_path", "")
            if not wp:
                return False
            full = os.path.abspath(os.path.join(wp, rel.replace("/", "\\").replace("\\", os.sep)))
            return _is_within(full, target_abs)

        cols_removed = [c for c in data if c.get("win_path") and _is_within(c["win_path"], target_abs)]
        remaining_cols = [c for c in data if c not in cols_removed]
        changed = bool(cols_removed)
        removed_data_size = 0
        owner_node_path = ""
        owner_prefix_len = -1
        kept_data = []

        for col in remaining_cols:
            col_win = col.get("win_path", "")
            col_is_ancestor = bool(col_win) and _is_within(target_abs, col_win)

            # 1) 子合集：要么整个被删除，要么需要过滤其中位于目标目录下的文件
            new_children = []
            cd = [0, 0, 0, 0, 0]
            for ch in col.get("children", []):
                ch_win = ch.get("win_path", "")
                if ch_win and _is_within(ch_win, target_abs):
                    cd[0] += int(ch.get("vids", 0))
                    cd[1] += int(ch.get("imgs", 0))
                    cd[2] += int(ch.get("other", 0))
                    cd[3] += int(ch.get("size", 0))
                    cd[4] += int(ch.get("total_files", 0))
                    changed = True
                    continue
                new_children.append(ch)
                if ch_win and _is_within(target_abs, ch_win):
                    old_files = ch.get("files", [])
                    keep_files = [x for x in old_files if not file_is_in_target(ch, x[0])]
                    if len(keep_files) != len(old_files):
                        removed = [x for x in old_files if file_is_in_target(ch, x[0])]
                        v, i, o, s, n = _stats_for_file_entries(removed)
                        ch["files"] = keep_files
                        _apply_counts_delta(ch, -v, -i, -o, -s, -n)
                        removed_data_size += s
                        changed = True
                    _refresh_subdir_names(ch)
                    _prune_missing_gallery_refs(ch)
                    if len(ch_win) > owner_prefix_len:
                        owner_node_path = ch.get("rel_path", "")
                        owner_prefix_len = len(ch_win)
            col["children"] = new_children
            if any(cd):
                _apply_counts_delta(col, -cd[0], -cd[1], -cd[2], -cd[3], -cd[4])
                removed_data_size += cd[3]

            # 2) 合集自身直接记录的文件
            old_files = col.get("files", [])
            keep_files = [x for x in old_files if not file_is_in_target(col, x[0])]
            if len(keep_files) != len(old_files):
                removed = [x for x in old_files if file_is_in_target(col, x[0])]
                v, i, o, s, n = _stats_for_file_entries(removed)
                col["files"] = keep_files
                _apply_counts_delta(col, -v, -i, -o, -s, -n)
                removed_data_size += s
                changed = True

            if col_is_ancestor:
                _refresh_subdir_names(col)
                _prune_missing_gallery_refs(col)
                if len(col_win) > owner_prefix_len:
                    owner_node_path = col.get("rel_path", "")
                    owner_prefix_len = len(col_win)

            kept_data.append(col)

        if not changed:
            return False

        data[:] = kept_data

        # 3) 更新 TREE
        rel_target = os.path.relpath(target_abs, ROOT).replace("\\", "/")
        found = _find_tree_with_parent(tree, rel_target)
        if found is not None:
            rnode, parent, ancestors, idx = found
            removed_tree_size = int(rnode.get("size", 0))
            removed_ncol = int(rnode.get("ncol", 0))
            removed_nchild = int(rnode.get("nchild", 0))
            if parent is not None and idx >= 0:
                parent["children"].pop(idx)
            for a in ancestors:
                a["size"] = max(0, int(a.get("size", 0)) - removed_tree_size)
                a["ncol"] = max(0, int(a.get("ncol", 0)) - removed_ncol)
                a["nchild"] = max(0, int(a.get("nchild", 0)) - removed_nchild)
        elif owner_node_path:
            chain = _tree_chain(tree, owner_node_path)
            for a in chain:
                a["size"] = max(0, int(a.get("size", 0)) - int(removed_data_size))

        # 4) 更新顶部统计
        total_cols = len(data)
        total_subs = sum(len(c.get("children", [])) for c in data)
        total_vids = sum(int(c.get("vids", 0)) for c in data)
        total_imgs = sum(int(c.get("imgs", 0)) for c in data)
        total_size = sum(int(c.get("size", 0)) for c in data)

        data_json = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
        tree_json = json.dumps(tree, ensure_ascii=False, separators=(",", ":"))
        html = html[:m_data.start(1)] + data_json + html[m_data.end(1):]
        m_tree2 = re.search(r"const TREE = (\{.*?\});", html)
        if m_tree2:
            html = html[:m_tree2.start(1)] + tree_json + html[m_tree2.end(1):]

        html = re.sub(r"<span>合集：<b>[^<]*</b></span>",
                      lambda _: "<span>合集：<b>%s</b></span>" % f"{total_cols:,}", html, count=1)
        html = re.sub(r"<span>子合集：<b>[^<]*</b></span>",
                      lambda _: "<span>子合集：<b>%s</b></span>" % f"{total_subs:,}", html, count=1)
        html = re.sub(r"<span>视频：<b>[^<]*</b></span>",
                      lambda _: "<span>视频：<b>%s</b></span>" % f"{total_vids:,}", html, count=1)
        html = re.sub(r"<span>图片：<b>[^<]*</b></span>",
                      lambda _: "<span>图片：<b>%s</b></span>" % f"{total_imgs:,}", html, count=1)
        html = re.sub(r"<span>总占用：<b>[^<]*</b></span>",
                      lambda _: "<span>总占用：<b>%s</b></span>" % fmt_size(total_size), html, count=1)

        tmp_path = OVERVIEW_PATH + ".tmp"
        with open(tmp_path, "w", encoding="utf-8") as f:
            f.write(html)
        os.replace(tmp_path, OVERVIEW_PATH)
        invalidate_catalog_cache()
        return True


def _dir_file_stats(dir_path):
    """统计目录下文件数量与总字节数"""
    count = 0
    total = 0
    for root, _dirs, files in os.walk(dir_path):
        for fn in files:
            try:
                total += os.path.getsize(os.path.join(root, fn))
                count += 1
            except OSError:
                pass
    return count, total


# ---------------- 查看记录（本地 JSON 存储，所有文件共用一份） ----------------
def _view_key_for_path(p):
    return os.path.relpath(os.path.abspath(p), ROOT).replace("\\", "/")


def _load_view_store():
    try:
        with open(VIEW_LOG_PATH, "r", encoding="utf-8-sig") as f:
            obj = json.load(f)
        files = obj.get("files") if isinstance(obj, dict) else None
        if isinstance(files, dict):
            return files
    except FileNotFoundError:
        pass
    except Exception:
        pass
    return {}


def _save_view_store(files):
    os.makedirs(os.path.dirname(VIEW_LOG_PATH), exist_ok=True)
    tmp = VIEW_LOG_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump({"version": 1, "files": files}, f, ensure_ascii=False, separators=(",", ":"))
    os.replace(tmp, VIEW_LOG_PATH)


def record_view(p):
    """记录一次查看；同一文件保留原有播放进度（position_sec/duration_sec/progress_updated_at）"""
    key = _view_key_for_path(p)
    now = int(time.time() * 1000)
    with VIEW_LOCK:
        files = _load_view_store()
        prev = files.get(key)
        if isinstance(prev, dict):
            rec = dict(prev)
            rec["first_viewed_at"] = int(prev.get("first_viewed_at") or now)
            rec["last_viewed_at"] = now
            rec["view_count"] = int(prev.get("view_count") or 1) + 1
        else:
            rec = {"first_viewed_at": now, "last_viewed_at": now, "view_count": 1}
        files[key] = rec
        _save_view_store(files)
    out = dict(rec)
    out["key"] = key
    return out


def record_progress(p, position_sec=0.0, duration_sec=0.0, mark_viewed=False):
    """更新视频播放断点；>=95% 时自动清除断点；>=3s 或 mark_viewed 时记为已看"""
    key = _view_key_for_path(p)
    now = int(time.time() * 1000)
    pos = max(0.0, float(position_sec or 0.0))
    dur = max(0.0, float(duration_sec or 0.0))
    if dur > 0 and pos / dur >= 0.95:
        pos = 0.0
    pos = round(pos, 2)
    dur = round(dur, 2)
    should_view = bool(mark_viewed) or pos >= 3.0
    with VIEW_LOCK:
        files = _load_view_store()
        prev = files.get(key)
        if isinstance(prev, dict):
            rec = dict(prev)
            if should_view:
                rec["first_viewed_at"] = int(prev.get("first_viewed_at") or now)
                rec["last_viewed_at"] = now
                rec.setdefault("view_count", 1)
                if mark_viewed and not prev.get("last_viewed_at"):
                    rec["view_count"] = 1
        else:
            rec = {}
            if should_view:
                rec["first_viewed_at"] = now
                rec["last_viewed_at"] = now
                rec["view_count"] = 1
        rec["position_sec"] = pos
        if dur > 0:
            rec["duration_sec"] = dur
        rec["progress_updated_at"] = now
        files[key] = rec
        _save_view_store(files)
    out = dict(rec)
    out["key"] = key
    return out


def delete_view_entry(key_or_path, clear_progress_only=False):
    """删除单条观看记录或仅清除其断点进度"""
    if not key_or_path:
        return False
    raw = str(key_or_path).replace("\\", "/")
    if os.path.isabs(key_or_path):
        key = _view_key_for_path(key_or_path)
    else:
        key = raw.lstrip("/")
    with VIEW_LOCK:
        files = _load_view_store()
        matched_key = None
        if key in files:
            matched_key = key
        else:
            kl = key.lower()
            for k in files.keys():
                if k.lower() == kl:
                    matched_key = k
                    break
        if matched_key is None:
            return False
        if clear_progress_only:
            rec = dict(files[matched_key])
            rec.pop("position_sec", None)
            rec.pop("progress_updated_at", None)
            if not rec.get("last_viewed_at"):
                files.pop(matched_key, None)
            else:
                files[matched_key] = rec
        else:
            files.pop(matched_key, None)
        _save_view_store(files)
        return True


def get_all_views():
    with VIEW_LOCK:
        return _load_view_store()


# ---------------- 收藏与稍后再看（本地 JSON 存储） ----------------
_FAV_BUCKETS = ("collections", "files", "watch_later")


def _load_fav_store_unlocked():
    try:
        with open(FAV_PATH, "r", encoding="utf-8-sig") as f:
            obj = json.load(f)
        if isinstance(obj, dict):
            res = {"version": 1}
            for b in _FAV_BUCKETS:
                arr = obj.get(b)
                res[b] = [str(x) for x in arr if isinstance(x, str)] if isinstance(arr, list) else []
            return res
    except FileNotFoundError:
        pass
    except Exception:
        pass
    return {"version": 1, "collections": [], "files": [], "watch_later": []}


def _save_fav_store_unlocked(obj):
    os.makedirs(os.path.dirname(FAV_PATH), exist_ok=True)
    tmp = FAV_PATH + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(obj, f, ensure_ascii=False, separators=(",", ":"))
    os.replace(tmp, FAV_PATH)


def get_all_favorites():
    with FAV_LOCK:
        return _load_fav_store_unlocked()


def update_favorite(action, bucket, key):
    if bucket not in _FAV_BUCKETS:
        raise ValueError("无效收藏分类：%s" % bucket)
    norm_key = str(key or "").strip().replace("\\", "/").lstrip("/")
    if not norm_key:
        raise ValueError("收藏键不能为空")
    with FAV_LOCK:
        st = _load_fav_store_unlocked()
        arr = st[bucket]
        exists = norm_key in arr
        if action == "add":
            if not exists:
                arr.insert(0, norm_key)
            active = True
        elif action == "remove":
            if exists:
                st[bucket] = [x for x in arr if x != norm_key]
            active = False
        elif action == "toggle":
            if exists:
                st[bucket] = [x for x in arr if x != norm_key]
                active = False
            else:
                arr.insert(0, norm_key)
                active = True
        else:
            raise ValueError("无效操作：%s" % action)
        _save_fav_store_unlocked(st)
        return st, active


def remove_favorites_for_path(p):
    target = os.path.abspath(p)
    with FAV_LOCK:
        st = _load_fav_store_unlocked()
        changed = False
        for b in _FAV_BUCKETS:
            kept = []
            for k in st[b]:
                full = os.path.abspath(os.path.join(ROOT, k.replace("/", "\\")))
                if _is_within(full, target):
                    changed = True
                else:
                    kept.append(k)
            st[b] = kept
        if changed:
            _save_fav_store_unlocked(st)


def rename_favorites_for_path(old_abs, new_abs):
    old_parts = _rel_slash(old_abs).split("/")
    new_parts = _rel_slash(new_abs).split("/")
    with FAV_LOCK:
        st = _load_fav_store_unlocked()
        changed = False
        for b in _FAV_BUCKETS:
            new_arr = []
            for k in st[b]:
                kp = k.split("/")
                if len(kp) >= len(old_parts) and [x.lower() for x in kp[:len(old_parts)]] == [x.lower() for x in old_parts]:
                    new_arr.append("/".join(new_parts + kp[len(old_parts):]))
                    changed = True
                else:
                    new_arr.append(k)
            st[b] = new_arr
        if changed:
            _save_fav_store_unlocked(st)


def remove_views_for_path(p):
    """删除文件/文件夹后清理对应查看记录（文件=精确匹配，文件夹=前缀匹配）"""
    target = os.path.abspath(p)
    with VIEW_LOCK:
        files = _load_view_store()
        gone = []
        for k in list(files.keys()):
            full = os.path.abspath(os.path.join(ROOT, k.replace("/", "\\")))
            if _is_within(full, target):
                gone.append(k)
        for k in gone:
            files.pop(k, None)
        if gone:
            _save_view_store(files)
    return len(gone)


# ---------------- 文件夹重命名（磁盘改名 + 同步目录总览与查看记录） ----------------
_BAD_NAME_RE = re.compile(r'[<>:"/\\|?*\x00-\x1f]')
_RESERVED_NAMES = {"CON", "PRN", "AUX", "NUL"} | {"COM%d" % i for i in range(1, 10)} | {"LPT%d" % i for i in range(1, 10)}


def validate_folder_name(name):
    if not isinstance(name, str) or not name or not name.strip():
        return "文件夹名称不能为空"
    if len(name) > 255:
        return "文件夹名称过长"
    if name in (".", ".."):
        return "名称不能为 . 或 .."
    if name.endswith(".") or name.endswith(" "):
        return "名称不能以空格或点结尾"
    if _BAD_NAME_RE.search(name):
        return '名称不能包含 < > : " / \\ | ? * 或控制字符'
    if name.split(".", 1)[0].upper() in _RESERVED_NAMES:
        return "这是 Windows 保留名称，请换一个"
    return None


def _rel_slash(abs_path):
    return os.path.relpath(os.path.abspath(abs_path), ROOT).replace("\\", "/")


def _encode_rel_path(rel):
    return "/".join(urllib.parse.quote(seg, safe="!~*'()") for seg in rel.split("/"))


def sync_overview_after_rename(old_abs, new_abs):
    """文件夹重命名后同步更新 目录总览.html 中的 DATA、TREE 以及所有路径/URL 引用。"""
    if not os.path.isfile(OVERVIEW_PATH):
        return False
    old_abs = os.path.abspath(old_abs)
    new_abs = os.path.abspath(new_abs)
    old_rel = _rel_slash(old_abs)
    new_rel = _rel_slash(new_abs)
    old_parts = old_rel.split("/")
    new_parts = new_rel.split("/")
    new_name = os.path.basename(new_abs)

    def path_suffix(rel):
        """rel 等于 old_rel 或位于其内部时，返回去掉 old_rel 前缀后的剩余分段；否则返回 None"""
        parts = rel.split("/")
        if len(parts) >= len(old_parts) and [x.lower() for x in parts[:len(old_parts)]] == [x.lower() for x in old_parts]:
            return parts[len(old_parts):]
        return None

    with OVERVIEW_LOCK:
        with open(OVERVIEW_PATH, "r", encoding="utf-8") as f:
            html = f.read()
        m_data = re.search(r"const DATA = (\[.*?\]);", html)
        m_tree = re.search(r"const TREE = (\{.*?\});", html)
        if not m_data or not m_tree:
            return False
        data = json.loads(m_data.group(1))
        tree = json.loads(m_tree.group(1))
        changed = False

        def rewrite_node(node):
            nonlocal changed
            wp = node.get("win_path", "")
            if wp:
                rel = _rel_slash(wp)
                suffix = path_suffix(rel)
                if suffix is not None:
                    # 该 DATA 节点本身位于被重命名的文件夹内（合集 / 子合集 / _预览图集）
                    newrel = "/".join(new_parts + suffix)
                    node["rel_path"] = newrel
                    node["win_path"] = os.path.join(ROOT, *newrel.split("/"))
                    node["dir_href"] = _encode_rel_path(newrel) + "/"
                    if not suffix:
                        node["name"] = new_name
                    changed = True
                elif _is_within(old_abs, wp):
                    # 该节点是存活祖先：重写其 files 中位于旧文件夹内的相对路径，以及一级子目录名
                    rel_in_node = os.path.relpath(old_abs, wp).replace("\\", "/")
                    if rel_in_node and not rel_in_node.startswith(".."):
                        rp_parts = rel_in_node.split("/")
                        new_rp_parts = rp_parts[:-1] + [new_name]
                        old_files = node.get("files", [])
                        new_files = []
                        file_changed = False
                        for ent in old_files:
                            rel_f = str(ent[0]).replace("/", "\\")
                            segs = rel_f.split("\\")
                            if len(segs) >= len(rp_parts) and [x.lower() for x in segs[:len(rp_parts)]] == [x.lower() for x in rp_parts]:
                                new_files.append(["\\".join(new_rp_parts + segs[len(rp_parts):]), ent[1]])
                                file_changed = True
                            else:
                                new_files.append(ent)
                        if file_changed:
                            node["files"] = new_files
                            changed = True
                        if len(rp_parts) == 1:
                            names = node.get("subdir_names", [])
                            new_names = []
                            sub_changed = False
                            for n in names:
                                if str(n).lower() == os.path.basename(old_abs).lower():
                                    new_names.append(new_name)
                                    sub_changed = True
                                else:
                                    new_names.append(n)
                            if sub_changed:
                                node["subdir_names"] = new_names
                                changed = True
            for ch in node.get("children", []):
                rewrite_node(ch)

        for col in data:
            rewrite_node(col)

        def rewrite_href(href):
            nonlocal changed
            if not isinstance(href, str) or not href:
                return href
            try:
                sp = urllib.parse.urlsplit(href)
            except Exception:
                return href
            if sp.scheme or sp.netloc:
                return href
            path = sp.path
            if not path:
                return href
            lead = path.startswith("/")
            dec = urllib.parse.unquote(path.lstrip("/") if lead else path)
            suffix = path_suffix(dec)
            if suffix is None:
                return href
            newp = "/".join(new_parts + suffix)
            out = ("/" if lead else "") + _encode_rel_path(newp)
            if sp.query:
                out += "?" + sp.query
            if sp.fragment:
                out += "#" + sp.fragment
            changed = True
            return out

        def rewrite_hrefs(node):
            for key in ("cover_href", "gallery_href"):
                if node.get(key):
                    node[key] = rewrite_href(node[key])
            if node.get("gallery_images"):
                node["gallery_images"] = [rewrite_href(g) for g in node["gallery_images"]]
            for ch in node.get("children", []):
                rewrite_hrefs(ch)

        for col in data:
            rewrite_hrefs(col)

        def rewrite_tree(node):
            nonlocal changed
            p = node.get("path", "")
            if p:
                suffix = path_suffix(p)
                if suffix is not None:
                    node["path"] = "/".join(new_parts + suffix)
                    if not suffix:
                        node["name"] = new_name
                    changed = True
            for ch in node.get("children", []):
                rewrite_tree(ch)

        rewrite_tree(tree)
        if not changed:
            return False

        data_json = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
        tree_json = json.dumps(tree, ensure_ascii=False, separators=(",", ":"))
        html = html[:m_data.start(1)] + data_json + html[m_data.end(1):]
        m_tree2 = re.search(r"const TREE = (\{.*?\});", html)
        if m_tree2:
            html = html[:m_tree2.start(1)] + tree_json + html[m_tree2.end(1):]
        tmp_path = OVERVIEW_PATH + ".tmp"
        with open(tmp_path, "w", encoding="utf-8") as f:
            f.write(html)
        os.replace(tmp_path, OVERVIEW_PATH)
        invalidate_catalog_cache()
        return True


def rename_views_for_path(old_abs, new_abs):
    """把查看记录中的旧文件夹前缀迁移到新文件夹路径"""
    old_parts = _rel_slash(old_abs).split("/")
    new_parts = _rel_slash(new_abs).split("/")
    moved = 0
    with VIEW_LOCK:
        files = _load_view_store()
        new_files = {}
        for k, v in files.items():
            kp = k.split("/")
            if len(kp) >= len(old_parts) and [x.lower() for x in kp[:len(old_parts)]] == [x.lower() for x in old_parts]:
                new_files["/".join(new_parts + kp[len(old_parts):])] = v
                moved += 1
            else:
                new_files[k] = v
        if moved:
            _save_view_store(new_files)
    return moved


def scan_dir_details(dir_path, exclude_dirs=None):
    """实时扫描目录下所有文件明细（默认跳过 _预览图集 与指定的子合集目录）"""
    excl = {os.path.normcase(x) for x in (exclude_dirs or []) if x}
    excl.add(os.path.normcase("_预览图集"))
    files_out = []
    subdir_names = sorted([
        d for d in os.listdir(dir_path)
        if os.path.isdir(os.path.join(dir_path, d))
    ])
    vids = imgs = other = total_size = 0
    for root, dirs, files in os.walk(dir_path):
        rel_root = os.path.relpath(root, dir_path)
        if rel_root == ".":
            dirs[:] = sorted([d for d in dirs if os.path.normcase(d) not in excl])
        else:
            dirs[:] = sorted([d for d in dirs if os.path.normcase(d) != os.path.normcase("_预览图集")])
        for fn in sorted(files):
            fp = os.path.join(root, fn)
            try:
                sz = os.path.getsize(fp)
            except OSError:
                continue
            rel = fn if rel_root == "." else os.path.join(rel_root, fn)
            rel = rel.replace("/", "\\")
            files_out.append([rel, sz])
            k = _classify_ext(fn)
            if k == "vids":
                vids += 1
            elif k == "imgs":
                imgs += 1
            else:
                other += 1
            total_size += sz
    return {
        "ok": True,
        "path": dir_path,
        "files": files_out,
        "subdir_names": subdir_names,
        "vids": vids,
        "imgs": imgs,
        "other": other,
        "size": total_size,
        "size_str": fmt_size(total_size),
        "total_files": len(files_out),
    }


# ---------------- 视频缩略图（ffmpeg 抽帧 + 本地缓存） ----------------
def thumb_cache_path(path):
    st = os.stat(path)
    # 缓存键包含缩略图规格版本，升级尺寸后不会继续命中旧的 192px 小图
    raw = "%s|%s|%d|%d" % (THUMB_VERSION, os.path.normcase(path), int(st.st_mtime), st.st_size)
    return os.path.join(THUMB_DIR, hashlib.sha1(raw.encode("utf-8")).hexdigest() + ".jpg")


def probe_duration(path):
    """用 ffprobe 取时长（秒），失败返回 None"""
    try:
        out = subprocess.run(
            ["ffprobe", "-v", "error", "-show_entries", "format=duration",
             "-of", "default=noprint_wrappers=1:nokey=1", path],
            capture_output=True, timeout=20, creationflags=NO_WINDOW)
        return float(out.stdout.decode("utf-8", "ignore").strip())
    except Exception:
        return None


def extract_frame(path, dest, ss=None):
    """抽一帧存成 JPEG；失败返回 False"""
    base = ["ffmpeg", "-hide_banner", "-loglevel", "error", "-y"]
    if ss is not None and ss > 0:
        cmd = base + ["-ss", "%.3f" % ss, "-i", path, "-frames:v", "1",
                      "-vf", "scale=%d:-2" % THUMB_WIDTH, "-q:v", "3", dest]
    else:
        cmd = base + ["-i", path, "-frames:v", "1",
                      "-vf", "thumbnail=100,scale=%d:-2" % THUMB_WIDTH, "-q:v", "3", dest]
    try:
        r = subprocess.run(cmd, capture_output=True, timeout=120, creationflags=NO_WINDOW)
        return r.returncode == 0 and os.path.isfile(dest) and os.path.getsize(dest) > 0
    except Exception:
        return False


def build_thumb(path):
    """返回缓存 JPEG 的字节；失败返回 None"""
    dest = thumb_cache_path(path)
    if os.path.isfile(dest) and os.path.getsize(dest) > 0:
        with open(dest, "rb") as f:
            return f.read()
    with THUMB_SEM:
        # 排队期间可能已被别的线程生成好了
        if os.path.isfile(dest) and os.path.getsize(dest) > 0:
            with open(dest, "rb") as f:
                return f.read()
        tmp = dest + ".part.jpg"
        dur = probe_duration(path)
        ok = False
        if dur and dur > 0:
            ok = extract_frame(path, tmp, ss=max(0.2, dur * 0.12))
        if not ok:
            ok = extract_frame(path, tmp, ss=None)
        if not ok:
            if os.path.exists(tmp):
                try:
                    os.remove(tmp)
                except OSError:
                    pass
            return None
        with THUMB_LOCK:
            try:
                if os.path.exists(dest):
                    os.remove(dest)
                os.replace(tmp, dest)
            except OSError:
                pass
        with open(dest, "rb") as f:
            return f.read()


# ---------------- 图片缩略图（Pillow / ffmpeg 缩放 + HEIC/BMP 转 JPEG 缓存） ----------------
def _bucket_width(w):
    try:
        val = int(w)
    except Exception:
        val = 480
    val = max(120, min(1600, val))
    for b in IMG_THUMB_BUCKETS:
        if val <= b:
            return b
    return IMG_THUMB_BUCKETS[-1]


def img_thumb_cache_path(path, width):
    st = os.stat(path)
    raw = "%s|%s|%d|%d|%d" % (IMG_THUMB_VERSION, os.path.normcase(path), int(st.st_mtime), st.st_size, int(width))
    return os.path.join(IMG_THUMB_DIR, hashlib.sha1(raw.encode("utf-8")).hexdigest() + ".jpg")


def _build_img_thumb_ffmpeg(path, tmp, width):
    # Modern ffmpeg uses a complex filtergraph for tiled HEIC images, so combining -vf scale
    # with HEIC fails; decode the full frame first, then resize with Pillow if available.
    ext = os.path.splitext(path)[1].lower()
    if ext in (".heic", ".heif"):
        raw_tmp = tmp + ".raw.jpg"
        cmd = [
            "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
            "-i", path, "-frames:v", "1", "-update", "1", "-q:v", "2", raw_tmp,
        ]
        try:
            r = subprocess.run(cmd, capture_output=True, timeout=60, creationflags=NO_WINDOW)
            if r.returncode == 0 and os.path.isfile(raw_tmp) and os.path.getsize(raw_tmp) > 0:
                if PIL_AVAILABLE and _build_img_thumb_pillow(raw_tmp, tmp, width):
                    try:
                        os.remove(raw_tmp)
                    except OSError:
                        pass
                    return True
                os.replace(raw_tmp, tmp)
                return True
        except Exception:
            pass
        if os.path.exists(raw_tmp):
            try:
                os.remove(raw_tmp)
            except OSError:
                pass
        return False

    vf = "scale='min(iw,%d)':-2" % int(width)
    cmd = [
        "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
        "-i", path, "-frames:v", "1", "-update", "1", "-vf", vf, "-q:v", "3", tmp,
    ]
    try:
        r = subprocess.run(cmd, capture_output=True, timeout=60, creationflags=NO_WINDOW)
        return r.returncode == 0 and os.path.isfile(tmp) and os.path.getsize(tmp) > 0
    except Exception:
        return False


def _build_img_thumb_pillow(path, tmp, width):
    if not PIL_AVAILABLE:
        return False
    try:
        with Image.open(path) as im:
            im = ImageOps.exif_transpose(im)
            if im.mode in ("RGBA", "LA", "PA") or (im.mode == "P" and "transparency" in im.info):
                rgba = im.convert("RGBA")
                bg = Image.new("RGBA", rgba.size, (13, 16, 23, 255))
                bg.alpha_composite(rgba)
                im = bg.convert("RGB")
            elif im.mode != "RGB":
                im = im.convert("RGB")
            im.thumbnail((int(width), int(width) * 2), Image.Resampling.LANCZOS)
            im.save(tmp, format="JPEG", quality=82, optimize=True)
        return os.path.isfile(tmp) and os.path.getsize(tmp) > 0
    except Exception:
        return False


def build_img_thumb(path, width=480):
    bw = _bucket_width(width)
    dest = img_thumb_cache_path(path, bw)
    if os.path.isfile(dest) and os.path.getsize(dest) > 0:
        with open(dest, "rb") as f:
            return f.read()
    ext = os.path.splitext(path)[1].lower()
    with IMG_THUMB_SEM:
        if os.path.isfile(dest) and os.path.getsize(dest) > 0:
            with open(dest, "rb") as f:
                return f.read()
        tmp = dest + ".part_%d.jpg" % threading.get_ident()
        ok = False
        if ext in (".heic", ".heif"):
            ok = _build_img_thumb_ffmpeg(path, tmp, bw)
            if not ok:
                ok = _build_img_thumb_pillow(path, tmp, bw)
        else:
            ok = _build_img_thumb_pillow(path, tmp, bw)
            if not ok:
                ok = _build_img_thumb_ffmpeg(path, tmp, bw)
        if not ok:
            if os.path.exists(tmp):
                try:
                    os.remove(tmp)
                except OSError:
                    pass
            return None
        with IMG_THUMB_LOCK:
            try:
                if os.path.exists(dest):
                    os.remove(dest)
                os.replace(tmp, dest)
            except OSError:
                pass
        with open(dest, "rb") as f:
            return f.read()


# ---------------- 目录索引（Gzip + ETag 内存缓存） ----------------
def get_catalog_payload():
    """解析 目录总览.html 并返回 (etag, raw_json_bytes, gzip_bytes)"""
    if not os.path.isfile(OVERVIEW_PATH):
        raise FileNotFoundError("目录总览.html 不存在")
    st = os.stat(OVERVIEW_PATH)
    key = (st.st_mtime_ns, st.st_size)
    with CATALOG_LOCK:
        if CATALOG_CACHE["key"] == key and CATALOG_CACHE["raw"]:
            return CATALOG_CACHE["etag"], CATALOG_CACHE["raw"], CATALOG_CACHE["gz"]
    with OVERVIEW_LOCK:
        with open(OVERVIEW_PATH, "r", encoding="utf-8") as f:
            html = f.read()
    m_data = re.search(r"const DATA = (\[.*?\]);", html)
    m_tree = re.search(r"const TREE = (\{.*?\});", html)
    if not m_data or not m_tree:
        raise ValueError("无法解析 目录总览.html 中的 DATA/TREE")
    data = json.loads(m_data.group(1))
    tree = json.loads(m_tree.group(1))
    total_cols = len(data)
    total_subs = sum(len(c.get("children", [])) for c in data)
    total_vids = sum(int(c.get("vids", 0)) for c in data)
    total_imgs = sum(int(c.get("imgs", 0)) for c in data)
    total_other = sum(int(c.get("other", 0)) for c in data)
    total_size = sum(int(c.get("size", 0)) for c in data)
    payload = {
        "ok": True,
        "version": 9,
        "generated_at": int(time.time() * 1000),
        "stats": {
            "cols": total_cols,
            "subs": total_subs,
            "vids": total_vids,
            "imgs": total_imgs,
            "other": total_other,
            "size": total_size,
            "size_str": fmt_size(total_size),
        },
        "groups": GROUPS_DEF,
        "tree": tree,
        "data": data,
    }
    raw = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    gz = gzip.compress(raw, compresslevel=6)
    etag = '"cat-%s"' % hashlib.sha1(raw).hexdigest()[:16]
    with CATALOG_LOCK:
        CATALOG_CACHE["key"] = key
        CATALOG_CACHE["etag"] = etag
        CATALOG_CACHE["raw"] = raw
        CATALOG_CACHE["gz"] = gz
    return etag, raw, gz


# ---------------- 3x3 预览画廊解析 ----------------
def parse_gallery_html(ap):
    with open(ap, "r", encoding="utf-8", errors="replace") as f:
        text = f.read()
    m_title = re.search(r"<h1[^>]*>(.*?)</h1>", text, re.S)
    title = html_mod.unescape(re.sub(r"<[^>]+>", "", m_title.group(1))).strip() if m_title else os.path.basename(os.path.dirname(os.path.dirname(ap)))
    m_items = re.search(r"const ITEMS = (\[.*?\]);", text, re.S)
    if not m_items:
        raise ValueError("画廊文件不包含 ITEMS 数据")
    raw_items = json.loads(m_items.group(1))
    gal_dir = os.path.dirname(ap)
    col_dir = os.path.dirname(gal_dir)
    items = []
    for it in raw_items:
        if not isinstance(it, dict):
            continue
        name = str(it.get("name", ""))
        thumb = str(it.get("thumb", ""))
        thumb_abs = os.path.join(gal_dir, thumb) if thumb else ""
        thumb_rel = _rel_slash(thumb_abs) if thumb_abs and os.path.isfile(thumb_abs) else ""
        vid_abs = os.path.join(col_dir, name) if name else ""
        video_rel = _rel_slash(vid_abs) if vid_abs and os.path.isfile(vid_abs) else ""
        items.append({
            "name": name,
            "thumb_rel": thumb_rel,
            "video_rel": video_rel,
            "video_exists": bool(video_rel),
            "duration": float(it.get("duration") or 0),
            "duration_str": str(it.get("duration_str") or ""),
            "width": int(it.get("width") or 0),
            "height": int(it.get("height") or 0),
            "res": str(it.get("res") or ""),
            "size": int(it.get("size") or 0),
            "size_str": str(it.get("size_str") or ""),
        })
    return {
        "ok": True,
        "title": title,
        "gallery_rel": _rel_slash(ap),
        "collection_rel": _rel_slash(col_dir),
        "items": items,
    }


def render_pair_page():
    info = get_auth_info()
    pin = info["pin"]
    sid = info["server_id"]
    hostname = socket.gethostname()
    ips = get_lan_ips()
    primary_ip = ips[0]
    pair_uri = "avpocket://pair?host=%s&port=%d&pin=%s&name=%s&sid=%s" % (
        urllib.parse.quote(primary_ip),
        PORT,
        pin,
        urllib.parse.quote(hostname),
        urllib.parse.quote(sid),
    )
    pair_qr = _qr_svg.make_qr_svg(pair_uri, box_size=5, border=3) if _qr_svg else "<p>二维码模块缺失</p>"
    apk_exists = os.path.isfile(APK_PATH)
    apk_url = "http://%s:%d/apk?pin=%s" % (primary_ip, PORT, pin)
    apk_size_str = fmt_size(os.path.getsize(APK_PATH)) if apk_exists else ""
    apk_qr = _qr_svg.make_qr_svg(apk_url, box_size=5, border=3) if (_qr_svg and apk_exists) else ""

    ip_badges = "".join('<span class="pill">%s:%d</span>' % (html_mod.escape(ip), PORT) for ip in ips)

    device_rows = []
    for tok, meta in info["tokens"].items():
        if not isinstance(meta, dict):
            meta = {}
        dname = html_mod.escape(str(meta.get("device_name") or "Android 设备"))
        tid = hashlib.sha1(tok.encode("utf-8")).hexdigest()[:12]
        last_ts = int(meta.get("last_used_at") or meta.get("created_at") or 0)
        last_str = time.strftime("%Y-%m-%d %H:%M", time.localtime(last_ts / 1000.0)) if last_ts else "未知"
        device_rows.append(
            '<div class="dev-row">'
            '<div><b>%s</b><div class="muted">ID: %s · 最近活跃: %s</div></div>'
            '<button class="btn-danger" onclick="revokeDevice(\'%s\')">吊销</button>'
            '</div>' % (dname, tid, last_str, tid)
        )
    devices_html = "".join(device_rows) if device_rows else '<div class="muted">暂无已配对设备</div>'

    apk_card = ""
    if apk_exists:
        apk_card = (
            '<div class="card">'
            '<h2>下载安装包 APK</h2>'
            '<div class="muted">手机浏览器扫码直接下载安装（%s）</div>'
            '<div class="qr-box">%s</div>'
            '<a class="btn-link" href="%s">直接下载 AV_Pocket.apk</a>'
            '</div>'
        ) % (html_mod.escape(apk_size_str), apk_qr, html_mod.escape(apk_url))
    else:
        apk_card = (
            '<div class="card">'
            '<h2>下载安装包 APK</h2>'
            '<div class="muted">尚未检测到 F:\\AV\\_工具\\AV_Pocket.apk，构建完成后此处会自动出现下载二维码。</div>'
            '</div>'
        )

    return """<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>AV Pocket · 手机配对</title>
<style>
  :root { --bg:#0d1017; --panel:#151a24; --card:#1a202d; --border:#283142; --text:#e8edf7; --muted:#8e9bb5; --accent:#5b8cff; --green:#2dd4bf; --danger:#ef4444; }
  * { box-sizing:border-box; }
  body { margin:0; font-family:"Segoe UI","Microsoft YaHei",sans-serif; background:var(--bg); color:var(--text); padding:28px 18px 60px; }
  .wrap { max-width:960px; margin:0 auto; }
  header { display:flex; flex-wrap:wrap; align-items:center; justify-content:space-between; gap:12px; margin-bottom:20px; }
  h1 { margin:0; font-size:22px; }
  h2 { margin:0 0 8px; font-size:16px; }
  .muted { color:var(--muted); font-size:13px; }
  .grid { display:grid; grid-template-columns:repeat(auto-fit, minmax(300px, 1fr)); gap:16px; margin-bottom:16px; }
  .card { background:var(--panel); border:1px solid var(--border); border-radius:14px; padding:20px; }
  .pin { font-size:38px; font-weight:800; letter-spacing:8px; color:var(--green); margin:12px 0; font-family:ui-monospace,Consolas,monospace; }
  .qr-box { background:#fff; padding:12px; border-radius:12px; display:inline-flex; margin:14px 0; }
  .qr-box svg { max-width:240px; height:auto; display:block; }
  .pills { display:flex; flex-wrap:wrap; gap:8px; margin-top:10px; }
  .pill { background:var(--card); border:1px solid var(--border); border-radius:999px; padding:5px 12px; font-size:12px; color:#dbeafe; }
  button, a.btn-link { background:var(--card); color:var(--text); border:1px solid var(--border); border-radius:8px; padding:9px 14px; font-size:13px; cursor:pointer; text-decoration:none; display:inline-block; }
  button:hover, a.btn-link:hover { border-color:var(--accent); }
  .btn-primary { background:var(--accent); border-color:var(--accent); color:#fff; font-weight:600; }
  .btn-danger { color:#fecaca; border-color:rgba(239,68,68,.5); }
  .dev-row { display:flex; align-items:center; justify-content:space-between; gap:12px; padding:12px 0; border-bottom:1px solid var(--border); }
  .dev-row:last-child { border-bottom:none; }
  .uri { font-size:11px; color:var(--muted); word-break:break-all; margin-top:8px; }
</style>
</head>
<body>
<div class="wrap">
  <header>
    <div>
      <h1>AV Pocket · 手机配对中心</h1>
      <div class="muted">主机：%s · 仅限本机（127.0.0.1）访问 · 请确保手机与电脑处于同一局域网 Wi-Fi</div>
    </div>
    <div>
      <button class="btn-primary" onclick="resetPin()">重新生成 PIN</button>
      <a class="btn-link" href="/">返回目录总览</a>
    </div>
  </header>

  <div class="card" style="margin-bottom:16px">
    <div class="muted">局域网连接地址</div>
    <div class="pills">%s</div>
    <div class="muted" style="margin-top:10px">6 位配对 PIN 码</div>
    <div class="pin">%s</div>
    <div class="muted">提示：若手机无法发现或连接电脑，请右键管理员运行 <b>F:\\AV\\_工具\\配置局域网防火墙.bat</b>（仅对专用网络放通 TCP 8765 和 UDP 8766）。</div>
  </div>

  <div class="grid">
    <div class="card">
      <h2>扫码配对 App</h2>
      <div class="muted">打开 AV Pocket App → 扫码配对，扫描下方二维码即可秒连</div>
      <div class="qr-box">%s</div>
      <div class="uri">%s</div>
    </div>
    %s
  </div>

  <div class="card">
    <h2>已配对设备</h2>
    %s
  </div>
</div>
<script>
function resetPin() {
  if (!confirm('重新生成 PIN 后，未配对的新设备需使用新 PIN（已配对设备仍保持有效）。确定？')) return;
  fetch('/api/auth/reset_pin', {method:'POST'}).then(r => r.json()).then(j => {
    if (j.ok) location.reload();
    else alert(j.error || '操作失败');
  });
}
function revokeDevice(id) {
  if (!confirm('吊销此设备的访问令牌？该设备需重新配对。')) return;
  fetch('/api/auth/revoke', {
    method:'POST',
    headers:{'Content-Type':'application/json'},
    body: JSON.stringify({id})
  }).then(r => r.json()).then(j => {
    if (j.ok) location.reload();
    else alert(j.error || '吊销失败');
  });
}
</script>
</body>
</html>""" % (
        html_mod.escape(hostname),
        ip_badges,
        html_mod.escape(pin),
        pair_qr,
        html_mod.escape(pair_uri),
        apk_card,
        devices_html,
    )


def _probe_play_streams(path):
    """返回 (format_name, [video codec...], [audio codec...])；失败抛异常"""
    r = subprocess.run(
        ["ffprobe", "-v", "error", "-show_entries", "format=format_name:stream=codec_type,codec_name",
         "-of", "json", path],
        capture_output=True, timeout=25, creationflags=NO_WINDOW)
    if r.returncode != 0:
        raise ValueError("ffprobe failed")
    j = json.loads(r.stdout.decode("utf-8", "ignore"))
    streams = j.get("streams") or []
    fmt = str((j.get("format") or {}).get("format_name") or "").lower()
    vcodecs = [str(s.get("codec_name") or "").lower() for s in streams if s.get("codec_type") == "video"]
    acodecs = [str(s.get("codec_name") or "").lower() for s in streams if s.get("codec_type") == "audio"]
    return fmt, vcodecs, acodecs


def get_web_play_info(path):
    """判断浏览器是否能直接网页播放该视频。
    依据真实封装与编码（不只看扩展名）：MP4/M4V/MOV 需 H.264/VP8/VP9/AV1 视频 + AAC/MP3/Opus/Vorbis/FLAC 音频；
    WebM 需 VP8/VP9/AV1 + Opus/Vorbis；其余封装或 HEVC/AC3/DTS 等交给系统默认播放器。"""
    ext = os.path.splitext(path)[1].lower()
    ext_label = ext.lstrip(".").upper() or "未知"
    base = {"ext": ext.lstrip("."), "vcodec": "", "acodec": "", "format": ""}
    if ext not in VIDEO_EXT or ext not in WEB_CONTAINER_EXT:
        return dict(base, web_playable=False, reason="封装格式 %s 不支持网页播放" % ext_label)
    ap = os.path.abspath(path)
    try:
        st = os.stat(ap)
        cache_key = os.path.normcase(ap)
    except OSError:
        return dict(base, web_playable=False, reason="无法读取视频文件信息")
    with PLAY_INFO_LOCK:
        ent = PLAY_INFO_CACHE.get(cache_key)
        if ent and ent[0] == st.st_mtime_ns and ent[1] == st.st_size:
            return dict(ent[2])
    result = dict(base)
    try:
        with PLAY_PROBE_SEM:
            fmt, vcodecs, acodecs = _probe_play_streams(ap)
        vcodec = vcodecs[0] if vcodecs else ""
        acodec = acodecs[0] if acodecs else ""
        result.update(format=fmt, vcodec=vcodec, acodec="/".join(acodecs))
        tokens = {t.strip() for t in fmt.split(",") if t.strip()}
        is_webm = ext == ".webm"
        if is_webm:
            container_ok = "webm" in tokens
            allowed_video = WEB_WEBM_VIDEO_CODECS
            allowed_audio = WEB_WEBM_AUDIO_CODECS
        else:
            container_ok = bool(tokens & {"mp4", "mov"})
            allowed_video = WEB_MP4_VIDEO_CODECS
            allowed_audio = WEB_MP4_AUDIO_CODECS
        if not container_ok:
            result.update(web_playable=False, reason="实际封装格式不支持网页播放")
        elif not vcodec:
            result.update(web_playable=False, reason="没有可播放的视频流")
        elif vcodec not in allowed_video:
            result.update(web_playable=False, reason="视频编码 %s 不支持网页播放" % vcodec.upper())
        elif any((not c) or (c not in allowed_audio) for c in acodecs):
            # 任一无编码信息或不支持的音轨都可能影响默认播放，保守交给系统播放器
            bad = next((c for c in acodecs if (not c) or (c not in allowed_audio)), "")
            result.update(web_playable=False, reason="音频编码 %s 不支持网页播放" % (bad.upper() or "未知"))
        else:
            result.update(web_playable=True, reason="")
    except Exception:
        result.update(web_playable=False, reason="无法读取视频编码信息")
    with PLAY_INFO_LOCK:
        if len(PLAY_INFO_CACHE) > 20000:
            PLAY_INFO_CACHE.clear()
        PLAY_INFO_CACHE[cache_key] = (st.st_mtime_ns, st.st_size, dict(result))
    return result


def guess_mime(path):
    ext = os.path.splitext(path)[1].lower()
    if ext in EXTRA_MIME:
        return EXTRA_MIME[ext]
    mt, _ = mimetypes.guess_type(path)
    return mt or "application/octet-stream"


class Handler(http.server.BaseHTTPRequestHandler):
    server_version = "AVHelper/3.0"

    def log_message(self, fmt, *args):
        pass  # 静默

    def _is_local_client(self):
        if FORCE_REMOTE_TEST:
            return False
        try:
            ip = self.client_address[0]
            return ip in ("127.0.0.1", "::1", "::ffff:127.0.0.1")
        except Exception:
            return False

    def _extract_token(self, q=None):
        auth = self.headers.get("Authorization", "")
        if auth.lower().startswith("bearer "):
            tok = auth[7:].strip()
            if tok:
                return tok
        if q is not None:
            arr = q.get("token")
            if arr and arr[0]:
                return arr[0].strip()
        return ""

    def _is_authenticated(self, q=None):
        if self._is_local_client():
            return True
        tok = self._extract_token(q)
        return verify_auth_token(tok)

    def _require_local(self):
        if not self._is_local_client():
            self._send({"ok": False, "error": "仅允许 PC 本机访问此接口"}, 403)
            return False
        return True

    def _require_auth(self, q=None):
        if not self._is_authenticated(q):
            self._send({"ok": False, "error": "未授权，请先配对"}, 401)
            return False
        return True

    def _cors_headers(self):
        self.send_header("Access-Control-Allow-Origin", "*")
        # 允许 file:// 页面（源为 null）访问本机服务：Chrome Private Network Access
        self.send_header("Access-Control-Allow-Private-Network", "true")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, HEAD, OPTIONS")

    def _send(self, obj, code=200, ctype="application/json; charset=utf-8", cache=None, extra_headers=None, head_only=False):
        body = obj if isinstance(obj, bytes) else json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self._cors_headers()
        self.send_header("Cache-Control", cache or "no-store")
        self.end_headers()
        if head_only:
            return
        try:
            self.wfile.write(body)
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
            pass

    def _send_file_stream(self, ap, ctype=None, head_only=False, extra_headers=None, cache=None):
        file_size = os.path.getsize(ap)
        mime = ctype or guess_mime(ap)
        rng = self.headers.get("Range")
        start = 0
        end = file_size - 1
        code = 200
        if rng and file_size > 0:
            m = re.match(r"bytes=(\d*)-(\d*)", rng.strip())
            if m:
                s_str, e_str = m.group(1), m.group(2)
                if s_str:
                    start = int(s_str)
                    end = int(e_str) if e_str else file_size - 1
                elif e_str:
                    # suffix range bytes=-N
                    length = int(e_str)
                    start = max(0, file_size - length)
                    end = file_size - 1
                if start >= file_size or end < start:
                    self.send_response(416)
                    self.send_header("Content-Range", "bytes */%d" % file_size)
                    self._cors_headers()
                    self.end_headers()
                    return
                end = min(end, file_size - 1)
                code = 206

        length = max(0, end - start + 1) if file_size > 0 else 0
        self.send_response(code)
        self.send_header("Content-Type", mime)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(length))
        if code == 206:
            self.send_header("Content-Range", "bytes %d-%d/%d" % (start, end, file_size))
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self._cors_headers()
        self.send_header("Cache-Control", cache or "no-store")
        self.end_headers()
        if head_only or length == 0:
            return
        chunk_sz = 512 * 1024
        try:
            with open(ap, "rb") as f:
                f.seek(start)
                remaining = length
                while remaining > 0:
                    buf = f.read(min(chunk_sz, remaining))
                    if not buf:
                        break
                    self.wfile.write(buf)
                    remaining -= len(buf)
        except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
            pass

    def _read_json_body(self):
        clen = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(clen) if clen > 0 else b"{}"
        return json.loads(raw.decode("utf-8"))

    def do_OPTIONS(self):
        self._send(b"", 204, "text/plain")

    def do_HEAD(self):
        return self._handle_get(head_only=True)

    def do_POST(self):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        try:
            # --- 公开局域网配对接口（带 IP 限速） ---
            if u.path == "/api/auth/pair":
                ip = self.client_address[0] if self.client_address else "unknown"
                if not check_pair_rate_limit(ip):
                    return self._send({"ok": False, "error": "尝试次数过多，请 1 分钟后再试"}, 429)
                payload = self._read_json_body()
                pin = str(payload.get("pin", "")).strip()
                device_name = str(payload.get("device_name") or "Android 设备").strip()
                if not verify_pin(pin):
                    record_pair_failure(ip)
                    return self._send({"ok": False, "error": "PIN 码不正确"}, 403)
                clear_pair_failures(ip)
                tok, sid = issue_auth_token(device_name)
                return self._send({
                    "ok": True,
                    "token": tok,
                    "server_id": sid,
                    "hostname": socket.gethostname(),
                    "port": PORT,
                })

            # --- 仅限本机的配对管理接口 ---
            if u.path == "/api/auth/reset_pin":
                if not self._require_local():
                    return
                new_pin = reset_auth_pin()
                return self._send({"ok": True, "pin": new_pin})

            if u.path == "/api/auth/revoke":
                if not self._require_local():
                    return
                payload = self._read_json_body()
                tid = str(payload.get("id") or payload.get("token") or "").strip()
                removed = revoke_auth_token(tid)
                return self._send({"ok": True, "removed": removed})

            # --- 以下 POST 接口要求本机或有效 Token ---
            if not self._require_auth(q):
                return

            if u.path == "/api/rename":
                payload = self._read_json_body()
                p = safe_path(payload.get("path", ""))
                new_name = payload.get("new_name", "")
                if is_protected_path(p):
                    return self._send({"ok": False, "error": "受保护路径禁止重命名"}, 403)
                if not os.path.isdir(p):
                    return self._send({"ok": False, "error": "文件夹不存在"}, 404)
                parent = os.path.dirname(p)
                if _norm_abs(parent) == ALLOW:
                    return self._send({"ok": False, "error": "顶层分类目录受保护，禁止重命名"}, 403)
                err = validate_folder_name(new_name)
                if err:
                    return self._send({"ok": False, "error": err}, 400)
                new_abs = os.path.abspath(os.path.join(parent, new_name))
                safe_path(new_abs)
                if os.path.dirname(new_abs) != parent:
                    return self._send({"ok": False, "error": "新名称无效"}, 400)
                old_rel = _rel_slash(p)
                new_rel = _rel_slash(new_abs)
                if new_abs == p:
                    return self._send({"ok": False, "error": "新名称与原名称相同"}, 400)
                same_only_case = os.path.normcase(new_abs) == os.path.normcase(p)
                if not same_only_case and os.path.exists(new_abs):
                    return self._send({"ok": False, "error": "目标名称已存在，请换一个名称"}, 409)
                tmp_name = None
                try:
                    if same_only_case:
                        tmp_name = p + ".ren_tmp_" + uuid.uuid4().hex[:10]
                        os.rename(p, tmp_name)
                        os.rename(tmp_name, new_abs)
                        tmp_name = None
                    else:
                        os.rename(p, new_abs)
                except OSError as e:
                    if tmp_name:
                        try:
                            os.rename(tmp_name, p)
                        except OSError:
                            pass
                    return self._send({"ok": False, "error": "重命名失败（文件夹或内部文件可能正在被占用）：%s" % e}, 409)
                try:
                    synced = sync_overview_after_rename(p, new_abs)
                except Exception as e:
                    try:
                        os.rename(new_abs, p)
                    except Exception:
                        pass
                    return self._send({"ok": False, "error": "同步目录数据失败，已尝试恢复原名称：%s" % e}, 500)
                try:
                    moved = rename_views_for_path(p, new_abs)
                except Exception:
                    moved = 0
                try:
                    rename_favorites_for_path(p, new_abs)
                except Exception:
                    pass
                return self._send({
                    "ok": True,
                    "action": "rename",
                    "old_path": p,
                    "new_path": new_abs,
                    "old_rel": old_rel,
                    "new_rel": new_rel,
                    "name": new_name,
                    "synced": synced,
                    "views_moved": moved,
                })
            if u.path == "/api/view":
                payload = self._read_json_body()
                p = safe_path(payload.get("path", ""))
                if is_protected_path(p):
                    return self._send({"ok": False, "error": "受保护路径不记录查看"}, 403)
                if not os.path.isfile(p):
                    return self._send({"ok": False, "error": "文件不存在"}, 404)
                rec = record_view(p)
                return self._send({
                    "ok": True,
                    "view_key": rec["key"],
                    "viewed_at": rec["last_viewed_at"],
                    "first_viewed_at": rec["first_viewed_at"],
                    "view_count": rec["view_count"],
                    "position_sec": rec.get("position_sec", 0),
                    "duration_sec": rec.get("duration_sec", 0),
                })
            if u.path == "/api/progress":
                payload = self._read_json_body()
                p = safe_path(payload.get("path", ""))
                if is_protected_path(p):
                    return self._send({"ok": False, "error": "受保护路径不记录进度"}, 403)
                if not os.path.isfile(p):
                    return self._send({"ok": False, "error": "文件不存在"}, 404)
                rec = record_progress(
                    p,
                    position_sec=payload.get("position_sec", 0),
                    duration_sec=payload.get("duration_sec", 0),
                    mark_viewed=bool(payload.get("mark_viewed", False)),
                )
                return self._send({"ok": True, "view_key": rec["key"], "record": rec})
            if u.path == "/api/views/delete":
                payload = self._read_json_body()
                key = payload.get("key") or payload.get("path") or ""
                clear_only = bool(payload.get("clear_progress_only", False))
                removed = delete_view_entry(key, clear_progress_only=clear_only)
                return self._send({"ok": True, "removed": removed})
            if u.path == "/api/favorites":
                payload = self._read_json_body()
                action = str(payload.get("action", "toggle")).strip().lower()
                bucket = str(payload.get("bucket", "files")).strip()
                key = str(payload.get("key", "")).strip()
                st, active = update_favorite(action, bucket, key)
                return self._send({"ok": True, "active": active, "favorites": st})
            if u.path == "/api/delete":
                payload = self._read_json_body()
                p = safe_path(payload.get("path", ""))
                permanent = bool(payload.get("permanent", False))
                if is_protected_path(p):
                    return self._send({"ok": False, "error": "受保护路径禁止删除"}, 403)
                if os.path.isdir(p):
                    if _norm_abs(os.path.dirname(p)) == ALLOW:
                        return self._send({"ok": False, "error": "顶层分类目录受保护，禁止整类删除"}, 403)
                    dir_count, dir_size = _dir_file_stats(p)
                    last_err = None
                    for attempt in range(3):
                        try:
                            if permanent:
                                shutil.rmtree(p)
                            else:
                                recycle_file(p)
                            last_err = None
                            break
                        except OSError as e:
                            last_err = e
                            if attempt < 2:
                                time.sleep(0.25)
                    if last_err is not None:
                        raise last_err
                    if os.path.exists(p):
                        raise OSError("文件夹删除未完成：%s" % p)
                    remove_views_for_path(p)
                    try:
                        remove_favorites_for_path(p)
                    except Exception:
                        pass
                    synced = sync_overview_after_dir_delete(p, os.path.basename(p))
                    return self._send({
                        "ok": True,
                        "action": "delete_dir",
                        "path": p,
                        "permanent": permanent,
                        "files": dir_count,
                        "size": dir_size,
                        "synced": synced,
                    })
                if not os.path.isfile(p):
                    return self._send({"ok": False, "error": "文件或文件夹不存在"}, 404)

                file_size = os.path.getsize(p)
                # 先计算缩略图缓存路径（依赖原文件的 stat）
                thumb_p = None
                if os.path.splitext(p)[1].lower() in VIDEO_EXT:
                    try:
                        thumb_p = thumb_cache_path(p)
                    except OSError:
                        thumb_p = None

                # Windows 边看边删时，流式句柄可能刚断开还未完全释放，短暂重试 3 次
                last_err = None
                for attempt in range(3):
                    try:
                        if permanent:
                            os.remove(p)
                        else:
                            recycle_file(p)
                        last_err = None
                        break
                    except OSError as e:
                        last_err = e
                        if attempt < 2:
                            time.sleep(0.25)
                if last_err is not None:
                    raise last_err

                if thumb_p and os.path.isfile(thumb_p):
                    try:
                        os.remove(thumb_p)
                    except OSError:
                        pass

                remove_views_for_path(p)
                try:
                    remove_favorites_for_path(p)
                except Exception:
                    pass
                synced = sync_overview_after_delete(p, file_size, os.path.basename(p))
                return self._send({
                    "ok": True,
                    "action": "delete",
                    "path": p,
                    "permanent": permanent,
                    "synced": synced,
                })
            return self._send({"ok": False, "error": "unknown endpoint"}, 404)
        except Exception as e:
            return self._send({"ok": False, "error": str(e)}, 400)

    def do_GET(self):
        return self._handle_get(head_only=False)

    def _handle_get(self, head_only=False):
        u = urllib.parse.urlparse(self.path)
        q = urllib.parse.parse_qs(u.query)
        try:
            # --- 公开探活接口 ---
            if u.path == "/api/ping":
                info = get_auth_info()
                is_local = self._is_local_client()
                authed = self._is_authenticated(q)
                resp = {
                    "ok": True,
                    "version": 9,
                    "server_id": info["server_id"],
                    "hostname": socket.gethostname(),
                    "port": PORT,
                    "features": SERVER_FEATURES,
                    "auth_required": not is_local,
                    "authenticated": authed,
                }
                if is_local or authed:
                    resp["root"] = ROOT
                    resp["page"] = "/" + PAGE
                return self._send(resp, head_only=head_only)

            # --- 仅限本机的配对中心与管理接口 ---
            if u.path == "/pair":
                if not self._require_local():
                    return
                body = render_pair_page().encode("utf-8")
                return self._send(body, 200, "text/html; charset=utf-8", head_only=head_only)

            if u.path == "/api/auth/info":
                if not self._require_local():
                    return
                info = get_auth_info()
                devices = []
                for tok, meta in info["tokens"].items():
                    if not isinstance(meta, dict):
                        meta = {}
                    devices.append({
                        "id": hashlib.sha1(tok.encode("utf-8")).hexdigest()[:12],
                        "device_name": meta.get("device_name", "Android 设备"),
                        "created_at": meta.get("created_at", 0),
                        "last_used_at": meta.get("last_used_at", 0),
                    })
                return self._send({
                    "ok": True,
                    "server_id": info["server_id"],
                    "hostname": socket.gethostname(),
                    "ips": get_lan_ips(),
                    "port": PORT,
                    "pin": info["pin"],
                    "apk_exists": os.path.isfile(APK_PATH),
                    "devices": devices,
                }, head_only=head_only)

            if u.path == "/apk":
                pin = (q.get("pin", [""])[0] or "").strip()
                allowed = self._is_local_client() or self._is_authenticated(q) or (pin and verify_pin(pin))
                if not allowed:
                    return self._send({"ok": False, "error": "需要有效 PIN 码或已配对令牌才能下载 APK"}, 401, head_only=head_only)
                if not os.path.isfile(APK_PATH):
                    return self._send({"ok": False, "error": "尚未生成 APK 安装包"}, 404, head_only=head_only)
                return self._send_file_stream(
                    APK_PATH,
                    ctype="application/vnd.android.package-archive",
                    head_only=head_only,
                    extra_headers={"Content-Disposition": 'attachment; filename="AV_Pocket.apk"'},
                )

            if u.path == "/api/quit":
                if not self._require_local():
                    return
                self._send({"ok": True, "action": "quit"}, head_only=head_only)
                threading.Timer(0.3, self.server.shutdown).start()
                return
            if u.path == "/api/open":
                if not self._require_local():
                    return
                p = safe_path(q.get("path", [""])[0])
                os.makedirs(p, exist_ok=True) if not os.path.isdir(p) else None
                run_detached(["explorer.exe", p])
                return self._send({"ok": True, "action": "open", "path": p}, head_only=head_only)
            if u.path == "/api/select":
                if not self._require_local():
                    return
                p = safe_path(q.get("path", [""])[0])
                run_detached(["explorer.exe", "/select,", p])
                return self._send({"ok": True, "action": "select", "path": p}, head_only=head_only)
            if u.path == "/api/run":
                if not self._require_local():
                    return
                p = safe_path(q.get("path", [""])[0])
                if not os.path.exists(p):
                    return self._send({"ok": False, "error": "文件或目录不存在：%s" % p}, 404, head_only=head_only)
                if os.path.isdir(p):
                    run_detached(["explorer.exe", p])
                    return self._send({"ok": True, "action": "run", "path": p}, head_only=head_only)
                else:
                    os.startfile(p)
                    resp = {"ok": True, "action": "run", "path": p}
                    try:
                        rec = record_view(p)
                        resp["view_key"] = rec["key"]
                        resp["viewed_at"] = rec["last_viewed_at"]
                        resp["first_viewed_at"] = rec["first_viewed_at"]
                        resp["view_count"] = rec["view_count"]
                    except Exception:
                        pass
                    return self._send(resp, head_only=head_only)
            if u.path == "/api/term":
                if not self._require_local():
                    return
                p = safe_path(q.get("path", [""])[0])
                d = p if os.path.isdir(p) else os.path.dirname(p)
                run_detached(["cmd.exe", "/c", "start", "", "cmd.exe", "/k", "cd /d \"%s\"" % d])
                return self._send({"ok": True, "action": "term", "path": d}, head_only=head_only)

            # --- 根路径跳转：仅本机直接跳转目录总览 ---
            if u.path in ("/", ""):
                if not self._is_local_client():
                    return self._send({
                        "ok": True,
                        "service": "AV Pocket Server",
                        "version": 9,
                        "message": "请使用 AV Pocket App 连接或在本机访问 /pair 获取配对二维码",
                    }, 200, head_only=head_only)
                self.send_response(302)
                self.send_header("Location", "/" + urllib.parse.quote(PAGE))
                self.end_headers()
                return

            # --- 以下接口要求本机或有效 Token ---
            if not self._require_auth(q):
                return

            if u.path == "/api/app/version":
                return self._send(get_app_version_info(), head_only=head_only)

            if u.path == "/api/catalog":
                etag, raw, gz = get_catalog_payload()
                inm = (self.headers.get("If-None-Match") or "").strip()
                if inm and inm == etag:
                    self.send_response(304)
                    self.send_header("ETag", etag)
                    self.send_header("Vary", "Accept-Encoding")
                    self._cors_headers()
                    self.end_headers()
                    return
                ae = (self.headers.get("Accept-Encoding") or "").lower()
                if "gzip" in ae:
                    return self._send(
                        gz, 200, "application/json; charset=utf-8",
                        cache="no-cache",
                        extra_headers={"ETag": etag, "Content-Encoding": "gzip", "Vary": "Accept-Encoding"},
                        head_only=head_only,
                    )
                return self._send(
                    raw, 200, "application/json; charset=utf-8",
                    cache="no-cache",
                    extra_headers={"ETag": etag, "Vary": "Accept-Encoding"},
                    head_only=head_only,
                )

            if u.path in ("/api/views", "/api/progress"):
                return self._send({
                    "ok": True,
                    "files": get_all_views(),
                    "server_time": int(time.time() * 1000),
                }, head_only=head_only)

            if u.path == "/api/favorites":
                return self._send({
                    "ok": True,
                    "favorites": get_all_favorites(),
                }, head_only=head_only)

            if u.path == "/api/gallery":
                href = q.get("href", [""])[0] or q.get("path", [""])[0]
                if not href:
                    return self._send({"ok": False, "error": "缺少 href 参数"}, 400, head_only=head_only)
                rel = urllib.parse.unquote(href)
                ap = safe_path(rel)
                if is_protected_path(ap):
                    return self._send({"ok": False, "error": "受保护路径禁止访问"}, 403, head_only=head_only)
                if not os.path.isfile(ap):
                    return self._send({"ok": False, "error": "画廊文件不存在"}, 404, head_only=head_only)
                return self._send(parse_gallery_html(ap), head_only=head_only)

            if u.path == "/api/thumb":
                p = safe_path(q.get("path", [""])[0])
                if is_protected_path(p):
                    return self._send({"ok": False, "error": "受保护路径禁止访问"}, 403, head_only=head_only)
                if not os.path.isfile(p):
                    return self._send({"ok": False, "error": "不是文件"}, 404, head_only=head_only)
                if os.path.splitext(p)[1].lower() not in VIDEO_EXT:
                    return self._send({"ok": False, "error": "非视频"}, 404, head_only=head_only)
                data = build_thumb(p)
                if not data:
                    return self._send({"ok": False, "error": "抽帧失败"}, 404, head_only=head_only)
                return self._send(data, 200, "image/jpeg",
                                  cache="public, max-age=604800, immutable",
                                  head_only=head_only)

            if u.path == "/api/imgthumb":
                p = safe_path(q.get("path", [""])[0])
                if is_protected_path(p):
                    return self._send({"ok": False, "error": "受保护路径禁止访问"}, 403, head_only=head_only)
                if not os.path.isfile(p):
                    return self._send({"ok": False, "error": "文件不存在"}, 404, head_only=head_only)
                ext = os.path.splitext(p)[1].lower()
                if ext not in IMAGE_EXT:
                    return self._send({"ok": False, "error": "非图片文件"}, 404, head_only=head_only)
                w = q.get("w", ["480"])[0]
                data = build_img_thumb(p, width=w)
                if not data:
                    return self._send({"ok": False, "error": "图片缩略图生成失败"}, 404, head_only=head_only)
                return self._send(data, 200, "image/jpeg",
                                  cache="public, max-age=604800, immutable",
                                  head_only=head_only)

            if u.path == "/api/media":
                p = safe_path(q.get("path", [""])[0])
                if is_protected_path(p):
                    return self._send({"ok": False, "error": "受保护路径禁止访问"}, 403, head_only=head_only)
                if not os.path.isfile(p):
                    return self._send({"ok": False, "error": "文件不存在"}, 404, head_only=head_only)
                return self._send_file_stream(p, head_only=head_only)

            if u.path == "/api/playinfo":
                p = safe_path(q.get("path", [""])[0])
                if is_protected_path(p):
                    return self._send({"ok": False, "error": "受保护路径禁止访问"}, 403, head_only=head_only)
                if not os.path.isfile(p):
                    return self._send({"ok": False, "error": "文件不存在"}, 404, head_only=head_only)
                if os.path.splitext(p)[1].lower() not in VIDEO_EXT:
                    return self._send({"ok": False, "error": "不是视频文件"}, 400, head_only=head_only)
                info = get_web_play_info(p)
                resp = {"ok": True, "path": p}
                resp.update(info)
                return self._send(resp, head_only=head_only)

            if u.path == "/api/list":
                p = safe_path(q.get("path", [""])[0])
                if is_protected_path(p):
                    return self._send({"ok": False, "error": "受保护路径禁止访问"}, 403, head_only=head_only)
                if not os.path.isdir(p):
                    return self._send({"ok": False, "error": "目录不存在"}, 404, head_only=head_only)
                excl = q.get("exclude", [])
                return self._send(scan_dir_details(p, excl), head_only=head_only)

            # 静态文件（仅限 F:\AV 内，且排除 _工具 和 av_pocket）
            rel = urllib.parse.unquote(u.path.lstrip("/"))
            ap = safe_path(os.path.join(ROOT, rel))
            if is_protected_path(ap):
                # 允许本机直接访问 目录总览.html
                if not (self._is_local_client() and os.path.normcase(os.path.abspath(ap)) == os.path.normcase(os.path.abspath(OVERVIEW_PATH))):
                    return self._send({"ok": False, "error": "受保护路径禁止访问"}, 403, head_only=head_only)
            if os.path.isfile(ap):
                return self._send_file_stream(ap, head_only=head_only)
            return self._send({"ok": False, "error": "not found"}, 404, head_only=head_only)
        except Exception as e:
            return self._send({"ok": False, "error": str(e)}, 400, head_only=head_only)


# ---------------- 应用版本信息（供 App 局域网检查更新） ----------------
def get_app_version_info():
    version = "1.0.0"
    build = 1
    notes = ""
    updated_at = 0

    if os.path.isfile(APP_VERSION_PATH):
        try:
            with open(APP_VERSION_PATH, "r", encoding="utf-8-sig") as f:
                obj = json.load(f)
            if isinstance(obj, dict):
                version = str(obj.get("version") or version).strip()
                build = int(obj.get("build") or build)
                notes = str(obj.get("notes") or "")
                updated_at = int(obj.get("updated_at") or 0)
        except Exception:
            pass
    else:
        pubspec = os.path.join(ROOT, "av_pocket", "pubspec.yaml")
        if os.path.isfile(pubspec):
            try:
                with open(pubspec, "r", encoding="utf-8") as f:
                    for line in f:
                        m = re.match(r"^version:\s*([0-9A-Za-z.\-]+)(?:\+(\d+))?", line.strip())
                        if m:
                            version = m.group(1)
                            if m.group(2):
                                build = int(m.group(2))
                            break
            except Exception:
                pass

    apk_available = os.path.isfile(APK_PATH)
    apk_size = os.path.getsize(APK_PATH) if apk_available else 0
    if apk_available and not updated_at:
        try:
            updated_at = int(os.path.getmtime(APK_PATH) * 1000)
        except OSError:
            pass
    return {
        "ok": True,
        "version": version,
        "build": build,
        "notes": notes,
        "updated_at": updated_at,
        "apk_available": apk_available,
        "apk_size": apk_size,
        "download_path": "/apk",
        "repo": "wacilimonster-source/luyiguan",
    }


# ---------------- UDP 局域网自动发现 ----------------
def start_udp_discovery():
    def _loop():
        sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
            sock.bind(("0.0.0.0", UDP_PORT))
            while True:
                try:
                    data, addr = sock.recvfrom(2048)
                except ConnectionResetError:
                    # Windows WSAECONNRESET (10054) on UDP sockets
                    continue
                except OSError:
                    time.sleep(0.2)
                    continue
                if b"AV_POCKET_DISCOVER" not in data:
                    continue
                try:
                    info = get_auth_info()
                    ips = get_lan_ips()
                    best = best_ip_for_peer(addr[0])
                    if best in ips:
                        ips.remove(best)
                    ips.insert(0, best)
                    reply = json.dumps({
                        "type": "av_pocket_server",
                        "server_id": info["server_id"],
                        "name": socket.gethostname(),
                        "ip": best,
                        "ips": ips,
                        "port": PORT,
                        "version": 9,
                        "requires_pin": True,
                    }, ensure_ascii=False).encode("utf-8")
                    sock.sendto(reply, addr)
                except Exception:
                    pass
        except Exception:
            pass
        finally:
            try:
                sock.close()
            except Exception:
                pass

    t = threading.Thread(target=_loop, daemon=True, name="AVPocketUDP")
    t.start()
    return t


def main():
    # 启动时确保配对配置存在
    info = get_auth_info()
    start_udp_discovery()
    socketserver.TCPServer.allow_reuse_address = True
    # 多线程：缩略图和视频流是重任务，需支持并发请求（否则浏览器并行加载会排队阻塞）
    class Server(socketserver.ThreadingTCPServer):
        daemon_threads = True
    with Server((HOST, PORT), Handler) as httpd:
        ips = get_lan_ips()
        print("AV 助手已启动： http://127.0.0.1:%d/" % PORT)
        print("局域网服务地址：", ", ".join("http://%s:%d/" % (ip, PORT) for ip in ips))
        print("手机配对页面： http://127.0.0.1:%d/pair   (PIN: %s)" % (PORT, info["pin"]))
        print("UDP 自动发现端口： %d" % UDP_PORT)
        print("资源根目录：", ROOT)
        print("缩略图缓存：", THUMB_DIR)
        print("按 Ctrl+C 退出")
        httpd.serve_forever()


if __name__ == "__main__":
    main()
