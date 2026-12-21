"""Safe Ren'Py .rpyc parser and engine version detector (no pickle.loads)."""

from __future__ import annotations

import io
import os
import pickletools
import re
import struct
import zlib
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Dict, Iterable, List, Optional, Tuple

RENPY_RPC2_MAGIC = b"RENPY RPC2"
RPC2_HEADER_SIZE = 46  # 10-byte magic + 3 * 12-byte slot descriptors
MAX_DECOMPRESSED_BYTES = 64 * 1024 * 1024  # 64 MiB zip-bomb cap

PY3_OPCODES = frozenset({
    "FRAME",
    "SHORT_BINUNICODE",
    "BINUNICODE8",
    "STACK_GLOBAL",
    "SHORT_BINBYTES",
    "BINBYTES",
    "BINBYTES8",
    "BYTEARRAY8",
    "MEMOIZE",
    "NEXT_BUFFER",
    "READONLY_BUFFER",
})

PY2_OPCODES = frozenset({
    "SHORT_BINSTRING",
    "BINSTRING",
    "STRING",
})

PY2_GLOBAL_MODULES = frozenset({"__builtin__", "copy_reg", "cPickle"})
PY3_GLOBAL_MODULES = frozenset({"builtins", "copyreg"})

_VERSION_TUPLE_RE = re.compile(
    r"version_tuple\s*=\s*\(\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)"
)
_VERSION_STR_RE = re.compile(
    r"""(?:^|\b)version\s*=\s*u?['"](\d+\.\d+\.\d+)""", re.MULTILINE
)
_SEMVER_RE = re.compile(r"\b(\d+\.\d+\.\d+)\b")
_SCRIPT_VERSION_RE = re.compile(r"^\s*(\d+)\s*$")
_LIB_PY_RE = re.compile(r"(?:^|/)lib/py([23])-[^/]+(?:/|$)")


class RpycError(Exception):
    """Raised on malformed or oversized .rpyc payloads when strict extraction is requested."""


class _OpaqueObject:
    """Placeholder for uninstantiated pickle globals/objects."""

    __slots__ = ("name",)

    def __init__(self, name: str = "object") -> None:
        self.name = name

    def __repr__(self) -> str:
        return f"<Opaque:{self.name}>"


_MARK = object()


@dataclass
class SafePickleResult:
    """Result of safe opcode-level pickle inspection."""

    value: Any = None
    protocol: Optional[int] = None
    py_major: Optional[int] = None
    opcodes: List[str] = field(default_factory=list)
    globals_seen: List[Tuple[str, str]] = field(default_factory=list)
    data_dict_version: Optional[int] = None
    error: Optional[str] = None


@dataclass
class RpycInfo:
    """Metadata extracted from an .rpyc file without executing pickle bytecode."""

    format: str  # "rpc2" | "legacy" | "unknown"
    slots: Dict[int, Tuple[int, int]] = field(default_factory=dict)
    script_version: Optional[int] = None
    py_major: Optional[int] = None
    engine_guess: str = "unknown"  # "8.x" | "7.x" | "unknown"
    protocol: Optional[int] = None
    error: Optional[str] = None


def safe_zlib_decompress(
    data: bytes, max_bytes: int = MAX_DECOMPRESSED_BYTES
) -> bytes:
    """Decompress zlib stream while enforcing a strict output byte limit."""
    if not data:
        raise RpycError("Empty compressed stream")
    decomp = zlib.decompressobj()
    chunks: List[bytes] = []
    total = 0
    pos = 0
    chunk_in = 64 * 1024

    try:
        while pos < len(data) and not decomp.eof:
            piece = data[pos : pos + chunk_in]
            pos += len(piece)
            remaining = max_bytes - total
            out = decomp.decompress(piece, remaining + 1)
            total += len(out)
            if total > max_bytes:
                raise RpycError(
                    f"Decompressed size exceeds limit of {max_bytes} bytes"
                )
            if out:
                chunks.append(out)
        if not decomp.eof:
            remaining = max_bytes - total
            tail = decomp.flush(remaining + 1)
            total += len(tail)
            if total > max_bytes:
                raise RpycError(
                    f"Decompressed size exceeds limit of {max_bytes} bytes"
                )
            if tail:
                chunks.append(tail)
    except zlib.error as exc:
        raise RpycError(f"zlib decompression failed: {exc}") from exc

    return b"".join(chunks)


