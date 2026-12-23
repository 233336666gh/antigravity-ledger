#!/bin/bash
set -eu
cd "$(dirname "$0")"
swiftc -D TESTING -swift-version 6 -target arm64-apple-macosx15.0 Source/*.swift Tests.swift -o RunTests
./RunTests "$@"
