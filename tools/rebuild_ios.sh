#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
sed -i "" "/\/\/ build_stamp/d" ios/ios_platform.m && echo "// build_stamp $(date +%s)" >> ios/ios_platform.m
python -X utf8 -B tools/build_ios.py --host-only --jobs 8
python -X utf8 -B tools/package_ios.py
