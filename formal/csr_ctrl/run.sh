#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../.."
WORK="${1:-/tmp/formal_csr_ctrl}"
rm -rf "$WORK"
sby -f -d "$WORK" formal/csr_ctrl/proof.sby
