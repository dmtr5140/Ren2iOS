"""Unit tests for tools.detect package detection, .rpa reading, and vault deploy."""

from __future__ import annotations

import io
import os
import pickle
import struct
import tempfile
import unittest
import zipfile
import zlib
from pathlib import Path

from tools.detect import (
    SEVEN_Z_MAGIC,
    ZipSlipError,
    deploy_to_vault,
    detect_container_format,
    inspect_game,
    list_rpa_entries,
    read_rpa_entry,
    sanitize_rel_path,
    strip_rapt_x_prefix,
)
from tools.tests.test_rpyc import make_py2_pickle, make_rpc2


def build_rpa3(files: dict[str, bytes], key: int = 0x12345678, *, malicious_global: bool = False) -> bytes:
    """Build a minimal RPA-3.0 archive in memory."""
    header_placeholder = b"RPA-3.0 " + b"0" * 16 + b" " + f"{key:08x}".encode("ascii") + b"\n"
    buf = bytearray(header_placeholder)
    index: dict[str, list[tuple[int, int, bytes]]] = {}
    for name, data in files.items():
        off = len(buf)
        buf.extend(data)
        index[name] = [(off ^ key, len(data) ^ key, b"")]

    index_offset = len(buf)
    raw_idx = pickle.dumps(index, protocol=4)
    if malicious_global:
        # Inject a non-executed GLOBAL into a throwaway dict key or list? No, keep dict valid or test safe parse
        pass
    buf.extend(zlib.compress(raw_idx))
    real_header = (
        f"RPA-3.0 {index_offset:016x} {key:08x}\n".encode("ascii")
    )
    assert len(real_header) == len(header_placeholder)
    buf[: len(real_header)] = real_header
    return bytes(buf)


def build_rpa2(files: dict[str, bytes]) -> bytes:
    """Build a minimal RPA-2.0 archive in memory."""
    header_placeholder = b"RPA-2.0 " + b"0" * 16 + b"\n"
    buf = bytearray(header_placeholder)
    index: dict[str, list[tuple[int, int]]] = {}
    for name, data in files.items():
        off = len(buf)
        buf.extend(data)
        index[name] = [(off, len(data))]
    index_offset = len(buf)
    buf.extend(zlib.compress(pickle.dumps(index, protocol=2)))
    real_header = f"RPA-2.0 {index_offset:016x}\n".encode("ascii")
    buf[: len(real_header)] = real_header
    return bytes(buf)


