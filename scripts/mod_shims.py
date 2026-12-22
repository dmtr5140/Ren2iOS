#!/usr/bin/env python3
"""Bundle pure-Python mod libraries and PC/cloud compatibility shims into Ren'Py base/lib."""

from __future__ import annotations

import shutil
import subprocess
import sys
import zipfile
from pathlib import Path
from typing import Dict, Iterable, List

# Pure-Python PyPI packages commonly imported by Ren'Py mods (no binary/C extensions).
PY3_PURE_PACKAGES: List[str] = [
    "jmespath",
    "python-dateutil",
    "packaging",
    "tomli",
    "toml",
    "beautifulsoup4",
    "soupsieve",
    "tqdm",
    "colorama",
    "tabulate",
    "python-dotenv",
    "markdown",
    "pytz",
    "click",
    "attrs",
    "cattrs",
    "websocket-client",
    "httpx",
    "httpcore",
    "h11",
    "anyio",
    "sniffio",
    "pyparsing",
    "typing-extensions",
]

PY2_COMPAT_WHEELS: List[str] = [
    "toml",
    "colorama",
    "pytz",
]

# Shared Python 2.7 + 3.12 compatible proxy runtime for PC-only / AWS / SDK shims.
SHARED_RUNTIME_CODE = '''\
# -*- coding: utf-8 -*-
from __future__ import absolute_import
import sys
import types


class CompatProxy(object):
    """Permissive no-op object returned by stubbed SDKs/APIs."""

    def __init__(self, name="compat"):
        self._name = name

    def __call__(self, *args, **kwargs):
        return self

    def __getattr__(self, item):
        if item.startswith("__") and item.endswith("__"):
            raise AttributeError(item)
        return CompatProxy(self._name + "." + item)

    def __getitem__(self, key):
        return CompatProxy(self._name + "[]")

    def __setitem__(self, key, value):
        pass

    def __iter__(self):
        return iter(())

    def __len__(self):
        return 0

    def __bool__(self):
        return False

    __nonzero__ = __bool__

    def __enter__(self):
        return self

    def __exit__(self, *args):
        return False

    def __int__(self):
        return 0

    def __float__(self):
        return 0.0

    def __str__(self):
        return ""

    def __repr__(self):
        return "<Ren2iOSCompat:%s>" % self._name


class CompatModule(types.ModuleType):
    """Module subclass providing dynamic submodules and fallback attributes (Py2 + Py3)."""

    def __init__(self, name, attrs=None):
        super(CompatModule, self).__init__(name)
        self.__path__ = []
        self.__package__ = name
        if attrs:
            for k, v in attrs.items():
                setattr(self, k, v)

    def __getattr__(self, item):
        if item.startswith("__") and item.endswith("__"):
            raise AttributeError(item)
        full = self.__name__ + "." + item
        if full in sys.modules:
            return sys.modules[full]
        sub = CompatModule(full)
        sys.modules[full] = sub
        setattr(self, item, sub)
        return sub

    def __call__(self, *args, **kwargs):
        return CompatProxy(self.__name__)


def install_module(name, attrs=None):
    mod = CompatModule(name, attrs=attrs)
    sys.modules[name] = mod
    return mod
'''


def _shim_wrapper(body: str) -> str:
    return (
        "# -*- coding: utf-8 -*-\n"
        "from __future__ import absolute_import\n"
        "import _ren2ios_modshim as _shim\n\n"
        + body
    )


