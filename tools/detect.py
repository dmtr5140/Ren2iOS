"""Game package detector, safe .rpa reader, and vault deployer for Ren2iOS."""

from __future__ import annotations

import io
import os
import re
import shutil
import uuid
import zipfile
from dataclasses import dataclass, field
from pathlib import Path
from typing import BinaryIO, Dict, Iterable, List, Optional, Tuple

from tools.rpyc import (
    MAX_DECOMPRESSED_BYTES,
    RpycError,
    RpycInfo,
    detect_engine_version_from_entries,
    inspect_rpyc_bytes,
    safe_pickle_scan,
    safe_zlib_decompress,
)

ZIP_MAGIC_PREFIXES = (b"PK\x03\x04", b"PK\x05\x06", b"PK\x07\x08")
SEVEN_Z_MAGIC = b"7z\xbc\xaf'\x1c"

COVER_CANDIDATES_EXACT = (
    "gui/window_icon.png",
    "gui/main_menu.png",
    "presplash.png",
)
_ANDROID_ICON_RE = re.compile(
    r"^(?:res/mipmap-[^/]+/ic_launcher[^/]*\.png|res/drawable[^/]*/icon\.png)$"
)


class DetectError(Exception):
    """Raised on unsupported container or archive errors."""


class ZipSlipError(DetectError):
    """Raised when an archive member attempts path traversal."""


@dataclass
class RpaEntry:
    """Single file entry inside a Ren'Py .rpa archive."""

    name: str
    offset: int
    length: int
    prefix: bytes = b""


@dataclass
class GameInspection:
    """Summary of a detected Ren'Py game package."""

    path: str
    container_format: str  # "apk" | "xapk" | "apks" | "zip" | "obb" | "7z" | "dir" | "unknown"
    source_type: str  # "apk" | "pc" | "unknown"
    content_prefix: str = ""
    strip_x_prefix: bool = False
    py_major: Optional[int] = None
    engine_version: str = "unknown"
    script_version: Optional[int] = None
    rpyc_sample: Optional[str] = None
    rpyc_info: Optional[RpycInfo] = None
    cover_candidates: List[str] = field(default_factory=list)
    error: Optional[str] = None


def sanitize_rel_path(rel_path: str) -> str:
    """Validate and normalize a relative archive path, rejecting Zip Slip attempts."""
    if not rel_path or "\x00" in rel_path:
        raise ZipSlipError(f"Empty or NUL-containing path: {rel_path!r}")
    if "\\" in rel_path:
        # Reject Windows traversal tricks or backslash-based escapes
        normalized_raw = rel_path.replace("\\", "/")
    else:
        normalized_raw = rel_path

    if normalized_raw.startswith("/") or re.match(r"^[A-Za-z]:", normalized_raw):
        raise ZipSlipError(f"Absolute path not allowed: {rel_path!r}")

    clean_parts: List[str] = []
    for part in normalized_raw.split("/"):
        if part in ("", "."):
            continue
        if part == "..":
            raise ZipSlipError(f"Path traversal ('..') detected: {rel_path!r}")
        clean_parts.append(part)

    if not clean_parts:
        raise ZipSlipError(f"Path resolves to empty: {rel_path!r}")
    return "/".join(clean_parts)


def strip_rapt_x_prefix(rel_path: str) -> str:
    """Strip leading 'x-' from every path segment (RAPT assets/x-game convention)."""
    parts = [p[2:] if p.startswith("x-") else p for p in rel_path.split("/") if p]
    return "/".join(parts)


def detect_container_format(path: Path | str) -> str:
    """Detect whether path is a directory, apk, xapk, apks, obb, zip, or 7z."""
    p = Path(path)
    if not p.exists():
        return "unknown"
    if p.is_dir():
        return "dir"

    try:
        with p.open("rb") as fh:
            magic = fh.read(8)
    except OSError:
        return "unknown"

    if magic.startswith(SEVEN_Z_MAGIC):
        return "7z"

    ext = p.suffix.lower()
    is_zip = magic[:4] in ZIP_MAGIC_PREFIXES or zipfile.is_zipfile(p)
    if not is_zip:
        if ext == ".7z":
            return "7z"
        return "unknown"

    if ext == ".obb":
        return "obb"

    try:
        with zipfile.ZipFile(p, "r") as zf:
            names = [n.replace("\\", "/") for n in zf.namelist()]
    except (zipfile.BadZipFile, OSError):
        return "unknown"

    name_set = set(names)
    has_android_manifest = "AndroidManifest.xml" in name_set
    has_assets_game = any(
        n.startswith("assets/x-game/") or n.startswith("assets/game/") for n in names
    )
    has_inner_apk = any(n.lower().endswith(".apk") for n in names)

    if ext == ".apk" or has_android_manifest or has_assets_game:
        return "apk"
    if ext == ".xapk" or ("manifest.json" in name_set and has_inner_apk):
        return "xapk"
    if ext == ".apks" or has_inner_apk:
        return "apks"
    return "zip"


