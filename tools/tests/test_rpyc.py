"""Unit tests for tools.rpyc safe .rpyc parser and version detector."""

from __future__ import annotations

import hashlib
import pickle
import struct
import tempfile
import unittest
import zlib
from pathlib import Path

from tools.rpyc import (
    MAX_DECOMPRESSED_BYTES,
    RENPY_RPC2_MAGIC,
    RpycError,
    detect_engine_version_from_dir,
    detect_engine_version_from_entries,
    extract_slot,
    inspect_rpyc_bytes,
    inspect_rpyc_file,
    safe_zlib_decompress,
)


def make_rpc2(slot1_payload: bytes, *, slot2_payload: bytes | None = None, md5_tail: bool = True) -> bytes:
    """Build a valid RENPY RPC2 binary blob."""
    c1 = zlib.compress(slot1_payload)
    offset1 = 46
    descriptors = [
        struct.pack("<III", 1, offset1, len(c1)),
    ]
    body = bytearray(c1)
    if slot2_payload is not None:
        c2 = zlib.compress(slot2_payload)
        offset2 = 46 + len(body)
        descriptors.append(struct.pack("<III", 2, offset2, len(c2)))
        body.extend(c2)
    while len(descriptors) < 3:
        descriptors.append(struct.pack("<III", 0, 0, 0))
    header = RENPY_RPC2_MAGIC + b"".join(descriptors)
    blob = header + bytes(body)
    if md5_tail:
        blob += hashlib.md5(blob).digest()
    return blob


def make_py2_pickle(script_version: int = 5003000, *, use_builtin: bool = False) -> bytes:
    """Construct an authentic Python 2 protocol 2 pickle for (data_dict, stmts)."""
    # PROTO 2, MARK, EMPTY_DICT, BINPUT 0, MARK,
    # SHORT_BINSTRING 'version', BINPUT 1, INT/BININT4, SETITEMS,
    # EMPTY_LIST, BINPUT 2, [optional GLOBAL __builtin__ dict + REDUCE], TUPLE
    out = bytearray(b"\x80\x02")  # PROTO 2
    out.append(ord("("))  # MARK
    out.extend(b"}q\x00")  # EMPTY_DICT, BINPUT 0
    out.append(ord("("))  # MARK
    key = b"version"
    out.extend(b"U" + bytes([len(key)]) + key)  # SHORT_BINSTRING 'version'
    out.extend(b"q\x01")  # BINPUT 1
    out.extend(b"J" + struct.pack("<i", script_version))  # BININT
    out.append(ord("u"))  # SETITEMS
    out.extend(b"]q\x02")  # EMPTY_LIST, BINPUT 2
    if use_builtin:
        out.extend(b"c__builtin__\nset\n)R")  # GLOBAL __builtin__.set, EMPTY_TUPLE, REDUCE
        out.append(ord("a"))  # APPEND
    out.append(ord("t"))  # TUPLE
    out.append(ord("."))  # STOP
    return bytes(out)


