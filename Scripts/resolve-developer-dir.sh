#!/usr/bin/env bash
# Sources DEVELOPER_DIR from Xcode when active xcode-select points to bare CommandLineTools
# (required for SwiftUI macro plugins and XCTest on macOS).

if [[ -z "${DEVELOPER_DIR:-}" ]]; then
  _forcas_dev_dir="$(xcode-select -p 2>/dev/null || true)"
  if [[ "$_forcas_dev_dir" == *"CommandLineTools"* || -z "$_forcas_dev_dir" ]]; then
    for _candidate in \
      /Applications/Xcode.app/Contents/Developer \
      /Applications/Xcode-beta.app/Contents/Developer
    do
      if [[ -d "$_candidate" ]]; then
        export DEVELOPER_DIR="$_candidate"
        break
      fi
    done
  fi
fi
