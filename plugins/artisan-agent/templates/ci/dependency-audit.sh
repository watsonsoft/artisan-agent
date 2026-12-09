#!/usr/bin/env bash
# The dependency audit (artisan-agent #557), with OSV-Scanner. Self-contained,
# so CI runs it without the plugin.
#
# Usage: dependency-audit.sh gate [--base REF]
#        dependency-audit.sh full
#   gate  the merge gate's audit: fails only on an advisory against a
#         dependency this tree adds or bumps since it left REF (default: a pull
#         request's base branch, else origin's default branch; on that branch
#         itself, since the commit before). Both sides are scanned now, so a new advisory against an old dependency passes.
#   full  every dependency: the scheduled check's audit of main.
#
# With no osv-scanner on PATH it downloads the pinned release below, because a
# scheduled check's runner has no toolchain.
#
# Exit status: 0 clean, 1 advisories, 2 couldn't audit (never a pass).

set -euo pipefail

version=2.7.1

die() { echo "dependency-audit: $*" >&2; exit 2; }

# The pinned release into $tmp, run only when its checksum matches.
install_scanner() {
  local asset= sum=
  case "$(uname -s) $(uname -m)" in
    "Linux x86_64") asset=linux_amd64 sum=fb7dab19a8bd9bbe5c3189f09d4b7ee1820c9553a23bac202648a56efd2f6ee8 ;;
    "Linux aarch64") asset=linux_arm64 sum=983d22fbad9724514e3fcc6acc83b5fa64c5ffa6b0d9f510028f22c1b223ff81 ;;
    "Darwin x86_64") asset=darwin_amd64 sum=b8420d5485ba792626315f1bf9a5a2046e971d38eea75bf9090c38852dbc3b1b ;;
    "Darwin arm64") asset=darwin_arm64 sum=b22c02877a811c8f78956e8643efa554932b7378f590d13f8e97d4e9448a29f3 ;;
    *) die "no osv-scanner on PATH, and no pinned release for $(uname -sm)" ;;
  esac
  scanner=$tmp/osv-scanner
  python3 -I -c 'import hashlib, sys, urllib.request
url, path, want = sys.argv[1:]
data = urllib.request.urlopen(url, timeout=120).read()
if hashlib.sha256(data).hexdigest() != want:
    sys.exit("checksum mismatch")
open(path, "wb").write(data)' \
    "https://github.com/google/osv-scanner/releases/download/v$version/osv-scanner_$asset" "$scanner" "$sum" ||
    die "no osv-scanner $version: the download or its checksum failed"
  chmod +x "$scanner"
}

# scan DIR OUT: one line per vulnerable package in DIR, tab-separated:
# lockfile (relative to DIR), ecosystem, name, version, advisory ids.
scan() {
  local dir= status=0
  dir=$(cd "$1" && pwd -P)
  (cd "$dir" && "$scanner" scan source --recursive --allow-no-lockfiles --format json .) >"$tmp/scan.json" 2>"$tmp/scan.err" || status=$?
  # 1 is "found advisories"; anything above is a scan that didn't finish.
  [ "$status" -le 1 ] || { cat "$tmp/scan.err" >&2; die "osv-scanner exited $status"; }
  jq -r --arg root "$dir/" '.results[] | (.source.path | ltrimstr($root)) as $file | .packages[]
    | [$file, .package.ecosystem, .package.name, .package.version, ([.groups[].ids[]] | join(", "))] | @tsv' \
    "$tmp/scan.json" >"$2" || die "can't read osv-scanner's report"
}

report() { # FILE HEADING
  [ -s "$1" ] || return 0
  echo "$2" >&2
  awk -F'\t' '{ printf "  %s %s (%s, %s): %s\n", $3, $4, $2, $1, $5 }' "$1" >&2
  exit 1
}

command=${1:-}
[ $# -eq 0 ] || shift
ref=
case "$command" in
  gate)
    if [ "${1:-}" = --base ]; then
      [ $# -ge 2 ] || die "--base wants a ref"
      ref=$2
      shift 2
    fi
    ;;
  full) ;;
  *) die "usage: dependency-audit.sh gate [--base REF] | full" ;;
esac
[ $# -eq 0 ] || die "$command doesn't take: $*"

root=$(git rev-parse --show-toplevel) || die "not in a git repository"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
scanner=$(command -v osv-scanner) || install_scanner

if [ "$command" = full ]; then
  scan "$root" "$tmp/head"
  report "$tmp/head" "dependency-audit: vulnerable dependencies:"
  echo "dependency-audit: no known advisories"
  exit 0
fi

if [ -z "$ref" ]; then
  ref=origin/${GITHUB_BASE_REF:-HEAD}
  # actions/checkout sets no origin/HEAD.
  [ "$ref" != origin/HEAD ] || git -C "$root" rev-parse -q --verify "$ref" >/dev/null || ref=origin/main
fi
base=$(git -C "$root" merge-base HEAD "$ref") ||
  die "no merge base with $ref: fetch the full history (fetch-depth: 0) or pass --base"
# On the base branch itself (a push to main), the change is the last commit.
if [ "$base" = "$(git -C "$root" rev-parse HEAD)" ]; then
  base=$(git -C "$root" rev-parse -q --verify 'HEAD^1') || base=$(git -C "$root" rev-parse HEAD)
fi
# Every committed file, whatever .gitattributes leaves out of an archive.
GIT_INDEX_FILE="$tmp/index" git -C "$root" read-tree "$base" &&
  GIT_INDEX_FILE="$tmp/index" git -C "$root" checkout-index --all --prefix="$tmp/base/" ||
  die "can't read the tree at $base"
mkdir -p "$tmp/base"
scan "$tmp/base" "$tmp/before"
scan "$root" "$tmp/head"
# Added or bumped: a lockfile's package and version the base didn't have. A
# renamed lockfile is the same lockfile.
git -C "$root" -c core.quotePath=false diff -M --name-status --diff-filter=R "$base" >"$tmp/renames"
awk -F'\t' 'FILENAME == ARGV[1] { moved[$2] = $3; next }
  FILENAME == ARGV[2] { file = ($1 in moved) ? moved[$1] : $1; seen[file, $2, $3, $4] = 1; next }
  !(($1, $2, $3, $4) in seen)' "$tmp/renames" "$tmp/before" "$tmp/head" >"$tmp/new"
report "$tmp/new" "dependency-audit: this change adds or bumps vulnerable dependencies:"
echo "dependency-audit: nothing added or bumped since $ref has a known advisory"
