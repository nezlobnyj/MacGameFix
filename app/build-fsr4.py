#!/usr/bin/env python3
# Build and stage fsr4-native-macos into Application Support before MacGameFix.app builds.
#
# Part of MacGameFix -- https://github.com/MathiasKowoll/MacGameFix
# SPDX-License-Identifier: GPL-3.0-or-later

import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from typing import Dict, Optional

STAMP_NAME = "fsr4-build.json"
STAMP_ARTIFACTS = (
    "dist/crossover/D3DMetal.framework/Versions/A/D3DMetal",
    "dist/crossover/D3DMetal.framework/Versions/A/libfsr4hook.dylib",
    "dist/crossover/libfsr4hook.dylib",
    "build/anr_helpers_ui_v2.metallib",
)
CROSSOVER_FRAMEWORKS = (
    "Contents/SharedSupport/CrossOver/lib64/apple_gptk/external/D3DMetal.framework",
    "Contents/SharedSupport/CrossOver/lib64/apple_gptk3/external/D3DMetal.framework",
    "Contents/SharedSupport/CrossOver/lib/apple_gptk/external/D3DMetal.framework",
    "Contents/SharedSupport/CrossOver/lib/apple_gptk3/external/D3DMetal.framework",
)


def fail(msg: str) -> None:
    print(f"error: {msg}", file=sys.stderr)
    raise SystemExit(1)


def run(cmd, *, cwd: Optional[Path] = None, env: Optional[Dict[str, str]] = None, check: bool = True) -> subprocess.CompletedProcess:
    proc = subprocess.run([str(c) for c in cmd], cwd=str(cwd) if cwd else None, env=env, text=True, capture_output=True)
    if check and proc.returncode != 0:
        detail = (proc.stderr or proc.stdout or "").strip()
        tail = "\n".join(detail.splitlines()[-12:]) if detail else f"exit {proc.returncode}"
        fail(f"{cmd[0]} failed (exit {proc.returncode}):\n{tail}")
    return proc


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()


def bool_env(env: Dict[str, str], key: str, default: bool) -> bool:
    raw = env.get(key)
    if raw is None:
        return default
    if raw in ("0", "1"):
        return raw == "1"
    fail(f"{key} must be 0 or 1, got {raw!r}")
    return default


def supports_redirect(app: Path) -> bool:
    for rel in CROSSOVER_FRAMEWORKS:
        fw = app / rel
        if fw.is_dir():
            shared = fw.parent / "libd3dshared.dylib"
            inner = fw / "Versions/A/D3DMetal"
            try:
                return b"D3DMETAL_FRAMEWORK_PATH" in shared.read_bytes() and inner.is_file()
            except OSError:
                return False
    return False


def find_crossover(env: Dict[str, str], mgf_home: Path) -> Path:
    explicit = env.get("MGF_FSR4_CROSSOVER")
    if explicit is not None:
        if not explicit.strip():
            fail("MGF_FSR4_CROSSOVER must not be empty")
        app = Path(os.path.expanduser(explicit)).resolve()
        if not app.is_dir() or not supports_redirect(app):
            fail(f"MGF_FSR4_CROSSOVER is not a redirect-capable CrossOver app: {app}")
        return app

    roots = [mgf_home / "Applications"] if env.get("MACGAMEFIX_HOME") else [Path("/Applications"), mgf_home / "Applications"]
    for root in roots:
        if not root.is_dir():
            continue
        for child in sorted(root.iterdir(), key=lambda p: p.name):
            if child.is_dir() and child.name.lower().startswith("crossover") and child.name.endswith(".app"):
                if supports_redirect(child):
                    return child.resolve()
    fail("No redirect-capable CrossOver.app found. Set MGF_FSR4_CROSSOVER=/path/to/CrossOver.app.")
    return Path()


def find_uv(env: Dict[str, str]) -> Optional[str]:
    found = shutil.which("uv", path=env.get("PATH"))
    if found:
        return found
    for p in ("/opt/homebrew/bin/uv", "/usr/local/bin/uv"):
        if os.path.isfile(p) and os.access(p, os.X_OK):
            return p
    return None