class TestRpycParser(unittest.TestCase):
    def test_rpc2_py3_protocol4(self) -> None:
        payload = pickle.dumps(({"version": 5003000, "key": "abc"}, ["stmt"]), protocol=4)
        blob = make_rpc2(payload, slot2_payload=b"extra", md5_tail=True)

        info = inspect_rpyc_bytes(blob)
        self.assertEqual(info.format, "rpc2")
        self.assertEqual(info.script_version, 5003000)
        self.assertEqual(info.py_major, 3)
        self.assertEqual(info.engine_guess, "8.x")
        self.assertEqual(info.protocol, 4)
        self.assertIsNone(info.error)
        self.assertIn(1, info.slots)
        self.assertIn(2, info.slots)

    def test_rpc2_py2_short_binstring(self) -> None:
        payload = make_py2_pickle(5003000, use_builtin=True)
        blob = make_rpc2(payload, md5_tail=True)

        info = inspect_rpyc_bytes(blob)
        self.assertEqual(info.format, "rpc2")
        self.assertEqual(info.script_version, 5003000)
        self.assertEqual(info.py_major, 2)
        self.assertEqual(info.engine_guess, "7.x")
        self.assertEqual(info.protocol, 2)
        self.assertIsNone(info.error)

    def test_legacy_rpyc_py2(self) -> None:
        payload = make_py2_pickle(5002000)
        blob = zlib.compress(payload)

        info = inspect_rpyc_bytes(blob)
        self.assertEqual(info.format, "legacy")
        self.assertEqual(info.script_version, 5002000)
        self.assertEqual(info.py_major, 2)
        self.assertEqual(info.engine_guess, "7.x")
        self.assertIsNone(info.error)

        with self.assertRaises(RpycError):
            extract_slot(blob, slot=2)

    def test_out_of_order_slot_descriptor(self) -> None:
        payload = pickle.dumps(({"version": 5003001}, []), protocol=4)
        c1 = zlib.compress(payload)
        c2 = zlib.compress(b"slot2")
        # Place slot 2 in descriptor 0, slot 1 in descriptor 1
        d0 = struct.pack("<III", 2, 46, len(c2))
        d1 = struct.pack("<III", 1, 46 + len(c2), len(c1))
        d2 = struct.pack("<III", 0, 0, 0)
        blob = RENPY_RPC2_MAGIC + d0 + d1 + d2 + c2 + c1

        info = inspect_rpyc_bytes(blob)
        self.assertEqual(info.script_version, 5003001)
        self.assertEqual(info.py_major, 3)

    def test_no_pickle_loads_rce(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            pwn_marker = Path(tmp) / "pwned.txt"
            # Craft pickle containing posix.system / builtins.exec REDUCE + data_dict
            malicious = (
                b"\x80\x04\x95"
                + struct.pack("<Q", 0)  # placeholder replaced below
            )
            # Build clean malicious pickle via opcode bytes:
            # PROTO 4, MARK, EMPTY_DICT, SHORT_BINUNICODE 'version', BININT 5003000, SETITEM,
            # EMPTY_LIST, GLOBAL 'os\nsystem', SHORT_BINUNICODE 'touch ...', TUPLE1, REDUCE, APPEND, TUPLE, STOP
            cmd = f"touch {pwn_marker}".encode("utf-8")
            body = bytearray()
            body.extend(b"\x80\x04")  # PROTO 4
            body.append(ord("("))  # MARK
            body.extend(b"}")  # EMPTY_DICT
            body.extend(b"\x8c\x07version")  # SHORT_BINUNICODE 'version'
            body.extend(b"J" + struct.pack("<i", 5003000))  # BININT
            body.append(ord("s"))  # SETITEM
            body.extend(b"]")  # EMPTY_LIST
            body.extend(b"cos\nsystem\n")  # GLOBAL os.system
            assert len(cmd) < 255
            body.extend(b"\x8c" + bytes([len(cmd)]) + cmd)
            body.extend(b"\x85")  # TUPLE1
            body.append(ord("R"))  # REDUCE
            body.append(ord("a"))  # APPEND
            body.append(ord("t"))  # TUPLE
            body.append(ord("."))  # STOP

            blob = make_rpc2(bytes(body))
            info = inspect_rpyc_bytes(blob)
            self.assertFalse(pwn_marker.exists(), "pickle executed arbitrary code!")
            self.assertEqual(info.script_version, 5003000)
            self.assertEqual(info.py_major, 3)

    def test_corrupt_and_truncated_inputs_do_not_crash(self) -> None:
        for bad in (
            b"",
            b"RENPY RPC2",
            b"RENPY RPC2" + b"\x00" * 36,  # empty slot 1
            RENPY_RPC2_MAGIC + struct.pack("<III", 1, 9999, 10) + b"\x00" * 24,
            RENPY_RPC2_MAGIC + struct.pack("<III", 1, 46, 5) + b"\x00" * 24 + b"badzz",
            b"not-zlib-at-all",
        ):
            info = inspect_rpyc_bytes(bad)
            self.assertIsNotNone(info.error)

    def test_zip_bomb_protection(self) -> None:
        # Compress 65 MiB of zeros (~65 KiB compressed) and verify 64 MiB cap rejects it
        oversized_plain = b"\x00" * (MAX_DECOMPRESSED_BYTES + 1024 * 1024)
        compressed = zlib.compress(oversized_plain, level=9)
        with self.assertRaises(RpycError):
            safe_zlib_decompress(compressed, max_bytes=MAX_DECOMPRESSED_BYTES)

        blob = RENPY_RPC2_MAGIC + struct.pack("<III", 1, 46, len(compressed)) + struct.pack("<III", 0, 0, 0) * 2 + compressed
        info = inspect_rpyc_bytes(blob)
        self.assertIsNotNone(info.error)
        self.assertIn("exceeds limit", info.error or "")

    def test_inspect_file_on_disk(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "script.rpyc"
            p.write_bytes(make_rpc2(pickle.dumps(({"version": 5003000}, []), protocol=4)))
            info = inspect_rpyc_file(p)
            self.assertEqual(info.script_version, 5003000)
            self.assertEqual(info.py_major, 3)

            missing = inspect_rpyc_file(Path(tmp) / "missing.rpyc")
            self.assertIsNotNone(missing.error)

    def test_engine_version_detection(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "renpy").mkdir()
            (root / "renpy" / "vc_version.py").write_text(
                "version_tuple = (8, 6, 2, 26030101)\n", encoding="utf-8"
            )
            self.assertEqual(detect_engine_version_from_dir(root), "8.6.2")

        # Fallback to renpy/__init__.py and Python 2 u'...' vc_version.py
        ver = detect_engine_version_from_entries(
            ["renpy/__init__.py"],
            read_text=lambda _p: "version_tuple = (7, 8, 7, vc_version)\n",
        )
        self.assertEqual(ver, "7.8.7")
        ver_u = detect_engine_version_from_entries(
            ["renpy/vc_version.py"],
            read_text=lambda _p: "version = u'7.8.7.25031702'\n",
        )
        self.assertEqual(ver_u, "7.8.7")

        # Fallback to lib/py3-* or py_major_hint without guessing exact patch
        self.assertEqual(
            detect_engine_version_from_entries(["lib/py3-darwin-x86_64/python"]),
            "8.x",
        )
        self.assertEqual(
            detect_engine_version_from_entries(["lib/py2-linux-x86_64/python"]),
            "7.x",
        )
        self.assertEqual(detect_engine_version_from_entries(["game/script.rpyc"]), "unknown")
        self.assertEqual(
            detect_engine_version_from_entries(["game/script.rpyc"], py_major_hint=3),
            "8.x",
        )


if __name__ == "__main__":
    unittest.main()
