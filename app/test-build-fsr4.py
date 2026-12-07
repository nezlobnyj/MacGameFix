#!/usr/bin/env python3
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path

_SCRIPT = Path(__file__).resolve().parent / "build-fsr4.py"
_SPEC = importlib.util.spec_from_file_location("build_fsr4", str(_SCRIPT))
assert _SPEC and _SPEC.loader
bf = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(bf)


class BuildFSR4Tests(unittest.TestCase):
    def setUp(self) -> None:
        self._td = tempfile.TemporaryDirectory(prefix="mgf-fsr4-test-")
        self.tmp = Path(self._td.name)

    def tearDown(self) -> None:
        self._td.cleanup()

    def test_skip_when_disabled(self) -> None:
        res = bf.build_and_stage({"MGF_BUILD_FSR4": "0", "MGF_FSR4_SRC": "/nonexistent"})
        self.assertIsNone(res)

    def test_crossover_redirect_detection(self) -> None:
        app = self.tmp / "CrossOver Preview.app"
        fw = app / "Contents/SharedSupport/CrossOver/lib/apple_gptk/external/D3DMetal.framework"
        (fw / "Versions/A").mkdir(parents=True)
        (fw / "Versions/A/D3DMetal").write_bytes(b"macho")
        shared = fw.parent / "libd3dshared.dylib"
        shared.write_bytes(b"no-marker")
        self.assertFalse(bf.supports_redirect(app))
        shared.write_bytes(b"prefix D3DMETAL_FRAMEWORK_PATH suffix")
        self.assertTrue(bf.supports_redirect(app))

    def test_stage_runtime_preserves_user_state(self) -> None:
        scratch = self.tmp / "scratch"
        dest = self.tmp / "dest"
        for d in ("tools", "src", "third_party", "hook", "dist/crossover/D3DMetal.framework/Versions/A"):
            (scratch / d).mkdir(parents=True, exist_ok=True)
            (scratch / d / "new.txt").write_text("new", encoding="utf-8")
        (scratch / "build").mkdir(exist_ok=True)
        (scratch / "build/anr_helpers_ui_v2.metallib").write_bytes(b"MTLBnew")
        (scratch / "dist/crossover/libfsr4hook.dylib").write_bytes(b"hooknew")
        (scratch / "dist/crossover/D3DMetal.framework/Versions/A/D3DMetal").write_bytes(b"d3dnew")
        (scratch / "dist/crossover/D3DMetal.framework/Versions/A/libfsr4hook.dylib").write_bytes(b"hooknew")

        # Seed existing user state in dest
        (dest / "dist/crossover").mkdir(parents=True)
        (dest / "dist/crossover/panel.conf").write_text("sharpness=0.5\n", encoding="utf-8")
        (dest / "hook.log").write_text("log\n", encoding="utf-8")
        (dest / "build/fsr412_cache").mkdir(parents=True)
        (dest / "build/fsr412_cache/cached.metallib").write_bytes(b"MTLBcache")

        stamp = {
            "schemaVersion": 1,
            "commit": "a" * 40,
            "tag": "crossover-v4.3",
            "describe": "crossover-v4.3",
            "builtAt": "2026-12-03T00:00:00Z",
            "crossOverApp": "/Applications/CrossOver Preview.app",
            "testsPassed": True,
            "artifactSHA256": {rel: bf.sha256_file(scratch / rel) for rel in bf.STAMP_ARTIFACTS},
        }
        bf.stage_runtime(scratch, dest, stamp)

        self.assertEqual((dest / "dist/crossover/panel.conf").read_text(), "sharpness=0.5\n")
        self.assertEqual((dest / "hook.log").read_text(), "log\n")
        self.assertEqual((dest / "build/fsr412_cache/cached.metallib").read_bytes(), b"MTLBcache")
        self.assertEqual(json.loads((dest / "fsr4-build.json").read_text())["tag"], "crossover-v4.3")


if __name__ == "__main__":
    unittest.main()
