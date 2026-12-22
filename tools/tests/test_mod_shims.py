import ast
import importlib
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))

import mod_shims  # noqa: E402


def test_shims_syntax_and_runtime_imports() -> None:
    # Never stub stdlib Windows-detection probes like msvcrt/_winapi, or Python's subprocess.py breaks.
    assert "msvcrt" not in mod_shims.SHIM_MODULES
    assert "_winapi" not in mod_shims.SHIM_MODULES

    ast.parse(mod_shims.SHARED_RUNTIME_CODE, filename="_ren2ios_modshim.py")
    for mod_name, code in mod_shims.SHIM_MODULES.items():
        ast.parse(code, filename=f"{mod_name}.py")

    with tempfile.TemporaryDirectory() as tmp:
        lib_dir = Path(tmp) / "python3.12"
        lib_dir.mkdir(parents=True)
        (lib_dir / "existing_keep.py").write_text("VALUE = 42\n", encoding="utf-8")

        # Install shims directly without requiring network pip download
        existing = mod_shims._existing_top_level_names(lib_dir)
        (lib_dir / "_ren2ios_modshim.py").write_text(mod_shims.SHARED_RUNTIME_CODE, encoding="utf-8")
        for mod_name, mod_code in mod_shims.SHIM_MODULES.items():
            if mod_name not in existing:
                (lib_dir / f"{mod_name}.py").write_text(mod_code, encoding="utf-8")

        assert (lib_dir / "existing_keep.py").read_text(encoding="utf-8") == "VALUE = 42\n"

        sys.path.insert(0, str(lib_dir))
        try:
            boto3 = importlib.import_module("boto3")
            exc_mod = importlib.import_module("botocore.exceptions")
            transfer_mod = importlib.import_module("boto3.s3.transfer")
            assert hasattr(exc_mod, "ClientError")
            assert hasattr(exc_mod, "NoCredentialsError")
            assert hasattr(transfer_mod, "TransferConfig")

            s3 = boto3.client("s3")
            s3.upload_file("local.png", "bucket", "key.png")
            assert s3.put_object(Bucket="b", Key="k")["ResponseMetadata"]["HTTPStatusCode"] == 200

            pypresence = importlib.import_module("pypresence")
            rpc = pypresence.Presence("12345")
            rpc.connect()
            rpc.update(state="Playing")

            discord = importlib.import_module("discord")
            _ = discord.Intents.default()

            psutil = importlib.import_module("psutil")
            assert psutil.virtual_memory().total > 0

            pil_img = importlib.import_module("PIL.Image")
            resized = pil_img.open("cover.png").resize((128, 256))
            assert resized.size == (128, 256)

            yaml = importlib.import_module("yaml")
            assert yaml.safe_load('{"ok": true}')["ok"] is True
            assert yaml.safe_load("name: test\n")["name"] == "test"
        finally:
            if str(lib_dir) in sys.path:
                sys.path.remove(str(lib_dir))
            for key in list(sys.modules):
                if key == "_ren2ios_modshim" or any(
                    key == m or key.startswith(m + ".") for m in mod_shims.SHIM_MODULES
                ):
                    sys.modules.pop(key, None)