SHIM_MODULES: Dict[str, str] = {
    "boto3": _shim_wrapper('''
class _S3Client(_shim.CompatProxy):
    def upload_file(self, *args, **kwargs):
        return None
    def upload_fileobj(self, *args, **kwargs):
        return None
    def download_file(self, *args, **kwargs):
        return None
    def put_object(self, *args, **kwargs):
        return {"ResponseMetadata": {"HTTPStatusCode": 200}}
    def get_object(self, *args, **kwargs):
        return {}
    def list_objects_v2(self, *args, **kwargs):
        return {"Contents": [], "IsTruncated": False}
    def generate_presigned_url(self, *args, **kwargs):
        return ""

class Session(object):
    def __init__(self, *args, **kwargs):
        pass
    def client(self, service_name="s3", *args, **kwargs):
        return _S3Client("boto3." + str(service_name))
    def resource(self, service_name="s3", *args, **kwargs):
        return _S3Client("boto3.resource." + str(service_name))
    def get_available_regions(self, *args, **kwargs):
        return []

def client(service_name="s3", *args, **kwargs):
    return Session().client(service_name, *args, **kwargs)

def resource(service_name="s3", *args, **kwargs):
    return Session().resource(service_name, *args, **kwargs)

def setup_default_session(*args, **kwargs):
    return Session()

class TransferConfig(object):
    def __init__(self, *args, **kwargs):
        pass

class S3Transfer(object):
    def __init__(self, *args, **kwargs):
        pass
    def upload_file(self, *args, **kwargs):
        return None
    def download_file(self, *args, **kwargs):
        return None

class Boto3Error(Exception):
    pass

_s3_transfer = _shim.install_module("boto3.s3.transfer", {
    "TransferConfig": TransferConfig,
    "S3Transfer": S3Transfer,
})
_s3_mod = _shim.install_module("boto3.s3", {"transfer": _s3_transfer})
_session_mod = _shim.install_module("boto3.session", {"Session": Session})
_boto3_exc = _shim.install_module("boto3.exceptions", {"Boto3Error": Boto3Error})

_shim.install_module("boto3", {
    "Session": Session,
    "session": _session_mod,
    "s3": _s3_mod,
    "exceptions": _boto3_exc,
    "client": client,
    "resource": resource,
    "setup_default_session": setup_default_session,
})
'''),
    "botocore": _shim_wrapper('''
class BotoCoreError(Exception):
    pass

class ClientError(BotoCoreError):
    def __init__(self, error_response=None, operation_name="Operation"):
        self.response = error_response or {"Error": {"Code": "Offline", "Message": "Disabled on iOS"}}
        self.operation_name = operation_name
        super(ClientError, self).__init__(str(self.response))

class NoCredentialsError(BotoCoreError):
    pass

class PartialCredentialsError(BotoCoreError):
    pass

class EndpointConnectionError(BotoCoreError):
    pass

class ConnectTimeoutError(BotoCoreError):
    pass

class ReadTimeoutError(BotoCoreError):
    pass

class Config(object):
    def __init__(self, *args, **kwargs):
        pass

UNSIGNED = object()

_exceptions = _shim.install_module("botocore.exceptions", {
    "BotoCoreError": BotoCoreError,
    "ClientError": ClientError,
    "NoCredentialsError": NoCredentialsError,
    "PartialCredentialsError": PartialCredentialsError,
    "EndpointConnectionError": EndpointConnectionError,
    "ConnectTimeoutError": ConnectTimeoutError,
    "ReadTimeoutError": ReadTimeoutError,
})
_config = _shim.install_module("botocore.config", {"Config": Config})
_client = _shim.install_module("botocore.client", {"Config": Config, "UNSIGNED": UNSIGNED})

_shim.install_module("botocore", {
    "exceptions": _exceptions,
    "config": _config,
    "client": _client,
    "UNSIGNED": UNSIGNED,
})
'''),
    "s3transfer": _shim_wrapper('''
class TransferConfig(object):
    def __init__(self, *args, **kwargs):
        pass
class S3Transfer(object):
    def __init__(self, *args, **kwargs):
        pass
_shim.install_module("s3transfer", {"TransferConfig": TransferConfig, "S3Transfer": S3Transfer})
'''),
    "pypresence": _shim_wrapper('''
class PyPresenceException(Exception):
    pass
class InvalidID(PyPresenceException):
    pass
class InvalidPipe(PyPresenceException):
    pass
class DiscordNotFound(PyPresenceException):
    pass
class ResponseTimeout(PyPresenceException):
    pass
class ServerError(PyPresenceException):
    pass

class Presence(object):
    def __init__(self, *args, **kwargs):
        pass
    def connect(self, *args, **kwargs):
        return None
    def update(self, *args, **kwargs):
        return None
    def clear(self, *args, **kwargs):
        return None
    def close(self, *args, **kwargs):
        return None

class AioPresence(Presence):
    pass

class Client(Presence):
    pass

class AioClient(Presence):
    pass

_shim.install_module("pypresence", {
    "Presence": Presence,
    "AioPresence": AioPresence,
    "Client": Client,
    "AioClient": AioClient,
    "PyPresenceException": PyPresenceException,
    "InvalidID": InvalidID,
    "InvalidPipe": InvalidPipe,
    "DiscordNotFound": DiscordNotFound,
    "ResponseTimeout": ResponseTimeout,
    "ServerError": ServerError,
})
'''),
    "discord_rpc": _shim_wrapper('''
def initialize(*args, **kwargs):
    pass
def update_presence(*args, **kwargs):
    pass
def clear_presence(*args, **kwargs):
    pass
def shutdown(*args, **kwargs):
    pass
def run_callbacks(*args, **kwargs):
    pass
_shim.install_module("discord_rpc", {
    "initialize": initialize,
    "update_presence": update_presence,
    "clear_presence": clear_presence,
    "shutdown": shutdown,
    "run_callbacks": run_callbacks,
})
'''),
    "discord": _shim_wrapper('''
class Intents(object):
    def __init__(self, *args, **kwargs):
        pass
    @classmethod
    def default(cls):
        return cls()
    @classmethod
    def all(cls):
        return cls()
    @classmethod
    def none(cls):
        return cls()

class Activity(object):
    def __init__(self, *args, **kwargs):
        pass

class Game(object):
    def __init__(self, *args, **kwargs):
        pass

class Embed(object):
    def __init__(self, *args, **kwargs):
        pass
    def add_field(self, *args, **kwargs):
        return self
    def set_image(self, *args, **kwargs):
        return self
    def set_thumbnail(self, *args, **kwargs):
        return self
    def set_footer(self, *args, **kwargs):
        return self

class Client(_shim.CompatProxy):
    def event(self, fn):
        return fn
    def run(self, *args, **kwargs):
        pass

class SyncWebhook(_shim.CompatProxy):
    @classmethod
    def from_url(cls, *args, **kwargs):
        return cls("discord.SyncWebhook")

class Webhook(SyncWebhook):
    pass

_shim.install_module("discord", {
    "Intents": Intents,
    "Activity": Activity,
    "Game": Game,
    "Embed": Embed,
    "Client": Client,
    "SyncWebhook": SyncWebhook,
    "Webhook": Webhook,
})
'''),
    "steamworks": _shim_wrapper('''
class STEAMWORKS(object):
    def __init__(self, *args, **kwargs):
        pass
    def initialize(self):
        return False
    def unload(self):
        pass
    def __getattr__(self, item):
        return _shim.CompatProxy("steamworks." + item)
_shim.install_module("steamworks", {"STEAMWORKS": STEAMWORKS})
'''),
    "steam": _shim_wrapper('_shim.install_module("steam")'),
    "vdf": _shim_wrapper('''
def loads(s, *args, **kwargs):
    return {}
def load(fp, *args, **kwargs):
    return {}
def dumps(obj, *args, **kwargs):
    return ""
def dump(obj, fp, *args, **kwargs):
    pass
_shim.install_module("vdf", {"loads": loads, "load": load, "dumps": dumps, "dump": dump})
'''),
    "psutil": _shim_wrapper('''
class _Mem(object):
    total = 2 * 1024 * 1024 * 1024
    available = 1024 * 1024 * 1024
    percent = 50.0
    used = 1024 * 1024 * 1024
    free = 1024 * 1024 * 1024

class _Disk(object):
    total = 64 * 1024 * 1024 * 1024
    used = 16 * 1024 * 1024 * 1024
    free = 48 * 1024 * 1024 * 1024
    percent = 25.0

class Process(_shim.CompatProxy):
    pass

def virtual_memory():
    return _Mem()

def disk_usage(path="/"):
    return _Disk()

def cpu_count(logical=True):
    return 4

def cpu_percent(interval=None, percpu=False):
    return [10.0] * 4 if percpu else 10.0

def pid_exists(pid):
    return False

def process_iter(*args, **kwargs):
    return iter(())

_shim.install_module("psutil", {
    "Process": Process,
    "virtual_memory": virtual_memory,
    "disk_usage": disk_usage,
    "cpu_count": cpu_count,
    "cpu_percent": cpu_percent,
    "pid_exists": pid_exists,
    "process_iter": process_iter,
})
'''),
    "pyperclip": _shim_wrapper('''
_clipboard_buf = ""
def copy(text):
    global _clipboard_buf
    _clipboard_buf = str(text)
def paste():
    return _clipboard_buf
_shim.install_module("pyperclip", {"copy": copy, "paste": paste})
'''),
    "pyautogui": _shim_wrapper('''
FAILSAFE = False
def size():
    return (1920, 1080)
def position():
    return (0, 0)
_shim.install_module("pyautogui", {"FAILSAFE": FAILSAFE, "size": size, "position": position})
'''),
    "pydirectinput": _shim_wrapper('_shim.install_module("pydirectinput")'),
    "pynput": _shim_wrapper('_shim.install_module("pynput")'),
    "keyboard": _shim_wrapper('''
def is_pressed(*args, **kwargs):
    return False
def add_hotkey(*args, **kwargs):
    return None
def remove_hotkey(*args, **kwargs):
    return None
_shim.install_module("keyboard", {
    "is_pressed": is_pressed,
    "add_hotkey": add_hotkey,
    "remove_hotkey": remove_hotkey,
})
'''),
    "mouse": _shim_wrapper('''
def is_pressed(*args, **kwargs):
    return False
def get_position():
    return (0, 0)
_shim.install_module("mouse", {"is_pressed": is_pressed, "get_position": get_position})
'''),
    "playsound": _shim_wrapper('''
class PlaysoundException(Exception):
    pass
def playsound(*args, **kwargs):
    pass
_shim.install_module("playsound", {"playsound": playsound, "PlaysoundException": PlaysoundException})
'''),
    "winsound": _shim_wrapper('''
SND_FILENAME = 0x20000
SND_ASYNC = 0x0001
def PlaySound(*args, **kwargs):
    pass
def Beep(*args, **kwargs):
    pass
def MessageBeep(*args, **kwargs):
    pass
_shim.install_module("winsound", {
    "SND_FILENAME": SND_FILENAME,
    "SND_ASYNC": SND_ASYNC,
    "PlaySound": PlaySound,
    "Beep": Beep,
    "MessageBeep": MessageBeep,
})
'''),
    "win32api": _shim_wrapper('''
def GetSystemMetrics(nIndex=0):
    if nIndex == 0:
        return 1920
    if nIndex == 1:
        return 1080
    return 0
_shim.install_module("win32api", {"GetSystemMetrics": GetSystemMetrics})
'''),
    "win32con": _shim_wrapper('_shim.install_module("win32con")'),
    "win32gui": _shim_wrapper('_shim.install_module("win32gui")'),
    "win32process": _shim_wrapper('_shim.install_module("win32process")'),
    "win32clipboard": _shim_wrapper('_shim.install_module("win32clipboard")'),
    "win32com": _shim_wrapper('_shim.install_module("win32com")'),
    "pywintypes": _shim_wrapper('_shim.install_module("pywintypes")'),
    "msvcrt": _shim_wrapper('''
def kbhit():
    return False
def getch():
    return b""
_shim.install_module("msvcrt", {"kbhit": kbhit, "getch": getch})
'''),
    "tkinter": _shim_wrapper('''
class TclError(Exception):
    pass
_shim.install_module("tkinter", {"TclError": TclError})
'''),
    "Tkinter": _shim_wrapper('''
class TclError(Exception):
    pass
_shim.install_module("Tkinter", {"TclError": TclError})
'''),
    "sentry_sdk": _shim_wrapper('''
def init(*args, **kwargs):
    pass
def capture_exception(*args, **kwargs):
    return None
def capture_message(*args, **kwargs):
    return None
def set_user(*args, **kwargs):
    pass
def set_tag(*args, **kwargs):
    pass
_shim.install_module("sentry_sdk", {
    "init": init,
    "capture_exception": capture_exception,
    "capture_message": capture_message,
    "set_user": set_user,
    "set_tag": set_tag,
})
'''),
    "googletrans": _shim_wrapper('''
class _Translated(object):
    def __init__(self, text=""):
        self.text = text
        self.src = "en"
        self.dest = "en"
class Translator(object):
    def __init__(self, *args, **kwargs):
        pass
    def translate(self, text, dest="en", src="auto"):
        return _Translated(text)
_shim.install_module("googletrans", {"Translator": Translator})
'''),
    "deep_translator": _shim_wrapper('''
class _BaseTranslator(object):
    def __init__(self, source="auto", target="en", *args, **kwargs):
        self.source = source
        self.target = target
    def translate(self, text, *args, **kwargs):
        return text
_shim.install_module("deep_translator", {
    "GoogleTranslator": _BaseTranslator,
    "DeepL": _BaseTranslator,
    "YandexTranslator": _BaseTranslator,
})
'''),
    "PIL": _shim_wrapper('''
class _DummyImage(_shim.CompatProxy):
    size = (64, 64)
    width = 64
    height = 64
    mode = "RGBA"
    def copy(self):
        return self
    def convert(self, *args, **kwargs):
        return self
    def resize(self, sz, *args, **kwargs):
        img = _DummyImage("PIL.Image")
        if isinstance(sz, (tuple, list)) and len(sz) == 2:
            img.size = (int(sz[0]), int(sz[1]))
            img.width = img.size[0]
            img.height = img.size[1]
        return img
    def save(self, *args, **kwargs):
        pass

class ImageModule(object):
    Resampling = _shim.CompatProxy("PIL.Image.Resampling")
    LANCZOS = 1
    ANTIALIAS = 1
    BILINEAR = 2
    NEAREST = 0
    @staticmethod
    def open(*args, **kwargs):
        return _DummyImage("PIL.Image")
    @staticmethod
    def new(mode, size, color=0):
        img = _DummyImage("PIL.Image")
        img.mode = mode
        img.size = size
        return img
    @staticmethod
    def frombytes(mode, size, data):
        img = _DummyImage("PIL.Image")
        img.mode = mode
        img.size = size
        return img

_pil_image_mod = _shim.install_module("PIL.Image", {
    "Image": _DummyImage,
    "Resampling": ImageModule.Resampling,
    "LANCZOS": ImageModule.LANCZOS,
    "ANTIALIAS": ImageModule.ANTIALIAS,
    "BILINEAR": ImageModule.BILINEAR,
    "NEAREST": ImageModule.NEAREST,
    "open": ImageModule.open,
    "new": ImageModule.new,
    "frombytes": ImageModule.frombytes,
})

_shim.install_module("PIL", {
    "Image": _pil_image_mod,
    "ImageDraw": _shim.CompatProxy("PIL.ImageDraw"),
    "ImageFont": _shim.CompatProxy("PIL.ImageFont"),
    "ImageFilter": _shim.CompatProxy("PIL.ImageFilter"),
    "ImageEnhance": _shim.CompatProxy("PIL.ImageEnhance"),
    "ImageOps": _shim.CompatProxy("PIL.ImageOps"),
})
'''),
    "yaml": _shim_wrapper('''
import json

class YAMLError(Exception):
    pass

class SafeLoader(object):
    pass

class FullLoader(object):
    pass

Loader = SafeLoader

def safe_load(stream):
    text = stream.read() if hasattr(stream, "read") else str(stream)
    text = text.strip()
    if not text:
        return None
    try:
        return json.loads(text)
    except Exception:
        out = {}
        for raw_line in text.splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or ":" not in line:
                continue
            k, v = line.split(":", 1)
            out[k.strip()] = v.strip().strip("\\"'")
        return out

def load(stream, Loader=None):
    return safe_load(stream)

def safe_dump(data, stream=None, *args, **kwargs):
    dumped = json.dumps(data, indent=2)
    if stream is not None:
        stream.write(dumped)
        return None
    return dumped

def dump(data, stream=None, *args, **kwargs):
    return safe_dump(data, stream=stream)

_shim.install_module("yaml", {
    "YAMLError": YAMLError,
    "SafeLoader": SafeLoader,
    "FullLoader": FullLoader,
    "Loader": Loader,
    "safe_load": safe_load,
    "load": load,
    "safe_dump": safe_dump,
    "dump": dump,
})
'''),
    "notifypy": _shim_wrapper('_shim.install_module("notifypy")'),
    "plyer": _shim_wrapper('_shim.install_module("plyer")'),
    "screeninfo": _shim_wrapper('''
class Monitor(object):
    x = 0
    y = 0
    width = 1920
    height = 1080
    is_primary = True
def get_monitors():
    return [Monitor()]
_shim.install_module("screeninfo", {"Monitor": Monitor, "get_monitors": get_monitors})
'''),
    "mss": _shim_wrapper('_shim.install_module("mss")'),
    "pyscreenshot": _shim_wrapper('_shim.install_module("pyscreenshot")'),
}