def _pop_mark(stack: List[Any]) -> List[Any]:
    for idx in range(len(stack) - 1, -1, -1):
        if stack[idx] is _MARK:
            items = stack[idx + 1 :]
            del stack[idx:]
            return items
    raise ValueError("MARK not found on pickle stack")


def _safe_setitem(target: Any, key: Any, value: Any) -> None:
    if isinstance(target, dict):
        try:
            target[key] = value
        except TypeError:
            pass


def safe_pickle_scan(
    payload: bytes,
    *,
    build_containers: bool = True,
    max_ops: int = 5_000_000,
) -> SafePickleResult:
    """Inspect a pickle stream using pickletools.genops without calling pickle.loads()."""
    result = SafePickleResult()
    stack: List[Any] = []
    memo: Dict[int, Any] = {}
    py2_hits = 0
    py3_hits = 0
    op_count = 0

    def _memo_set(idx: int, val: Any) -> None:
        memo[idx] = val

    try:
        for opcode, arg, _pos in pickletools.genops(io.BytesIO(payload)):
            op_count += 1
            if op_count > max_ops:
                result.error = f"Exceeded maximum opcode limit ({max_ops})"
                break

            name = opcode.name
            if len(result.opcodes) < 4096:
                result.opcodes.append(name)

            if name in PY3_OPCODES:
                py3_hits += 1
            elif name in PY2_OPCODES:
                py2_hits += 1

            if name == "PROTO":
                result.protocol = int(arg)
                if result.protocol >= 3:
                    py3_hits += 2
            elif name == "STOP":
                if stack:
                    result.value = stack.pop()
                break

            if not build_containers:
                if name == "GLOBAL" and isinstance(arg, str):
                    parts = arg.split(" ", 1)
                    if len(parts) == 2:
                        mod, sym = parts[0], parts[1]
                        result.globals_seen.append((mod, sym))
                        if mod in PY2_GLOBAL_MODULES:
                            py2_hits += 2
                        elif mod in PY3_GLOBAL_MODULES:
                            py3_hits += 2
                continue

            if name == "MARK":
                stack.append(_MARK)
            elif name == "POP":
                if stack:
                    stack.pop()
            elif name == "POP_MARK":
                _pop_mark(stack)
            elif name == "DUP":
                if stack:
                    stack.append(stack[-1])
            elif name == "NONE":
                stack.append(None)
            elif name == "NEWTRUE":
                stack.append(True)
            elif name == "NEWFALSE":
                stack.append(False)
            elif name in ("INT", "BININT", "BININT1", "BININT2", "LONG", "LONG1", "LONG4"):
                stack.append(arg)
            elif name in ("FLOAT", "BINFLOAT"):
                stack.append(arg)
            elif name in (
                "STRING",
                "BINSTRING",
                "SHORT_BINSTRING",
                "UNICODE",
                "BINUNICODE",
                "SHORT_BINUNICODE",
                "BINUNICODE8",
                "BYTES",
                "BINBYTES",
                "SHORT_BINBYTES",
                "BINBYTES8",
                "BYTEARRAY8",
            ):
                stack.append(arg)
            elif name == "EMPTY_LIST":
                stack.append([])
            elif name == "LIST":
                stack.append(_pop_mark(stack))
            elif name == "APPEND":
                val = stack.pop()
                if stack and isinstance(stack[-1], list):
                    stack[-1].append(val)
            elif name == "APPENDS":
                items = _pop_mark(stack)
                if stack and isinstance(stack[-1], list):
                    stack[-1].extend(items)
            elif name == "EMPTY_TUPLE":
                stack.append(())
            elif name == "TUPLE":
                stack.append(tuple(_pop_mark(stack)))
            elif name == "TUPLE1":
                a = stack.pop()
                stack.append((a,))
            elif name == "TUPLE2":
                b = stack.pop()
                a = stack.pop()
                stack.append((a, b))
            elif name == "TUPLE3":
                c = stack.pop()
                b = stack.pop()
                a = stack.pop()
                stack.append((a, b, c))
            elif name == "EMPTY_DICT":
                stack.append({})
            elif name == "DICT":
                items = _pop_mark(stack)
                d: Dict[Any, Any] = {}
                for i in range(0, len(items) - 1, 2):
                    _safe_setitem(d, items[i], items[i + 1])
                _maybe_capture_version(d, result)
                stack.append(d)
            elif name == "SETITEM":
                val = stack.pop()
                key = stack.pop()
                if stack:
                    _safe_setitem(stack[-1], key, val)
                    _maybe_capture_version_kv(key, val, result)
            elif name == "SETITEMS":
                items = _pop_mark(stack)
                if stack:
                    target = stack[-1]
                    for i in range(0, len(items) - 1, 2):
                        _safe_setitem(target, items[i], items[i + 1])
                        _maybe_capture_version_kv(items[i], items[i + 1], result)
            elif name == "EMPTY_SET":
                stack.append(set())
            elif name == "ADDITEMS":
                items = _pop_mark(stack)
                if stack and isinstance(stack[-1], set):
                    for item in items:
                        try:
                            stack[-1].add(item)
                        except TypeError:
                            pass
            elif name == "FROZENSET":
                items = _pop_mark(stack)
                try:
                    stack.append(frozenset(items))
                except TypeError:
                    stack.append(_OpaqueObject("frozenset"))
            elif name in ("PUT", "BINPUT", "LONG_BINPUT"):
                if stack:
                    _memo_set(int(arg), stack[-1])
            elif name == "MEMOIZE":
                if stack:
                    _memo_set(len(memo), stack[-1])
            elif name in ("GET", "BINGET", "LONG_BINGET"):
                stack.append(memo.get(int(arg), _OpaqueObject(f"memo:{arg}")))
            elif name == "GLOBAL":
                mod, sym = ("", "")
                if isinstance(arg, str) and " " in arg:
                    mod, sym = arg.split(" ", 1)
                result.globals_seen.append((mod, sym))
                if mod in PY2_GLOBAL_MODULES:
                    py2_hits += 2
                elif mod in PY3_GLOBAL_MODULES:
                    py3_hits += 2
                stack.append(_OpaqueObject(f"{mod}.{sym}"))
            elif name == "STACK_GLOBAL":
                sym = stack.pop() if stack else ""
                mod = stack.pop() if stack else ""
                mod_s = str(mod)
                sym_s = str(sym)
                result.globals_seen.append((mod_s, sym_s))
                if mod_s in PY2_GLOBAL_MODULES:
                    py2_hits += 2
                elif mod_s in PY3_GLOBAL_MODULES:
                    py3_hits += 2
                stack.append(_OpaqueObject(f"{mod_s}.{sym_s}"))
            elif name in ("INST", "OBJ"):
                _pop_mark(stack)
                stack.append(_OpaqueObject(name))
            elif name in ("REDUCE", "NEWOBJ"):
                if len(stack) >= 2:
                    stack.pop()
                    fn = stack.pop()
                    stack.append(_OpaqueObject(repr(fn)))
            elif name == "NEWOBJ_EX":
                if len(stack) >= 3:
                    stack.pop()
                    stack.pop()
                    cls = stack.pop()
                    stack.append(_OpaqueObject(repr(cls)))
            elif name == "BUILD":
                if len(stack) >= 2:
                    stack.pop()
            elif name == "BINPERSID":
                if stack:
                    pid = stack.pop()
                    stack.append(_OpaqueObject(f"persid:{pid}"))
            elif name in ("PERSID", "EXT1", "EXT2", "EXT4"):
                stack.append(_OpaqueObject(f"{name}:{arg}"))
            elif name in ("FRAME", "NEXT_BUFFER", "READONLY_BUFFER"):
                pass
    except Exception as exc:
        if result.error is None:
            result.error = f"pickle scan error: {exc}"

    if result.data_dict_version is None and isinstance(result.value, tuple) and result.value:
        head = result.value[0]
        if isinstance(head, dict):
            _maybe_capture_version(head, result)

    if py3_hits > 0 and py2_hits == 0:
        result.py_major = 3
    elif py2_hits > 0 and py3_hits == 0:
        result.py_major = 2
    elif py3_hits > py2_hits:
        result.py_major = 3
    elif py2_hits > py3_hits:
        result.py_major = 2

    return result


