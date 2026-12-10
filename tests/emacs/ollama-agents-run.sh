#!/usr/bin/env bash
# Tests for shared/emacs/ollama-agents.nix. Extracts its elisp with pkgs faked
# (no build) and runs the ERT suite in batch Emacs.
set -euo pipefail
cd "$(dirname "$0")/../.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
nix eval --raw --impure --expr \
  '(import ./shared/emacs/ollama-agents.nix { pkgs = { opencode = "/test-opencode"; }; contextLength = 32768; defaultModel = "gemma4:12b"; })' \
  > "$tmp/ollama-agents.el"
OLLAMA_AGENTS_EL="$tmp/ollama-agents.el" \
  emacs -Q --batch -l ert -l tests/emacs/ollama-agents-test.el \
  -f ert-run-tests-batch-and-exit