def _existing_top_level_names(lib_dir: Path) -> set:
    names = set()
    if not lib_dir.exists():
        return names
    for item in lib_dir.iterdir():
        stem = item.name
        for suffix in (".py", ".pyc", ".pyo"):
            if stem.endswith(suffix):
                stem = stem[: -len(suffix)]
                break
        names.add(stem)
    return names


def _download_wheels(packages: Iterable[str], cache_dir: Path, *, py_tag: str) -> List[Path]:
    cache_dir.mkdir(parents=True, exist_ok=True)
    pkg_list = list(packages)
    if not pkg_list:
        return []
    cmd = [
        sys.executable,
        "-m",
        "pip",
        "download",
        "--dest",
        str(cache_dir),
        "--no-deps",
        "--only-binary=:all:",
        "--platform=any",
        "--python-version",
        py_tag,
        "--quiet",
        *pkg_list,
    ]
    res = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    if res.returncode != 0:
        print(f"[mod_libs] Warning: pip download exited with {res.returncode}: {res.stderr.strip()}")
    return sorted(cache_dir.glob("*.whl"))


def _extract_pure_wheels(wheels: List[Path], target_lib_dir: Path, existing: set) -> int:
    installed_count = 0
    for whl in wheels:
        with zipfile.ZipFile(whl, "r") as zf:
            top_dirs = {
                name.split("/", 1)[0]
                for name in zf.namelist()
                if name and not name.endswith(".dist-info/") and ".dist-info/" not in name and ".data/" not in name
            }
            if not top_dirs:
                continue
            # Do not overwrite built-in Ren'Py modules.
            if any(
                (name[:-3] if name.endswith(".py") else name) in existing
                for name in top_dirs
            ):
                continue
            for member in zf.infolist():
                if member.is_dir():
                    continue
                if ".dist-info/" in member.filename or ".data/" in member.filename:
                    continue
                if member.filename.endswith((".so", ".dylib", ".dll", ".pyd")):
                    continue
                dest = target_lib_dir / member.filename
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(zf.read(member.filename))
            existing.update(name[:-3] if name.endswith(".py") else name for name in top_dirs)
            installed_count += 1
    return installed_count


