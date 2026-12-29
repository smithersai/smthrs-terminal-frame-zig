#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
sha256sum -c sources.sha256
node compare.mjs