def _maybe_capture_version_kv(key: Any, val: Any, result: SafePickleResult) -> None:
    if result.data_dict_version is not None:
        return
    if key in ("version", b"version") and isinstance(val, int) and not isinstance(val, bool):
        result.data_dict_version = val


def _maybe_capture_version(d: Dict[Any, Any], result: SafePickleResult) -> None:
    if result.data_dict_version is not None:
        return
    for key in ("version", b"version"):
        if key in d and isinstance(d[key], int) and not isinstance(d[key], bool):
            result.data_dict_version = d[key]
            return


def parse_rpc2_slots(raw: bytes) -> Dict[int, Tuple[int, int]]:
    """Parse the 3 slot descriptors in a RENPY RPC2 header."""
    if len(raw) < RPC2_HEADER_SIZE or not raw.startswith(RENPY_RPC2_MAGIC):
        raise RpycError("Not a valid RENPY RPC2 header")
    slots: Dict[int, Tuple[int, int]] = {}
    for idx in range(3):
        offset = 10 + 12 * idx
        slot, start, length = struct.unpack_from("<III", raw, offset)
        if slot == 0:
            continue
        slots[slot] = (start, length)
    return slots


def extract_slot(
    raw: bytes,
    slot: int = 1,
    max_bytes: int = MAX_DECOMPRESSED_BYTES,
) -> Tuple[str, Dict[int, Tuple[int, int]], bytes]:
    """Extract and decompress a slot from RPC2 or legacy .rpyc bytes."""
    if raw.startswith(RENPY_RPC2_MAGIC):
        if len(raw) < RPC2_HEADER_SIZE:
            raise RpycError("Truncated RENPY RPC2 header")
        slots = parse_rpc2_slots(raw)
        if slot not in slots:
            raise RpycError(f"Slot {slot} is not present in RPC2 header")
        start, length = slots[slot]
        if start < RPC2_HEADER_SIZE or length == 0 or start + length > len(raw):
            raise RpycError(
                f"Invalid slot {slot} bounds: start={start}, length={length}, size={len(raw)}"
            )
        payload = safe_zlib_decompress(raw[start : start + length], max_bytes=max_bytes)
        return "rpc2", slots, payload

    if slot != 1:
        raise RpycError("Legacy .rpyc format only supports slot 1")
    payload = safe_zlib_decompress(raw, max_bytes=max_bytes)
    return "legacy", {1: (0, len(raw))}, payload


