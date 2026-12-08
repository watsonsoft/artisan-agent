#!/usr/bin/env bash
# The architecture sketch /artisan-agent:ci shows (#553): scan a repo into one
# row per component, and keep the sketch in .artisan-agent/ci.md.
#
# Usage: ci-sketch.sh scan  [--repo DIR]   print the scanned rows as JSON
#        ci-sketch.sh write [--repo DIR]   rows JSON on stdin -> ci.md's sketch
#        ci-sketch.sh read  [--repo DIR]   print the recorded rows as JSON
#        ci-sketch.sh diff  [--repo DIR]   what the repo changed since the
#                                          sketch was written
#
# A row is {component, path, stack, io, journeys, deploy}. A cell no file
# states is "", never guessed. read exits 3 when ci.md has no sketch.
# The work is in ci_sketch.py beside this script.
set -euo pipefail
exec python3 "$(cd "$(dirname "$0")" && pwd)/ci_sketch.py" "$@"