def install_mod_libs(base_lib_dir: Path, *, py_major: int, cache_root: Path | None = None) -> None:
    """Install pure-Python mod packages and compatibility shims into base/lib/pythonX.Y."""
    target_dir = base_lib_dir / ("python3.12" if py_major == 3 else "python2.7")
    if not target_dir.is_dir():
        raise RuntimeError(f"Expected Python stdlib dir missing: {target_dir}")

    existing = _existing_top_level_names(target_dir)

    if cache_root is None:
        cache_root = Path(__file__).resolve().parent.parent / ".cache" / "py_deps"

    if py_major == 3:
        wheel_cache = cache_root / "py312"
        wheels = _download_wheels(PY3_PURE_PACKAGES, wheel_cache, py_tag="312")
        cnt = _extract_pure_wheels(wheels, target_dir, existing)
        print(f"[mod_libs] Extracted {cnt} pure-Python 3.12 mod packages")
    else:
        wheel_cache = cache_root / "py27"
        wheels = _download_wheels(PY2_COMPAT_WHEELS, wheel_cache, py_tag="27")
        cnt = _extract_pure_wheels(wheels, target_dir, existing)
        print(f"[mod_libs] Extracted {cnt} pure-Python 2.7 mod packages")

    # Install shared shim helper & all PC/AWS/SDK compatibility shims (without overwriting real packages)
    runtime_path = target_dir / "_ren2ios_modshim.py"
    runtime_path.write_text(SHARED_RUNTIME_CODE, encoding="utf-8")

    shim_count = 0
    for mod_name, mod_code in SHIM_MODULES.items():
        if mod_name in existing:
            continue
        mod_file = target_dir / f"{mod_name}.py"
        mod_file.write_text(mod_code, encoding="utf-8")
        existing.add(mod_name)
        shim_count += 1

    print(f"[mod_libs] Installed {shim_count} mod compatibility shims into {target_dir}")
