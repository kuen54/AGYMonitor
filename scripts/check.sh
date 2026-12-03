#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

BUILD_CHECK=0
for arg in "$@"; do
    if [ "$arg" = "--build" ]; then
        BUILD_CHECK=1
    fi
done

echo "🔎 [1/4] Linting Info.plist..."
plutil -lint Info.plist

echo "🐍 [2/4] Syntax-checking Golden Oracle & Python test suites..."
/usr/bin/python3 -m py_compile Tests/Fixtures/reference_scanner.py Tests/test_*.py

echo "🧪 [3/4] Running Python unit & parity tests..."
/usr/bin/python3 -m unittest discover -s Tests -p "test_*.py" -v

echo "🧪 [4/4] Running AGYCore Swift unit tests..."
swift test

if [ "$BUILD_CHECK" = "1" ]; then
    echo "🔨 [--build] Building universal app bundle & verifying signature..."
    bash build.sh --skip-dmg
    if [ -n "$(find build/AGYMonitor.app -name '*.py')" ]; then
        echo "❌ ERROR: Found Python file(s) inside build/AGYMonitor.app (v3.0+ must ship zero Python):"
        find build/AGYMonitor.app -name '*.py'
        exit 1
    fi
    codesign --verify --deep --strict build/AGYMonitor.app
    echo "✅ App bundle build, zero-Python bundle guard & strict codesign verification passed!"
fi

echo "✅ All AGYMonitor checks passed!"
