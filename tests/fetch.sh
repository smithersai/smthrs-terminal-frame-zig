#!/usr/bin/env bash
# Retrieve only the two source files needed by the offline comparison.
set -euo pipefail
cd "$(dirname "$0")"
for entry in gui/35af53c3b97d54ff756e1cf6516b92172131112a/web smithers/ca6cf196374c4f0c77f6b3fdceff5bbbce9f6844; do
  dir="reference/${entry%%/*}"
  mkdir -p "$dir"
  for file in frame.ts protocol.ts; do
    curl --fail --silent --show-error --location --retry 3 \
      "https://raw.githubusercontent.com/smithersai/$entry/packages/smithers/ui/terminal-frame/src/$file" \
      -o "$dir/$file"
  done
done
sha256sum -c sources.sha256