def _decode_rpa_str(val: object) -> str:
    if isinstance(val, str):
        return val
    if isinstance(val, bytes):
        return val.decode("utf-8", errors="surrogateescape")
    return str(val)


def _decode_rpa_bytes(val: object) -> bytes:
    if isinstance(val, bytes):
        return val
    if isinstance(val, str):
        return val.encode("latin-1", errors="surrogateescape")
    return b""


def read_rpa_index(
    fp: BinaryIO,
    *,
    max_index_bytes: int = MAX_DECOMPRESSED_BYTES,
) -> Dict[str, List[RpaEntry]]:
    """Safely parse RPA-2.0 / RPA-3.0 / RPA-3.2 archive index without pickle.loads()."""
    fp.seek(0)
    header = fp.readline(256)
    if not header:
        raise DetectError("Empty .rpa file")

    header_str = header.decode("ascii", errors="replace").strip()
    parts = header_str.split()
    if not parts:
        raise DetectError("Invalid .rpa header")

    magic = parts[0]
    if magic == "RPA-3.0":
        if len(parts) < 3:
            raise DetectError(f"Malformed RPA-3.0 header: {header_str!r}")
        offset = int(parts[1], 16)
        key = int(parts[2], 16)
    elif magic == "RPA-3.2":
        if len(parts) < 4:
            raise DetectError(f"Malformed RPA-3.2 header: {header_str!r}")
        offset = int(parts[1], 16)
        key = int(parts[3], 16)
    elif magic == "RPA-2.0":
        if len(parts) < 2:
            raise DetectError(f"Malformed RPA-2.0 header: {header_str!r}")
        offset = int(parts[1], 16)
        key = 0
    else:
        raise DetectError(f"Unsupported .rpa format: {magic!r}")

    fp.seek(offset)
    compressed_index = fp.read()
    try:
        raw_index = safe_zlib_decompress(compressed_index, max_bytes=max_index_bytes)
    except RpycError as exc:
        raise DetectError(f"Failed to decompress .rpa index: {exc}") from exc

    scan = safe_pickle_scan(raw_index)
    if not isinstance(scan.value, dict):
        raise DetectError("RPA index did not decode to a dict")

    entries: Dict[str, List[RpaEntry]] = {}
    for raw_name, raw_chunks in scan.value.items():
        name = _decode_rpa_str(raw_name)
        if not isinstance(raw_chunks, (list, tuple)):
            continue
        parsed_chunks: List[RpaEntry] = []
        for item in raw_chunks:
            if not isinstance(item, (list, tuple)) or len(item) < 2:
                continue
            off = int(item[0]) ^ key
            length = int(item[1]) ^ key
            prefix = _decode_rpa_bytes(item[2]) if len(item) >= 3 else b""
            if off < 0 or length < 0:
                raise DetectError(f"Negative offset/length in RPA entry {name!r}")
            parsed_chunks.append(
                RpaEntry(name=name, offset=off, length=length, prefix=prefix)
            )
        if parsed_chunks:
            entries[name] = parsed_chunks
    return entries


def list_rpa_entries(fp: BinaryIO) -> List[str]:
    """Return sorted entry names in an .rpa archive."""
    return sorted(read_rpa_index(fp).keys())


def read_rpa_entry(
    fp: BinaryIO,
    entry_name: str,
    *,
    index: Optional[Dict[str, List[RpaEntry]]] = None,
    max_entry_bytes: int = MAX_DECOMPRESSED_BYTES,
) -> bytes:
    """Read a single entry from an .rpa archive."""
    idx = index if index is not None else read_rpa_index(fp)
    chunks = idx.get(entry_name)
    if not chunks:
        raise KeyError(f"Entry not found in .rpa: {entry_name!r}")

    out = bytearray()
    for chunk in chunks:
        if len(out) + chunk.length > max_entry_bytes:
            raise DetectError(
                f"RPA entry {entry_name!r} exceeds max size {max_entry_bytes}"
            )
        if chunk.prefix:
            out.extend(chunk.prefix)
        remaining = chunk.length - len(chunk.prefix)
        if remaining > 0:
            fp.seek(chunk.offset)
            data = fp.read(remaining)
            out.extend(data)
    return bytes(out)