def prepare_source(src: Path, skip_pull: bool) -> tuple:
    if not (src / "tools/crossover/crossover_fsr4.py").is_file() or not (src / "Makefile").is_file():
        fail(f"MGF_FSR4_SRC does not look like fsr4-native-macos: {src}")

    if skip_pull:
        print(f"    MGF_FSR4_SKIP_PULL=1: building committed HEAD of {src}")
    else:
        if run(["/usr/bin/git", "-C", src, "status", "--porcelain"]).stdout.strip():
            fail(f"{src} has uncommitted changes. Commit/stash or set MGF_FSR4_SKIP_PULL=1.")
        run(["/usr/bin/git", "-C", src, "fetch", "--tags"])
        run(["/usr/bin/git", "-C", src, "merge", "--ff-only", "@{u}"])

    commit = run(["/usr/bin/git", "-C", src, "rev-parse", "HEAD"]).stdout.strip().lower()
    tag_proc = run(["/usr/bin/git", "-C", src, "describe", "--tags", "--exact-match", commit], check=False)
    tag = tag_proc.stdout.strip() if tag_proc.returncode == 0 and tag_proc.stdout.strip() else None
    describe = run(["/usr/bin/git", "-C", src, "describe", "--tags", "--always", commit]).stdout.strip()

    scratch = Path(tempfile.mkdtemp(prefix="mgf-fsr4-build-"))
    arch = subprocess.Popen(["/usr/bin/git", "-C", str(src), "archive", "--format=tar", commit], stdout=subprocess.PIPE)
    untar = subprocess.Popen(["/usr/bin/tar", "-xf", "-", "-C", str(scratch)], stdin=arch.stdout)
    assert arch.stdout is not None
    arch.stdout.close()
    if untar.wait() != 0 or arch.wait() != 0:
        shutil.rmtree(scratch, ignore_errors=True)
        fail(f"git archive failed for {src}")
    return commit, tag, describe, scratch


def check_not_in_use(dest: Path) -> None:
    cross = dest / "dist/crossover"
    if not cross.is_dir():
        return
    proc = run(["/usr/sbin/lsof", "-n", "-P", "-F", "pn", "+D", cross], check=False)
    if proc.returncode == 0 and proc.stdout.strip():
        fail(f"FSR 4 runtime in {dest} is currently in use by a running process. Quit CrossOver games / FSR4 Panel and retry.")


def rsync_dir(src: Path, dst: Path) -> None:
    dst.mkdir(parents=True, exist_ok=True)
    run([
        "/usr/bin/rsync", "-a", "--delete",
        "--exclude", ".DS_Store", "--exclude", "__pycache__", "--exclude", "*.pyc",
        f"{src}/", f"{dst}/",
    ])


