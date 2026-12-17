#!/usr/bin/env bash
# Unit, tool and stdio-protocol tests for pkgs/scooter-mcp against a fake Scooter.
set -euo pipefail
cd "$(dirname "$0")/../.."
node --test tests/scooter-mcp/*.test.mjs