def find_content_prefix(
    entries: Iterable[str],
    *,
    container_format: str = "zip",
) -> Tuple[str, str, bool]:
    """Locate the Ren'Py game/ directory prefix, source type ('apk'/'pc'), and RAPT strip_x flag."""
    norm = [e.replace("\\", "/").lstrip("/") for e in entries if not e.endswith("/")]

    if any(e.startswith("assets/x-game/") for e in norm):
        return "assets/x-game/", "apk", True
    if any(e.startswith("assets/game/") for e in norm):
        return "assets/game/", "apk", False

    source = "apk" if container_format == "apk" else "pc"

    if any(e.startswith("game/") for e in norm):
        return "game/", source, False

    # Look for <dir>/game/... (e.g. MyGame-1.0-pc/game/script.rpyc)
    game_prefixes: Dict[str, int] = {}
    for e in norm:
        idx = e.find("/game/")
        if idx != -1:
            pref = e[: idx + len("/game/")]
            # Score prefixes that actually contain .rpyc / .rpa / .rpy higher
            score = 1
            if e.endswith((".rpyc", ".rpa", ".rpy")):
                score = 10
            game_prefixes[pref] = game_prefixes.get(pref, 0) + score

    if game_prefixes:
        # Prefer highest score, breaking ties by shallowest depth
        best = max(
            game_prefixes.items(),
            key=lambda kv: (kv[1], -kv[0].count("/"), -len(kv[0])),
        )[0]
        return best, source, False

    if any(e.endswith((".rpyc", ".rpa")) for e in norm):
        return "", source, False

    return "", source, False


def _find_cover_candidates(entries: Iterable[str], content_prefix: str, strip_x: bool) -> List[str]:
    candidates: List[str] = []
    seen = set()

    # Exact priority order inside game dir
    rel_map: Dict[str, str] = {}
    for raw in entries:
        norm = raw.replace("\\", "/").lstrip("/")
        if norm.startswith(content_prefix):
            rel = norm[len(content_prefix) :]
            if strip_x:
                rel = strip_rapt_x_prefix(rel)
            rel_map[rel] = norm
        else:
            rel_map.setdefault(norm, norm)

    for target in COVER_CANDIDATES_EXACT:
        if target in rel_map and rel_map[target] not in seen:
            seen.add(rel_map[target])
            candidates.append(rel_map[target])

    for norm in sorted(entries):
        n = norm.replace("\\", "/").lstrip("/")
        if _ANDROID_ICON_RE.match(n) and n not in seen:
            seen.add(n)
            candidates.append(n)
    return candidates


def _inspect_entries_and_readers(
    path_str: str,
    container_format: str,
    entries: List[str],
    read_bytes,
    read_text,
) -> GameInspection:
    prefix, source_type, strip_x = find_content_prefix(
        entries, container_format=container_format
    )
    covers = _find_cover_candidates(entries, prefix, strip_x)

    rpyc_sample: Optional[str] = None
    rpyc_info: Optional[RpycInfo] = None

    # 1. Look for loose .rpyc under content prefix
    rpyc_candidates = [
        e
        for e in entries
        if e.startswith(prefix) and e.lower().endswith(".rpyc")
    ]
    # Prefer script.rpyc or options.rpyc if present, else first sorted
    rpyc_candidates.sort(
        key=lambda p: (0 if p.endswith(("script.rpyc", "x-script.rpyc")) else 1, p)
    )

    for cand in rpyc_candidates:
        try:
            data = read_bytes(cand)
            info = inspect_rpyc_bytes(data)
            rpyc_sample = cand
            rpyc_info = info
            if info.py_major is not None:
                break
        except Exception:
            continue

    # 2. If no loose .rpyc yielded py_major, peek inside .rpa archives
    if rpyc_info is None or rpyc_info.py_major is None:
        rpa_candidates = sorted(
            e for e in entries if e.startswith(prefix) and e.lower().endswith(".rpa")
        )
        for rpa_path in rpa_candidates:
            try:
                raw_rpa = read_bytes(rpa_path)
                bio = io.BytesIO(raw_rpa)
                idx = read_rpa_index(bio)
                inner_rpycs = sorted(k for k in idx if k.lower().endswith(".rpyc"))
                for inner in inner_rpycs:
                    rpyc_bytes = read_rpa_entry(bio, inner, index=idx)
                    info = inspect_rpyc_bytes(rpyc_bytes)
                    rpyc_sample = f"{rpa_path}!/{inner}"
                    rpyc_info = info
                    if info.py_major is not None:
                        break
                if rpyc_info is not None and rpyc_info.py_major is not None:
                    break
            except Exception:
                continue

    py_major = rpyc_info.py_major if rpyc_info else None
    script_ver = rpyc_info.script_version if rpyc_info else None
    engine_ver = detect_engine_version_from_entries(
        entries, read_text=read_text, py_major_hint=py_major
    )

    return GameInspection(
        path=path_str,
        container_format=container_format,
        source_type=source_type,
        content_prefix=prefix,
        strip_x_prefix=strip_x,
        py_major=py_major,
        engine_version=engine_ver,
        script_version=script_ver,
        rpyc_sample=rpyc_sample,
        rpyc_info=rpyc_info,
        cover_candidates=covers,
    )


