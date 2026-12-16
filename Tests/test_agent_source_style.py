"""Run the AppKit drawing checks outside the Foundation-only Swift package."""
from __future__ import annotations

import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class AgentSourceStyleTests(unittest.TestCase):
    def test_native_glyphs_and_palettes(self):
        root = Path(__file__).resolve().parents[1]
        sdk = subprocess.check_output(["xcrun", "--show-sdk-path", "--sdk", "macosx"], text=True).strip()
        env = dict(os.environ)
        env.setdefault("SDKROOT", sdk)
        if "CLANG_MODULE_CACHE_PATH" not in env and not os.access(Path.home() / "Library" / "Caches", os.W_OK):
            env["CLANG_MODULE_CACHE_PATH"] = f"/tmp/agymonitor-clang-module-cache-{os.getuid()}"
        with tempfile.TemporaryDirectory() as folder:
            binary = Path(folder) / "check-style"
            subprocess.run([
                "swiftc", "-j", "4", *sorted(root.glob("Sources/Core_*.swift")),
                "Sources/Theme.swift", "Sources/AGYLogo.swift", "Sources/AgentSourceGlyph.swift",
                "Tests/Fixtures/AgentSourceStyleTests.swift", "-o", binary,
            ], cwd=root, env=env, check=True)
            subprocess.run([binary], check=True)
