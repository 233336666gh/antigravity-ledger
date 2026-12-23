#!/bin/bash
set -e
cd "$(dirname "$0")"
swiftc -O -whole-module-optimization -swift-version 6 -target arm64-apple-macosx15.0 Source/*.swift -o Ledger