def stage_runtime(scratch: Path, dest: Path, stamp: dict) -> None:
    dest.mkdir(parents=True, exist_ok=True)
    (dest / "dist/crossover").mkdir(parents=True, exist_ok=True)
    (dest / "build").mkdir(parents=True, exist_ok=True)
    check_not_in_use(dest)

    # Mirror owned source/tool dirs only; leave panel.conf, logs, captures, ANR & shader caches untouched.
    for rel in ("tools", "src", "third_party", "hook"):
        rsync_dir(scratch / rel, dest / rel)

    if not (dest / "build/fsr412_model").is_dir() and (scratch / "build/fsr412_model").is_dir():
        rsync_dir(scratch / "build/fsr412_model", dest / "build/fsr412_model")

    panel_app = scratch / "dist/crossover/FSR4 Panel.app"
    if panel_app.is_dir():
        rsync_dir(panel_app, dest / "dist/crossover/FSR4 Panel.app")

    for rel in ("build/anr_helpers_ui_v2.metallib", "dist/crossover/libfsr4hook.dylib"):
        tmp = dest / f"{rel}.tmp.{os.getpid()}"
        shutil.copy2(scratch / rel, tmp)
        os.replace(tmp, dest / rel)

    # Publish D3DMetal.framework last via temp sibling swap so a running binary inode is never overwritten in place.
    fw_dst = dest / "dist/crossover/D3DMetal.framework"
    fw_new = dest / f"dist/crossover/.D3DMetal.framework.new.{os.getpid()}"
    fw_old = dest / f"dist/crossover/.D3DMetal.framework.old.{os.getpid()}"
    shutil.rmtree(fw_new, ignore_errors=True)
    shutil.rmtree(fw_old, ignore_errors=True)
    rsync_dir(scratch / "dist/crossover/D3DMetal.framework", fw_new)
    if fw_dst.exists():
        os.replace(fw_dst, fw_old)
    os.replace(fw_new, fw_dst)
    shutil.rmtree(fw_old, ignore_errors=True)

    # Atomically write fsr4-build.json last.
    stamp_tmp = dest / f".{STAMP_NAME}.tmp.{os.getpid()}"
    stamp_tmp.write_text(json.dumps(stamp, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    os.replace(stamp_tmp, dest / STAMP_NAME)


def build_and_stage(env: Optional[Dict[str, str]] = None) -> Optional[dict]:
    env = dict(os.environ) if env is None else env
    if not bool_env(env, "MGF_BUILD_FSR4", True):
        print("==> FSR 4 pre-build skipped (MGF_BUILD_FSR4=0)")
        return None

    skip_pull = bool_env(env, "MGF_FSR4_SKIP_PULL", False)
    skip_tests = bool_env(env, "MGF_FSR4_SKIP_TESTS", True)

    home = Path(os.path.expanduser(env.get("HOME") or "~"))
    mgf_home = Path(os.path.expanduser(env.get("MACGAMEFIX_HOME") or str(home)))
    src = Path(os.path.expanduser(env.get("MGF_FSR4_SRC") or str(home / "Developer/fsr4-native-macos"))).resolve()
    dest = Path(os.path.expanduser(env.get("MGF_FSR4_DEST") or str(mgf_home / "Library/Application Support/fsr4-native-macos"))).resolve()
    if src == dest:
        fail(f"MGF_FSR4_SRC and MGF_FSR4_DEST must differ: {src}")

    crossover = find_crossover(env, mgf_home)
    print(f"==> FSR 4 pre-build ({src} -> {dest})")
    print(f"    CrossOver provider: {crossover}")

    commit, tag, describe, scratch = prepare_source(src, skip_pull)
    try:
        print(f"    FSR 4 revision: {describe} ({commit[:12]})")

        # Seed build/fsr412_model from src or existing dest.
        model_src = next((p for p in (src / "build/fsr412_model", dest / "build/fsr412_model") if p.is_dir()), None)
        if model_src is None:
            fail(
                "Missing build/fsr412_model in source and destination.\n"
                f"Provision it once in {src} with:\n"
                "  python3 tools/fsr412/import_model.py --dll /path/to/amdvkffx64.dll --with-shaders"
            )
        shutil.copytree(model_src, scratch / "build/fsr412_model")

        build_env = {k: v for k, v in env.items() if not k.startswith(("FSR4_", "DYLD_"))}
        proc = run(
            ["/usr/bin/python3", "tools/crossover/crossover_fsr4.py", "install", "--no-bottle", "--crossover", crossover],
            cwd=scratch,
            env=build_env,
        )
        if not re.search(r"^D3DMetal:.*\(redirect\)\s*$", proc.stdout + "\n" + proc.stderr, re.MULTILINE):
            fail("Upstream installer did not report D3DMetal redirect mode.")

        tests_passed = False
        if not skip_tests:
            uv = find_uv(build_env)
            test_cmd = [uv, "run", "--with", "numpy", "/usr/bin/make", "test"] if uv else ["/usr/bin/make", "test"]
            run(test_cmd, cwd=scratch, env=build_env)
            tests_passed = True

        hashes = {}
        for rel in STAMP_ARTIFACTS:
            p = scratch / rel
            if not p.is_file() or p.stat().st_size == 0:
                fail(f"Missing built artifact: {rel}")
            hashes[rel] = sha256_file(p)
        if hashes[STAMP_ARTIFACTS[1]] != hashes[STAMP_ARTIFACTS[2]]:
            fail("Outer and inner libfsr4hook.dylib differ.")

        stamp = {
            "schemaVersion": 1,
            "commit": commit,
            "tag": tag,
            "describe": describe,
            "builtAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "crossOverApp": str(crossover),
            "testsPassed": tests_passed,
            "artifactSHA256": hashes,
        }
        stage_runtime(scratch, dest, stamp)
        print(f"    Staged FSR 4 {describe} ({commit[:12]}) into {dest}")
        return stamp
    finally:
        shutil.rmtree(scratch, ignore_errors=True)


if __name__ == "__main__":
    build_and_stage()