def inspect_rpyc_bytes(
    raw: bytes,
    *,
    max_bytes: int = MAX_DECOMPRESSED_BYTES,
) -> RpycInfo:
    """Safely inspect .rpyc bytes and return metadata without raising on corrupt input."""
    if not raw:
        return RpycInfo(format="unknown", error="Empty input")

    fmt = "rpc2" if raw.startswith(RENPY_RPC2_MAGIC) else "legacy"
    try:
        fmt, slots, payload = extract_slot(raw, slot=1, max_bytes=max_bytes)
    except RpycError as exc:
        slots = {}
        if fmt == "rpc2" and len(raw) >= RPC2_HEADER_SIZE:
            try:
                slots = parse_rpc2_slots(raw)
            except RpycError:
                pass
        return RpycInfo(format=fmt, slots=slots, error=str(exc))

    scan = safe_pickle_scan(payload)
    engine_guess = "unknown"
    if scan.py_major == 3:
        engine_guess = "8.x"
    elif scan.py_major == 2:
        engine_guess = "7.x"

    return RpycInfo(
        format=fmt,
        slots=slots,
        script_version=scan.data_dict_version,
        py_major=scan.py_major,
        engine_guess=engine_guess,
        protocol=scan.protocol,
        error=scan.error,
    )


def inspect_rpyc_file(
    path: Path | str,
    *,
    max_bytes: int = MAX_DECOMPRESSED_BYTES,
) -> RpycInfo:
    """Safely inspect an .rpyc file on disk."""
    p = Path(path)
    try:
        raw = p.read_bytes()
    except OSError as exc:
        return RpycInfo(format="unknown", error=str(exc))
    return inspect_rpyc_bytes(raw, max_bytes=max_bytes)


