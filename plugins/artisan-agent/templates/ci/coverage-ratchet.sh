#!/usr/bin/env bash
# The coverage ratchet (artisan-agent #551): fails when coverage is below the
# floor committed in the repo. Self-contained, so CI runs it without the plugin.
#
# Usage: coverage-ratchet.sh [--floor-file F] <command>
#   init  (--percent N | --report FILE)
#         write the floor, rounded down: an existing repo's measured coverage,
#         a new repo's team floor. Never changes a floor already there.
#   floor
#         print the floor, for a tool that has its own threshold flag
#         (pytest --cov-fail-under="$(coverage-ratchet.sh floor)").
#   check (--percent N | --report FILE)
#         the comparison step for a tool with no threshold flag.
#
# FILE is a kcov coverage.json (needs jq) or the Summary.xml that Unity's Code
# Coverage package writes. For any other tool, pass --percent.
# The floor file defaults to .artisan-agent/coverage-floor. Nothing here raises
# it: the Artisan does, by changing the file.
#
# Exit status: 0 ok, 1 below the floor (or init on a floor already set),
# 2 nothing to compare (usage, no floor, coverage that can't be read).

set -euo pipefail

die() { echo "coverage-ratchet: $*" >&2; exit 2; }

number() { [[ $1 =~ ^[0-9]+(\.[0-9]+)?$ ]]; }

read_report() {
  [ -f "$1" ] || die "no coverage report at $1"
  case "$1" in
    *.json) jq -er '.percent_covered' "$1" || die "$1 has no percent_covered" ;;
    *.xml) sed -n 's/.*<Linecoverage>\([^<%]*\)%\{0,1\}<\/Linecoverage>.*/\1/p' "$1" | sed -n 1p ;;
    *) die "can't read $1: pass --percent" ;;
  esac
}

read_floor() {
  local floor=
  [ -f "$floor_file" ] || die "no floor at $floor_file: run init"
  floor=$(tr -d '[:space:]' <"$floor_file")
  number "$floor" || die "$floor_file doesn't hold a number: $floor"
  echo "$floor"
}

floor_file=.artisan-agent/coverage-floor
if [ "${1:-}" = --floor-file ]; then
  [ $# -ge 2 ] || die "--floor-file wants a path"
  floor_file=$2
  shift 2
fi
command=${1:-}
[ $# -eq 0 ] || shift

case "$command" in
  floor) read_floor ;;
  init|check)
    [ $# -eq 2 ] || die "$command wants --percent N or --report FILE"
    case "$1" in
      --percent) percent=$2 ;;
      --report) percent=$(read_report "$2") ;;
      *) die "unknown option: $1" ;;
    esac
    number "$percent" || die "not a coverage percentage: '$percent'"
    if [ "$command" = init ]; then
      if [ -e "$floor_file" ]; then
        echo "coverage-ratchet: $floor_file is already set; only the Artisan changes it" >&2
        exit 1
      fi
      mkdir -p "$(dirname "$floor_file")"
      echo "${percent%.*}" >"$floor_file"
      echo "coverage-ratchet: floor set to ${percent%.*}%"
    else
      floor=$(read_floor)
      if awk -v p="$percent" -v f="$floor" 'BEGIN { exit !(p + 0 < f + 0) }'; then
        echo "coverage-ratchet: $percent% is below the floor of $floor%" >&2
        exit 1
      fi
      echo "coverage-ratchet: $percent% meets the floor of $floor%"
    fi
    ;;
  *) die "usage: coverage-ratchet.sh [--floor-file F] init|floor|check" ;;
esac
