#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
CHECK_DIR="$(mktemp -d)"
trap 'rm -rf "$CHECK_DIR"' EXIT
swiftc -parse-as-library Sources/SnapperKit/Updates/AutomaticUpdateScheduler.swift Tools/UpdateSchedulerCheck.swift -o "$CHECK_DIR/scheduler"
"$CHECK_DIR/scheduler"
