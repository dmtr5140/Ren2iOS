#!/usr/bin/env python3
"""Patch a generated renios Xcode project with Ren2iOS host UI, privacy, and engine hooks."""

from __future__ import annotations

import argparse
import ast
import hashlib
import plistlib
import re
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Any, Dict, List, Optional

from mod_shims import install_mod_libs


def detect_xcode_major() -> Optional[int]:
    """Return installed Xcode major version if xcodebuild is present, else None."""
    try:
        res = subprocess.run(
            ["xcodebuild", "-version"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
            timeout=10,
        )
    except Exception:
        return None
    if res.returncode != 0:
        return None
    m = re.search(r"Xcode\s+(\d+)", res.stdout)
    return int(m.group(1)) if m else None


def deterministic_id(seed: str) -> str:
    """Generate a 24-hex-char Xcode PBX object ID deterministically."""
    return hashlib.sha1(seed.encode("utf-8")).hexdigest()[:24].upper()


def _write_bytes_writable(path: Path, data: bytes) -> None:
    """Clear macOS UF_HIDDEN/immutable flags if present and write bytes."""
    import os

    if path.exists():
        if hasattr(os, "chflags"):
            try:
                os.chflags(path, 0)
            except OSError:
                pass
        try:
            os.chmod(path, 0o644)
        except OSError:
            pass
    path.write_bytes(data)


def _write_text_writable(path: Path, text: str) -> None:
    _write_bytes_writable(path, text.encode("utf-8"))


_ARGV_SHORT_HOOK = (
    '    host_basedir = os.environ.get("RENPY_HOST_BASEDIR")\n'
    '    if host_basedir:\n'
    '        # Shorten argv[0] and __main__.__file__ after renpy_base is resolved so\n'
    '        # tendo.singleton lockfile names never hit ENAMETOOLONG on deep paths.\n'
    '        sys.argv = ["/ren2ios_main.py", host_basedir]\n'
    '        main_mod = sys.modules.get("__main__")\n'
    '        if main_mod is not None:\n'
    '            main_mod.__file__ = "/ren2ios_main.py"\n'
    '        sys.modules[__name__].__file__ = "/ren2ios_main.py"\n'
    '        if sys.version_info[0] < 3:\n'
    '            # RenPyImporter (Py2) decodes game/python-packages/*.py to unicode before compile(),\n'
    '            # which raises SyntaxError on `# -*- coding: ... -*-` headers.\n'
    '            import __builtin__\n'
    '            import re as _re\n'
    '            _orig_compile = __builtin__.compile\n'
    '            _unicode_type = type(u"")\n'
    '            _coding_re = _re.compile(r"coding[:=]\\s*[-\\w.]+")\n'
    '            def _ren2ios_py2_compile(source, filename, mode, *args, **kwargs):\n'
    '                try:\n'
    '                    return _orig_compile(source, filename, mode, *args, **kwargs)\n'
    '                except SyntaxError as exc:\n'
    '                    if isinstance(source, _unicode_type) and "encoding declaration" in str(exc):\n'
    '                        lines = source.splitlines(True)\n'
    '                        for _i in range(min(2, len(lines))):\n'
    '                            lines[_i] = _coding_re.sub("ren2ios_enc", lines[_i])\n'
    '                        return _orig_compile(u"".join(lines), filename, mode, *args, **kwargs)\n'
    '                    raise\n'
    '            __builtin__.compile = _ren2ios_py2_compile'
)

_PREV_HOOKS = (
    '    host_basedir = os.environ.get("RENPY_HOST_BASEDIR")\n'
    '    if host_basedir:\n'
    '        # Shorten argv[0] and __main__.__file__ after renpy_base is resolved so\n'
    '        # tendo.singleton lockfile names never hit ENAMETOOLONG on deep paths.\n'
    '        sys.argv = ["/ren2ios_main.py", host_basedir]\n'
    '        main_mod = sys.modules.get("__main__")\n'
    '        if main_mod is not None:\n'
    '            main_mod.__file__ = "/ren2ios_main.py"\n'
    '        sys.modules[__name__].__file__ = "/ren2ios_main.py"',
    '    host_basedir = os.environ.get("RENPY_HOST_BASEDIR")\n'
    '    if host_basedir:\n'
    '        sys.argv = [sys.argv[0], host_basedir]\n'
    '        # Shorten __main__.__file__ after renpy_base is resolved so\n'
    '        # tendo.singleton lockfile names never hit ENAMETOOLONG on deep paths.\n'
    '        main_mod = sys.modules.get("__main__")\n'
    '        if main_mod is not None:\n'
    '            main_mod.__file__ = "/ren2ios_main.py"\n'
    '        sys.modules[__name__].__file__ = "/ren2ios_main.py"',
    '    host_basedir = os.environ.get("RENPY_HOST_BASEDIR")\n'
    '    if host_basedir:\n'
    '        sys.argv = [sys.argv[0], host_basedir]',
)


def patch_base_main_py(main_py_path: Path) -> None:
    """Patch base/main.py (Python 2.7 & 3.12 compatible) to honor RENPY_HOST_* env vars."""
    text = main_py_path.read_text(encoding="utf-8")
    if "RENPY_HOST_GAMEDIR" in text:
        if "_ren2ios_py2_compile" in text:
            return
        for prev in _PREV_HOOKS:
            if prev in text:
                text = text.replace(prev, _ARGV_SHORT_HOOK, 1)
                ast.parse(text, filename=str(main_py_path))
                _write_text_writable(main_py_path, text)
                return
        raise RuntimeError("Could not upgrade existing argv hook in base/main.py")

    gamedir_hook = (
        'def path_to_gamedir(basedir, name):\n'
        '    host_gamedir = os.environ.get("RENPY_HOST_GAMEDIR")\n'
        '    if host_gamedir:\n'
        '        return host_gamedir\n'
    )
    saves_hook = (
        'def path_to_saves(gamedir, save_directory=None):'
    )
    saves_body_insert = (
        '\n    host_savedir = os.environ.get("RENPY_HOST_SAVEDIR")\n'
        '    if host_savedir:\n'
        '        if not os.path.isdir(host_savedir):\n'
        '            os.makedirs(host_savedir)\n'
        '        return host_savedir\n'
    )
    logdir_hook = (
        'def path_to_logdir(basedir):\n'
        '    host_basedir = os.environ.get("RENPY_HOST_BASEDIR")\n'
        '    if host_basedir:\n'
        '        logdir = os.path.join(host_basedir, "logs")\n'
        '        if not os.path.isdir(logdir):\n'
        '            os.makedirs(logdir)\n'
        '        return logdir\n'
    )

    if "def path_to_gamedir(basedir, name):" not in text:
        raise RuntimeError("Could not locate path_to_gamedir in base/main.py")
    text = text.replace("def path_to_gamedir(basedir, name):\n", gamedir_hook, 1)

    m_saves = re.search(r"^def path_to_saves\(gamedir,\s*save_directory=None\):[^\n]*\n", text, re.MULTILINE)
    if not m_saves:
        raise RuntimeError("Could not locate path_to_saves in base/main.py")
    insert_at = m_saves.end()
    text = text[:insert_at] + saves_body_insert + text[insert_at:]

    if "def path_to_logdir(basedir):" not in text:
        raise RuntimeError("Could not locate path_to_logdir in base/main.py")
    text = text.replace("def path_to_logdir(basedir):\n", logdir_hook, 1)

    bootstrap_call = "    renpy.bootstrap.bootstrap(renpy_base)"
    if bootstrap_call not in text:
        raise RuntimeError("Could not locate renpy.bootstrap.bootstrap(renpy_base) in base/main.py")
    argv_hook = _ARGV_SHORT_HOOK + "\n\n" + bootstrap_call
    text = text.replace(bootstrap_call, argv_hook, 1)

    # Validate syntax cleanly
    ast.parse(text, filename=str(main_py_path))
    _write_text_writable(main_py_path, text)


def patch_info_plist(
    plist_path: Path,
    *,
    display_name: str,
    bundle_id: str,
    engine_version: str,
    py_major: int,
    sdl_major: int,
) -> None:
    """Configure Info.plist metadata and strip file sharing keys."""
    with plist_path.open("rb") as fh:
        plist = plistlib.load(fh)

    plist.pop("UIFileSharingEnabled", None)
    plist.pop("LSSupportsOpeningDocumentsInPlace", None)

    plist["CFBundleDisplayName"] = display_name
    plist["CFBundleName"] = "$(PRODUCT_NAME)"
    plist["CFBundleIdentifier"] = "$(PRODUCT_BUNDLE_IDENTIFIER)"
    plist["CFBundleShortVersionString"] = "1.0"
    plist["NSFaceIDUsageDescription"] = "Разблокировка локальной библиотеки игр Ren2iOS"
    plist["Ren2iOSEngineVersion"] = engine_version
    plist["Ren2iOSPythonMajor"] = int(py_major)
    plist["Ren2iOSSdlMajor"] = int(sdl_major)
    plist["CFBundleDocumentTypes"] = [
        {
            "CFBundleTypeName": "Ren2iOS Game Archive",
            "CFBundleTypeRole": "Viewer",
            "LSHandlerRank": "Alternate",
            "LSItemContentTypes": [
                "public.zip-archive",
                "public.archive",
                "com.pkware.zip-archive",
                "public.data",
            ],
        }
    ]
    plist["UISupportedInterfaceOrientations"] = [
        "UIInterfaceOrientationPortrait",
        "UIInterfaceOrientationLandscapeRight",
        "UIInterfaceOrientationLandscapeLeft",
    ]
    plist["UISupportedInterfaceOrientations~ipad"] = [
        "UIInterfaceOrientationPortrait",
        "UIInterfaceOrientationPortraitUpsideDown",
        "UIInterfaceOrientationLandscapeRight",
        "UIInterfaceOrientationLandscapeLeft",
    ]
    if py_major == 2:
        plist["UIDesignRequiresCompatibility"] = True
    else:
        plist.pop("UIDesignRequiresCompatibility", None)

    xcode_major = detect_xcode_major()
    needs_uiscene_fallback = xcode_major is None or xcode_major >= 26
    if "UIApplicationSceneManifest" not in plist and needs_uiscene_fallback:
        plist["UIApplicationSceneManifest"] = {
            "UIApplicationSupportsMultipleScenes": False,
            "UISceneConfigurations": {
                "UIWindowSceneSessionRoleApplication": [
                    {
                        "UISceneConfigurationName": "Default Configuration",
                        "UISceneDelegateClassName": "Ren2iOSSceneDelegate",
                    }
                ]
            },
        }

    _write_bytes_writable(plist_path, plistlib.dumps(plist))


def patch_main_c(main_c_path: Path, *, sdl_major: int) -> None:
    """Route SDL_RunApp / SDL_UIKitRunApp through ren2ios_entry_main."""
    if sdl_major == 3:
        src = (
            "#include <stdio.h>\n\n"
            "int ren2ios_entry_main(int argc, char **argv);\n"
            "int SDL_RunApp(int, char **, int (*)(int, char**), void *);\n\n"
            "int main(int argc, char **argv) {\n"
            "    return SDL_RunApp(argc, argv, ren2ios_entry_main, NULL);\n"
            "}\n"
        )
    else:
        src = (
            "#include <stdio.h>\n\n"
            "int ren2ios_entry_main(int argc, char **argv);\n"
            "int SDL_UIKitRunApp(int, char **, int (*)(int, char**));\n\n"
            "int main(int argc, char **argv) {\n"
            "    return SDL_UIKitRunApp(argc, argv, ren2ios_entry_main);\n"
            "}\n"
        )
    _write_text_writable(main_c_path, src)


def patch_age_swift_if_present(project_dir: Path) -> None:
    """Guard DeclaredAgeRange in Age.swift with canImport so Xcode 16 and 26 both compile."""
    age_path = project_dir / "Age.swift"
    if not age_path.exists():
        return
    orig = age_path.read_text(encoding="utf-8")
    if "canImport(DeclaredAgeRange)" in orig or "import DeclaredAgeRange" not in orig:
        return
    patched = orig.replace(
        "import DeclaredAgeRange\n",
        "#if canImport(DeclaredAgeRange)\nimport DeclaredAgeRange\n#endif\n",
        1,
    )
    patched = patched.replace(
        "        guard #available(iOS 26.0, *) else {\n            return\n        }",
        "#if canImport(DeclaredAgeRange)\n        guard #available(iOS 26.0, *) else {\n            return\n        }",
        1,
    )
    patched = patched.replace(
        "        Task { @MainActor in\n            await requestAgeRange()\n        }\n    }",
        "        Task { @MainActor in\n            await requestAgeRange()\n        }\n#endif\n    }",
        1,
    )
    patched = patched.replace(
        "    @available(iOS 26.0, *)\n    @MainActor\n    private class func requestAgeRange() async {",
        "#if canImport(DeclaredAgeRange)\n    @available(iOS 26.0, *)\n    @MainActor\n    private class func requestAgeRange() async {",
        1,
    )
    patched = patched.replace(
        "        } catch {\n            markFailure()\n        }\n    }",
        "        } catch {\n            markFailure()\n        }\n    }\n#endif",
        1,
    )
    _write_text_writable(age_path, patched)


def patch_pbxproj(
    xcodeproj_dir: Path,
    renios_buildlib: Path,
    host_sources_dir: Path,
    *,
    bundle_id: str,
    product_name: str,
    py_major: int,
    sdl_major: int,
) -> None:
    """Update project.pbxproj using Ren'Py's xcodeprojer to include Ren2iOS sources and flags."""
    sys.path.insert(0, str(renios_buildlib))
    import xcodeprojer  # type: ignore

    pbxproj = xcodeproj_dir / "project.pbxproj"
    root, _ = xcodeprojer.parse(pbxproj.read_text(encoding="utf-8"))
    objects: Dict[str, Any] = root["objects"]

    # Locate target, build phases, mainGroup, and build configurations
    target_obj = None
    for obj in objects.values():
        if isinstance(obj, dict) and obj.get("isa") == "PBXNativeTarget":
            target_obj = obj
            break
    if target_obj is None:
        raise RuntimeError("PBXNativeTarget not found in project.pbxproj")

    project_obj = None
    for obj in objects.values():
        if isinstance(obj, dict) and obj.get("isa") == "PBXProject":
            project_obj = obj
            break
    if project_obj is None:
        raise RuntimeError("PBXProject not found in project.pbxproj")

    main_group_id = project_obj["mainGroup"]
    main_group = objects[main_group_id]

    sources_phase = None
    frameworks_phase = None
    for pid in target_obj["buildPhases"]:
        phase = objects[pid]
        if phase.get("isa") == "PBXSourcesBuildPhase":
            sources_phase = phase
        elif phase.get("isa") == "PBXFrameworksBuildPhase":
            frameworks_phase = phase

    if sources_phase is None or frameworks_phase is None:
        raise RuntimeError("Sources or Frameworks phase missing in pbxproj")

    # Remove hard-linked DeclaredAgeRange.framework (Xcode < 26 compatibility; Age.swift uses canImport)
    declared_ref_ids = {
        k
        for k, v in objects.items()
        if isinstance(v, dict)
        and v.get("isa") == "PBXFileReference"
        and v.get("name") == "DeclaredAgeRange.framework"
    }
    if declared_ref_ids:
        declared_build_ids = {
            k
            for k, v in objects.items()
            if isinstance(v, dict)
            and v.get("isa") == "PBXBuildFile"
            and v.get("fileRef") in declared_ref_ids
        }
        frameworks_phase["files"] = [
            f for f in frameworks_phase["files"] if f not in declared_build_ids
        ]
        main_group["children"] = [
            c for c in main_group["children"] if c not in declared_ref_ids
        ]

    # Collect all Swift, Obj-C, and C sources under Ren2iOS/
    source_files: List[Path] = sorted(
        p
        for p in host_sources_dir.rglob("*")
        if p.is_file() and p.suffix in (".swift", ".m", ".c")
    )

    ren2ios_group_id = deterministic_id("group:Ren2iOS")
    ren2ios_group_children: List[str] = []

    file_type_map = {
        ".swift": "sourcecode.swift",
        ".m": "sourcecode.c.objc",
        ".c": "sourcecode.c.c",
    }

    for src in source_files:
        rel = src.relative_to(host_sources_dir).as_posix()
        ref_id = deterministic_id(f"fileref:Ren2iOS/{rel}")
        build_id = deterministic_id(f"buildfile:Ren2iOS/{rel}")
        objects[ref_id] = {
            "isa": "PBXFileReference",
            "fileEncoding": "4",
            "lastKnownFileType": file_type_map[src.suffix],
            "name": src.name,
            "path": rel,
            "sourceTree": "<group>",
        }
        objects[build_id] = {
            "isa": "PBXBuildFile",
            "fileRef": ref_id,
        }
        ren2ios_group_children.append(ref_id)
        if build_id not in sources_phase["files"]:
            sources_phase["files"].append(build_id)

    objects[ren2ios_group_id] = {
        "isa": "PBXGroup",
        "children": ren2ios_group_children,
        "path": "Ren2iOS",
        "sourceTree": "<group>",
    }
    if ren2ios_group_id not in main_group["children"]:
        main_group["children"].append(ren2ios_group_id)

    # Add required Apple system frameworks (CryptoKit is auto-linked by Swift)
    extra_frameworks = [
        "LocalAuthentication.framework",
        "PhotosUI.framework",
        "UniformTypeIdentifiers.framework",
    ]
    for fw_name in extra_frameworks:
        existing_ref = next(
            (
                k
                for k, v in objects.items()
                if isinstance(v, dict)
                and v.get("isa") == "PBXFileReference"
                and v.get("name") == fw_name
            ),
            None,
        )
        ref_id = existing_ref or deterministic_id(f"fwref:{fw_name}")
        if existing_ref is None:
            objects[ref_id] = {
                "isa": "PBXFileReference",
                "lastKnownFileType": "wrapper.framework",
                "name": fw_name,
                "path": f"System/Library/Frameworks/{fw_name}",
                "sourceTree": "SDKROOT",
            }
            if ref_id not in main_group["children"]:
                main_group["children"].append(ref_id)

        build_id = deterministic_id(f"fwbuild:{fw_name}")
        objects[build_id] = {
            "isa": "PBXBuildFile",
            "fileRef": ref_id,
        }
        if build_id not in frameworks_phase["files"]:
            frameworks_phase["files"].append(build_id)

    # Update project-level and target-level build configurations
    project_cfg_list = objects[project_obj["buildConfigurationList"]]["buildConfigurations"]
    target_cfg_list = objects[target_obj["buildConfigurationList"]]["buildConfigurations"]

    for cfg_id in project_cfg_list:
        bs = objects[cfg_id]["buildSettings"]
        bs["IPHONEOS_DEPLOYMENT_TARGET"] = "15.0"
        bs["CODE_SIGNING_ALLOWED"] = "NO"

    sdl_vendor_dir = f"$(SRCROOT)/Ren2iOS/Bridge/VendorSDL/sdl{sdl_major}"
    for cfg_id in target_cfg_list:
        bs = objects[cfg_id]["buildSettings"]
        bs["PRODUCT_BUNDLE_IDENTIFIER"] = bundle_id
        bs["PRODUCT_NAME"] = product_name
        bs["PRODUCT_MODULE_NAME"] = "Ren2iOS"
        bs["SWIFT_VERSION"] = "5.0"
        bs["ALWAYS_EMBED_SWIFT_STANDARD_LIBRARIES"] = "YES"
        bs["SWIFT_OBJC_BRIDGING_HEADER"] = "$(SRCROOT)/Ren2iOS/Ren2iOS-Bridging-Header.h"
        bs["IPHONEOS_DEPLOYMENT_TARGET"] = "15.0"
        bs["CODE_SIGNING_ALLOWED"] = "NO"
        bs["GCC_PREPROCESSOR_DEFINITIONS"] = [
            f"REN2IOS_SDL_MAJOR={sdl_major}",
            "$(inherited)",
        ]
        if py_major == 2:
            bs["OTHER_SWIFT_FLAGS"] = ["$(inherited)", "-DREN2IOS_LEGACY"]
        bs["HEADER_SEARCH_PATHS"] = [
            "$(inherited)",
            "$(SRCROOT)/Ren2iOS/Bridge",
            sdl_vendor_dir,
        ]
        bs["LD_RUNPATH_SEARCH_PATHS"] = [
            "$(inherited)",
            "@executable_path/Frameworks",
            "/usr/lib/swift",
        ]
        # Fix Ren'Py 7.8.7 prototype bug where Release had -lpython3.9 instead of -lpython2.7
        if py_major == 2 and isinstance(bs.get("OTHER_LDFLAGS"), list):
            bs["OTHER_LDFLAGS"] = [
                "-lpython2.7" if flag == "-lpython3.9" else flag
                for flag in bs["OTHER_LDFLAGS"]
            ]

    output = xcodeprojer.unparse(root, format="xcode", projectname=xcodeproj_dir.stem)
    _write_bytes_writable(pbxproj, output)


def main(argv: List[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Patch generated renios project for Ren2iOS.")
    parser.add_argument("--project-dir", required=True, help="Path to generated Xcode project root")
    parser.add_argument("--sdk-dir", required=True, help="Path to Ren'Py SDK directory (containing renios/)")
    parser.add_argument("--host-src", default="ios/Ren2iOS", help="Path to ios/Ren2iOS sources")
    parser.add_argument("--engine-version", required=True, help="8.6.2 or 7.8.7")
    parser.add_argument("--py-major", type=int, required=True, choices=(2, 3))
    parser.add_argument("--sdl-major", type=int, required=True, choices=(2, 3))
    parser.add_argument("--bundle-id", required=True)
    parser.add_argument("--display-name", required=True)
    parser.add_argument("--product-name", required=True)
    args = parser.parse_args(argv)

    proj_dir = Path(args.project_dir).resolve()
    sdk_dir = Path(args.sdk_dir).resolve()
    host_src = Path(args.host_src).resolve()

    # 1. Patch base/main.py strictly after ios_populate, and bundle mod libraries/shims
    patch_base_main_py(proj_dir / "base" / "main.py")
    install_mod_libs(proj_dir / "base" / "lib", py_major=args.py_major)

    # 2. Patch Info.plist
    patch_info_plist(
        proj_dir / "Info.plist",
        display_name=args.display_name,
        bundle_id=args.bundle_id,
        engine_version=args.engine_version,
        py_major=args.py_major,
        sdl_major=args.sdl_major,
    )

    # 3. Patch main.c and Age.swift (if present)
    patch_main_c(proj_dir / "main.c", sdl_major=args.sdl_major)
    patch_age_swift_if_present(proj_dir)

    # 4. Copy ios/Ren2iOS into project directory
    dest_host = proj_dir / "Ren2iOS"
    if dest_host.exists():
        shutil.rmtree(dest_host)
    shutil.copytree(host_src, dest_host)

    # 5. Patch .xcodeproj/project.pbxproj
    xcodeprojs = list(proj_dir.glob("*.xcodeproj"))
    if not xcodeprojs:
        raise RuntimeError(f"No .xcodeproj found in {proj_dir}")
    patch_pbxproj(
        xcodeprojs[0],
        sdk_dir / "renios" / "buildlib",
        dest_host,
        bundle_id=args.bundle_id,
        product_name=args.product_name,
        py_major=args.py_major,
        sdl_major=args.sdl_major,
    )
    print(f"Patched {proj_dir} ({args.display_name} / {args.engine_version})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
