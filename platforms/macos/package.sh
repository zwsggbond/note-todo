#!/usr/bin/env bash
# Keep all packaging paths consistent, including embedded update frameworks.
set -euo pipefail
exec bash "$(cd "$(dirname "$0")" && pwd)/build-swiftpm.sh" "$@"
