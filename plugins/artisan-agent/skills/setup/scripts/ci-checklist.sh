#!/usr/bin/env bash
# The CI checklist (#196), as project setup prints it: the GitHub Actions
# adapter's `checklist` setup operation (scripts/ci-provider.sh, ADR 0007).
# Read-only.
#
# Usage: ci-checklist.sh [repo-dir]     (default: the current directory)
# Exit:  0 always when the directory exists; 2 on bad usage.
# Bash 3.2-safe.

set -u

repo=${1:-.}
[ $# -le 1 ] && [ -d "$repo" ] || { echo "usage: ci-checklist.sh [repo-dir]" >&2; exit 2; }
exec "$(cd "$(dirname "$0")" && pwd)/../../../scripts/ci-provider.sh" --provider github-actions checklist "$repo"