def inspect_game(path: Path | str) -> GameInspection:
    """Inspect a game directory, .apk, .zip, .obb, .xapk, .apks, or .7z package."""
    p = Path(path)
    fmt = detect_container_format(p)
    if fmt == "unknown":
        return GameInspection(
            path=str(p),
            container_format="unknown",
            source_type="unknown",
            error=f"Unsupported or missing package: {p}",
        )
    if fmt == "7z":
        return GameInspection(
            path=str(p),
            container_format="7z",
            source_type="pc",
            error=".7z detected (supported on desktop only; extract to folder or .zip for iOS)",
        )

    if fmt == "dir":
        entries: List[str] = []
        for cur, _dirs, files in os.walk(p):
            for fname in files:
                full = Path(cur) / fname
                entries.append(full.relative_to(p).as_posix())
        entries.sort()

        def _dir_bytes(rel: str) -> bytes:
            return (p / rel).read_bytes()

        def _dir_text(rel: str) -> str:
            return (p / rel).read_text(encoding="utf-8", errors="replace")

        return _inspect_entries_and_readers(
            str(p), "dir", entries, _dir_bytes, _dir_text
        )

    # ZIP-based formats: zip, apk, obb, xapk, apks
    try:
        with zipfile.ZipFile(p, "r") as zf:
            names = [
                n.replace("\\", "/").lstrip("/")
                for n in zf.namelist()
                if not n.endswith("/")
            ]
            if fmt in ("xapk", "apks"):
                inner_apks = sorted(n for n in names if n.lower().endswith(".apk"))
                if inner_apks:
                    # Prefer base.apk if present
                    inner_apks.sort(
                        key=lambda n: (0 if n.endswith("base.apk") else 1, n)
                    )
                    apk_bytes = zf.read(inner_apks[0])
                    with zipfile.ZipFile(io.BytesIO(apk_bytes), "r") as inner_zf:
                        inner_names = [
                            n.replace("\\", "/").lstrip("/")
                            for n in inner_zf.namelist()
                            if not n.endswith("/")
                        ]
                        res = _inspect_entries_and_readers(
                            str(p),
                            fmt,
                            inner_names,
                            inner_zf.read,
                            lambda n: inner_zf.read(n).decode("utf-8", errors="replace"),
                        )
                        res.source_type = "apk"
                        return res

            return _inspect_entries_and_readers(
                str(p),
                fmt,
                names,
                zf.read,
                lambda n: zf.read(n).decode("utf-8", errors="replace"),
            )
    except (zipfile.BadZipFile, OSError) as exc:
        return GameInspection(
            path=str(p),
            container_format=fmt,
            source_type="unknown",
            error=f"Archive read error: {exc}",
        )


def _create_vault_skeleton(vault_root: Path, game_uuid: str) -> Tuple[Path, Path]:
    container = vault_root / game_uuid
    game_dir = container / "game"
    for sub in ("game", "saves", "cache", "logs"):
        (container / sub).mkdir(parents=True, exist_ok=True)
    return container, game_dir


def _safe_dest_path(game_dir: Path, rel_path: str) -> Path:
    clean = sanitize_rel_path(rel_path)
    dest = (game_dir / clean).resolve()
    base = game_dir.resolve()
    if dest != base and not dest.is_relative_to(base):
        raise ZipSlipError(f"Escapes game directory: {rel_path!r}")
    return dest