def extract_version_from_text_file(rel_path: str, text: str) -> Optional[str]:
    """Extract exact engine version from renpy/vc_version.py, renpy/__init__.py, or script_version.txt."""
    norm = rel_path.replace("\\", "/").lstrip("/")
    if norm.endswith("renpy/vc_version.py") or norm.endswith("renpy/__init__.py"):
        m = _VERSION_TUPLE_RE.search(text)
        if m:
            return f"{m.group(1)}.{m.group(2)}.{m.group(3)}"
        m2 = _VERSION_STR_RE.search(text)
        if m2:
            return m2.group(1)
    elif norm.endswith("script_version.txt"):
        m3 = _SEMVER_RE.search(text)
        if m3:
            return m3.group(1)
    return None


def detect_engine_version_from_entries(
    paths: Iterable[str],
    read_text: Optional[Any] = None,
    py_major_hint: Optional[int] = None,
) -> str:
    """Determine exact Ren'Py version or fallback ('8.x' / '7.x' / 'unknown') without guessing."""
    norm_paths = [p.replace("\\", "/").lstrip("/") for p in paths]
    priority_suffixes = ("renpy/vc_version.py", "renpy/__init__.py", "script_version.txt")

    if read_text is not None:
        for suffix in priority_suffixes:
            for p in norm_paths:
                if p == suffix or p.endswith("/" + suffix):
                    try:
                        content = read_text(p)
                    except Exception:
                        content = None
                    if content:
                        ver = extract_version_from_text_file(p, content)
                        if ver:
                            return ver

    py_from_lib: Optional[int] = None
    for p in norm_paths:
        m = _LIB_PY_RE.search(p)
        if m:
            py_from_lib = int(m.group(1))
            break

    py_major = py_major_hint if py_major_hint in (2, 3) else py_from_lib
    if py_major == 3:
        return "8.x"
    if py_major == 2:
        return "7.x"
    return "unknown"


def detect_engine_version_from_dir(root: Path | str, py_major_hint: Optional[int] = None) -> str:
    """Inspect an extracted game/SDK directory for exact Ren'Py version."""
    base = Path(root)
    rel_paths: List[str] = []
    for cur, _dirs, files in os.walk(base):
        for fname in files:
            full = Path(cur) / fname
            rel_paths.append(full.relative_to(base).as_posix())

    def _read(rel: str) -> Optional[str]:
        return (base / rel).read_text(encoding="utf-8", errors="replace")

    return detect_engine_version_from_entries(
        rel_paths, read_text=_read, py_major_hint=py_major_hint
    )


def main(argv: Optional[List[str]] = None) -> int:
    import argparse
    import json

    parser = argparse.ArgumentParser(description="Inspect a Ren'Py .rpyc file safely.")
    parser.add_argument("path", help="Path to .rpyc file")
    args = parser.parse_args(argv)

    info = inspect_rpyc_file(args.path)
    print(
        json.dumps(
            {
                "format": info.format,
                "slots": {str(k): list(v) for k, v in info.slots.items()},
                "script_version": info.script_version,
                "py_major": info.py_major,
                "engine_guess": info.engine_guess,
                "protocol": info.protocol,
                "error": info.error,
            },
            indent=2,
        )
    )
    return 0 if info.error is None else 1


if __name__ == "__main__":
    raise SystemExit(main())
