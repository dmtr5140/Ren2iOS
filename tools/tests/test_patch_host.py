import ast
import os
import sys
import tempfile
import types
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import patch_ios_host  # noqa: E402


SAMPLE_BASE_MAIN = """\
import os
import sys

def path_to_renpy_base():
    return os.path.dirname(os.path.abspath(__file__))

def path_to_gamedir(basedir, name):
    return os.path.join(basedir, "game")

def path_to_saves(gamedir, save_directory=None):
    return os.path.join(gamedir, "saves")

def path_to_logdir(basedir):
    return os.path.join(basedir, "logs")

def main():
    renpy_base = path_to_renpy_base()
    import renpy.bootstrap
    renpy.__main__ = sys.modules[__name__]
    renpy.bootstrap.bootstrap(renpy_base)
"""


def test_patch_base_main_py_shortens_main_file_and_preserves_renpy_base() -> None:
    with tempfile.TemporaryDirectory() as tmp:
        tmp_path = Path(tmp)
        bundle_dir = (
            tmp_path
            / ("deep_" * 10)
            / ("nest_" * 10)
            / ("path_" * 10)
            / "Ren2iOSLegacy.app"
            / "base"
        )
        bundle_dir.mkdir(parents=True)
        main_py = bundle_dir / "main.py"
        main_py.write_text(SAMPLE_BASE_MAIN, encoding="utf-8")

        patch_ios_host.patch_base_main_py(main_py)
        # Idempotent second pass should not duplicate or fail
        patch_ios_host.patch_base_main_py(main_py)

        patched = main_py.read_text(encoding="utf-8")
        assert patched.count('"/ren2ios_main.py"') == 3
        assert patched.count("RENPY_HOST_GAMEDIR") == 1
        assert "_ren2ios_py2_compile" in patched
        ast.parse(patched, filename=str(main_py))

        captured = {}
        fake_renpy = types.ModuleType("renpy")
        fake_bootstrap = types.ModuleType("renpy.bootstrap")

        def _fake_bootstrap(renpy_base: str) -> None:
            captured["renpy_base"] = renpy_base
            captured["main_file"] = sys.modules["__main__"].__file__
            captured["argv"] = list(sys.argv)

        fake_bootstrap.bootstrap = _fake_bootstrap  # type: ignore[attr-defined]
        fake_renpy.bootstrap = fake_bootstrap  # type: ignore[attr-defined]

        mod = types.ModuleType("test_main_mod")
        mod.__file__ = str(main_py)
        sys.modules["test_main_mod"] = mod
        old_renpy = sys.modules.get("renpy")
        old_bootstrap = sys.modules.get("renpy.bootstrap")
        old_main_file = sys.modules["__main__"].__file__
        old_argv = list(sys.argv)
        old_env = os.environ.get("RENPY_HOST_BASEDIR")
        try:
            sys.modules["renpy"] = fake_renpy
            sys.modules["renpy.bootstrap"] = fake_bootstrap
            os.environ["RENPY_HOST_BASEDIR"] = "/vault/test-uuid"
            exec(compile(patched, str(main_py), "exec"), mod.__dict__)
            mod.main()
        finally:
            sys.argv = old_argv
            sys.modules["__main__"].__file__ = old_main_file
            sys.modules.pop("test_main_mod", None)
            if old_renpy is not None:
                sys.modules["renpy"] = old_renpy
            else:
                sys.modules.pop("renpy", None)
            if old_bootstrap is not None:
                sys.modules["renpy.bootstrap"] = old_bootstrap
            else:
                sys.modules.pop("renpy.bootstrap", None)
            if old_env is None:
                os.environ.pop("RENPY_HOST_BASEDIR", None)
            else:
                os.environ["RENPY_HOST_BASEDIR"] = old_env

        assert captured["renpy_base"] == str(bundle_dir)
        assert captured["main_file"] == "/ren2ios_main.py"
        assert captured["argv"] == ["/ren2ios_main.py", "/vault/test-uuid"]
        # Lockfile filename like tendo.singleton produces (via sys.argv[0] or __main__.__file__) must stay tiny (< 32 bytes)
        for src in (captured["argv"][0], captured["main_file"]):
            lock_name = os.path.splitext(os.path.abspath(src))[0].replace("/", "-") + "-.lock"
            assert len(lock_name) < 32