def _extract_zip_to_game_dir(
    zf: zipfile.ZipFile,
    game_dir: Path,
    content_prefix: str,
    strip_x: bool,
) -> int:
    count = 0
    for info in zf.infolist():
        if info.is_dir():
            continue
        raw_name = info.filename.replace("\\", "/")
        # Validate raw archive member path for Zip Slip first
        clean_member = sanitize_rel_path(raw_name)
        if content_prefix:
            if not clean_member.startswith(content_prefix):
                continue
            rel = clean_member[len(content_prefix) :]
        else:
            rel = clean_member

        if not rel:
            continue
        if strip_x:
            rel = strip_rapt_x_prefix(rel)
        dest = _safe_dest_path(game_dir, rel)
        dest.parent.mkdir(parents=True, exist_ok=True)
        with zf.open(info, "r") as src, dest.open("wb") as dst:
            shutil.copyfileobj(src, dst, length=128 * 1024)
        count += 1
    return count


def deploy_to_vault(
    src_path: Path | str,
    vault_root: Path | str,
    *,
    game_uuid: Optional[str] = None,
) -> Tuple[Path, GameInspection]:
    """Extract a game package into vault_root/<UUID>/game/ with Zip Slip protection."""
    src = Path(src_path)
    inspection = inspect_game(src)
    if inspection.container_format in ("unknown", "7z"):
        raise DetectError(inspection.error or f"Cannot deploy format {inspection.container_format}")

    gid = game_uuid or str(uuid.uuid4())
    container, game_dir = _create_vault_skeleton(Path(vault_root), gid)

    if inspection.container_format == "dir":
        prefix = inspection.content_prefix
        for cur, _dirs, files in os.walk(src):
            for fname in files:
                full = Path(cur) / fname
                rel_raw = full.relative_to(src).as_posix()
                clean = sanitize_rel_path(rel_raw)
                if prefix:
                    if not clean.startswith(prefix):
                        continue
                    rel = clean[len(prefix) :]
                else:
                    rel = clean
                if not rel:
                    continue
                if inspection.strip_x_prefix:
                    rel = strip_rapt_x_prefix(rel)
                dest = _safe_dest_path(game_dir, rel)
                dest.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(full, dest)
        return container, inspection

    with zipfile.ZipFile(src, "r") as zf:
        if inspection.container_format in ("xapk", "apks"):
            members = [m.replace("\\", "/") for m in zf.namelist() if not m.endswith("/")]
            inner_apks = sorted(m for m in members if m.lower().endswith(".apk"))
            if inner_apks:
                inner_apks.sort(key=lambda n: (0 if n.endswith("base.apk") else 1, n))
                apk_bytes = zf.read(inner_apks[0])
                with zipfile.ZipFile(io.BytesIO(apk_bytes), "r") as inner_zf:
                    inner_names = [
                        n.replace("\\", "/") for n in inner_zf.namelist() if not n.endswith("/")
                    ]
                    pref, _src, strip_x = find_content_prefix(
                        inner_names, container_format="apk"
                    )
                    _extract_zip_to_game_dir(inner_zf, game_dir, pref, strip_x)
                return container, inspection

        _extract_zip_to_game_dir(
            zf, game_dir, inspection.content_prefix, inspection.strip_x_prefix
        )

    return container, inspection


def main(argv: Optional[List[str]] = None) -> int:
    import argparse
    import json

    parser = argparse.ArgumentParser(description="Inspect or deploy a Ren'Py game package.")
    parser.add_argument("path", help="Path to .apk, .zip, .xapk, .7z, or game directory")
    parser.add_argument("--vault", help="Optional vault root directory to extract into")
    args = parser.parse_args(argv)

    info = inspect_game(args.path)
    out = {
        "path": info.path,
        "container_format": info.container_format,
        "source_type": info.source_type,
        "content_prefix": info.content_prefix,
        "strip_x_prefix": info.strip_x_prefix,
        "py_major": info.py_major,
        "engine_version": info.engine_version,
        "script_version": info.script_version,
        "rpyc_sample": info.rpyc_sample,
        "cover_candidates": info.cover_candidates,
        "error": info.error,
    }
    if args.vault:
        container, _ = deploy_to_vault(args.path, args.vault)
        out["deployed_container"] = str(container)

    print(json.dumps(out, indent=2))
    return 0 if info.error is None else 1


if __name__ == "__main__":
    raise SystemExit(main())