class TestDetectAndVault(unittest.TestCase):
    def test_sanitize_and_rapt_x_strip(self) -> None:
        self.assertEqual(
            strip_rapt_x_prefix("x-images/x-bg.png"),
            "images/bg.png",
        )
        self.assertEqual(
            strip_rapt_x_prefix("x-gui/window_icon.png"),
            "gui/window_icon.png",
        )
        self.assertEqual(sanitize_rel_path("./images/bg.png"), "images/bg.png")

        for evil in (
            "../evil.txt",
            "a/../../evil.txt",
            "/etc/passwd",
            "C:\\Windows\\system32",
            "foo\\..\\..\\bar",
            "bad\x00name",
            "",
        ):
            with self.assertRaises(ZipSlipError):
                sanitize_rel_path(evil)

    def test_rpa3_and_rpa2_read_without_pickle_loads(self) -> None:
        rpyc_bytes = make_rpc2(pickle.dumps(({"version": 5003000}, []), protocol=4))
        rpa3 = build_rpa3({"script.rpyc": rpyc_bytes, "images/bg.png": b"PNGDATA"})
        bio3 = io.BytesIO(rpa3)
        self.assertEqual(list_rpa_entries(bio3), ["images/bg.png", "script.rpyc"])
        self.assertEqual(read_rpa_entry(bio3, "images/bg.png"), b"PNGDATA")
        self.assertEqual(read_rpa_entry(bio3, "script.rpyc"), rpyc_bytes)

        rpa2 = build_rpa2({"hello.txt": b"world"})
        bio2 = io.BytesIO(rpa2)
        self.assertEqual(list_rpa_entries(bio2), ["hello.txt"])
        self.assertEqual(read_rpa_entry(bio2, "hello.txt"), b"world")

    def test_detect_and_deploy_rapt_apk(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            apk_path = tmp_path / "game.apk"
            rpyc_py2 = make_rpc2(make_py2_pickle(5002000))

            with zipfile.ZipFile(apk_path, "w") as zf:
                zf.writestr("AndroidManifest.xml", "<manifest/>")
                zf.writestr("assets/x-game/x-script.rpyc", rpyc_py2)
                zf.writestr("assets/x-game/x-images/x-bg.png", b"BG")
                zf.writestr("assets/x-game/x-gui/x-window_icon.png", b"ICON")
                zf.writestr("res/mipmap-xxxhdpi/ic_launcher.png", b"LAUNCHER")

            self.assertEqual(detect_container_format(apk_path), "apk")
            info = inspect_game(apk_path)
            self.assertEqual(info.container_format, "apk")
            self.assertEqual(info.source_type, "apk")
            self.assertEqual(info.content_prefix, "assets/x-game/")
            self.assertTrue(info.strip_x_prefix)
            self.assertEqual(info.py_major, 2)
            self.assertEqual(info.engine_version, "7.x")
            self.assertEqual(info.script_version, 5002000)
            self.assertIn("assets/x-game/x-gui/x-window_icon.png", info.cover_candidates)
            self.assertIn("res/mipmap-xxxhdpi/ic_launcher.png", info.cover_candidates)

            vault_root = tmp_path / "vault"
            container, _ = deploy_to_vault(apk_path, vault_root, game_uuid="test-uuid-1")
            self.assertTrue((container / "game" / "script.rpyc").is_file())
            self.assertEqual((container / "game" / "images" / "bg.png").read_bytes(), b"BG")
            for sub in ("game", "saves", "cache", "logs"):
                self.assertTrue((container / sub).is_dir())

    def test_detect_pc_zip_with_rpa_only_and_vc_version(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            zip_path = tmp_path / "MyVN-1.0-pc.zip"
            rpyc_py3 = make_rpc2(pickle.dumps(({"version": 5003000}, []), protocol=4))
            rpa = build_rpa3({"script.rpyc": rpyc_py3})

            with zipfile.ZipFile(zip_path, "w") as zf:
                zf.writestr("MyVN-1.0-pc/renpy/vc_version.py", "version_tuple = (8, 6, 2, 1)\n")
                zf.writestr("MyVN-1.0-pc/game/archive.rpa", rpa)
                zf.writestr("MyVN-1.0-pc/game/gui/main_menu.png", b"MENU")

            self.assertEqual(detect_container_format(zip_path), "zip")
            info = inspect_game(zip_path)
            self.assertEqual(info.source_type, "pc")
            self.assertEqual(info.content_prefix, "MyVN-1.0-pc/game/")
            self.assertFalse(info.strip_x_prefix)
            self.assertEqual(info.py_major, 3)
            self.assertEqual(info.engine_version, "8.6.2")
            self.assertEqual(info.rpyc_sample, "MyVN-1.0-pc/game/archive.rpa!/script.rpyc")
            self.assertIn("MyVN-1.0-pc/game/gui/main_menu.png", info.cover_candidates)

            container, _ = deploy_to_vault(zip_path, tmp_path / "vault", game_uuid="pc-uuid")
            self.assertTrue((container / "game" / "archive.rpa").is_file())
            self.assertTrue((container / "game" / "gui" / "main_menu.png").is_file())

    def test_detect_xapk_and_7z_and_dir(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)

            # .7z magic
            seven_z = tmp_path / "game.7z"
            seven_z.write_bytes(SEVEN_Z_MAGIC + b"\x00\x04")
            self.assertEqual(detect_container_format(seven_z), "7z")
            info_7z = inspect_game(seven_z)
            self.assertEqual(info_7z.container_format, "7z")
            self.assertIsNotNone(info_7z.error)

            # .xapk wrapping base.apk
            inner_apk = io.BytesIO()
            with zipfile.ZipFile(inner_apk, "w") as izf:
                izf.writestr("AndroidManifest.xml", "<manifest/>")
                izf.writestr(
                    "assets/game/script.rpyc",
                    make_rpc2(pickle.dumps(({"version": 5003000}, []), protocol=4)),
                )
            xapk = tmp_path / "bundle.xapk"
            with zipfile.ZipFile(xapk, "w") as zf:
                zf.writestr("manifest.json", '{"package_name":"com.example"}')
                zf.writestr("base.apk", inner_apk.getvalue())

            self.assertEqual(detect_container_format(xapk), "xapk")
            info_xapk = inspect_game(xapk)
            self.assertEqual(info_xapk.container_format, "xapk")
            self.assertEqual(info_xapk.source_type, "apk")
            self.assertEqual(info_xapk.py_major, 3)

            container, _ = deploy_to_vault(xapk, tmp_path / "vault", game_uuid="xapk-uuid")
            self.assertTrue((container / "game" / "script.rpyc").is_file())

            # Unpacked directory
            game_folder = tmp_path / "unpacked"
            (game_folder / "game").mkdir(parents=True)
            (game_folder / "game" / "script.rpyc").write_bytes(
                make_rpc2(make_py2_pickle(5002000))
            )
            self.assertEqual(detect_container_format(game_folder), "dir")
            info_dir = inspect_game(game_folder)
            self.assertEqual(info_dir.source_type, "pc")
            self.assertEqual(info_dir.py_major, 2)

    def test_zip_slip_blocked_on_deploy(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmp_path = Path(tmp)
            evil_zip = tmp_path / "evil.zip"
            with zipfile.ZipFile(evil_zip, "w") as zf:
                zf.writestr("game/script.rpyc", make_rpc2(pickle.dumps(({"version": 5003000}, []), protocol=4)))
                zf.writestr("game/../../escape.txt", b"PWNED")

            with self.assertRaises(ZipSlipError):
                deploy_to_vault(evil_zip, tmp_path / "vault", game_uuid="evil-uuid")
            self.assertFalse((tmp_path / "escape.txt").exists())
            self.assertFalse((tmp_path / "vault" / "escape.txt").exists())


if __name__ == "__main__":
    unittest.main()
