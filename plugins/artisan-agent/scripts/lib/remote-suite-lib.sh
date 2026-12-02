# The suite on another machine over ssh (#386, #406): a worker's full suite
# before hand-in runs this way (the merge gate's local fallback did too, until #461). The
# commit goes there as a git bundle into a fresh clone that is removed after,
# so nothing on the host has to be set up per project and two runs never
# share a checkout.
#
#   suite_host_is_local HOST
#       This machine is HOST (#438): its short hostname or full hostname is
#       HOST, or HOST is one of the space-separated names in
#       ARTISAN_SUITE_HOST_NAMES (the machine setting for a host whose name
#       isn't its hostname: the home PC is "home-wsl" to the other machines).
#   remote_host_up HOST
#       HOST answers ssh within 10 seconds, or is this machine (no ssh then).
#       Fails for an empty HOST.
#   remote_suite HOST DIR SHA CMD LOG
#       runs CMD (sh -c) on HOST in a clone of SHA from the repo at DIR,
#       output to LOG. On this machine (suite_host_is_local) the clone is made
#       here, with no ssh and no bundle. Returns CMD's exit status, REMOTE_NO_CHECKOUT when the
#       clone could not be made there, 255 when the ssh link failed, or
#       REMOTE_NO_BUNDLE when the bundle could not be made here (before ssh).
#
# Portable to bash 3.2 (macOS) and Linux.

REMOTE_NO_CHECKOUT=86
REMOTE_NO_BUNDLE=87

suite_host_is_local() {
  local host="$1" n=""
  [ -n "$host" ] || return 1
  for n in $(hostname -s 2>/dev/null) $(hostname 2>/dev/null) ${ARTISAN_SUITE_HOST_NAMES:-}; do
    [ "$n" = "$host" ] && return 0
  done
  return 1
}

# local_suite DIR SHA CMD LOG: remote_suite's clone-run-remove, on this machine.
local_suite() {
  local dir="$1" sha="$2" cmd="$3" log="$4" rc=0 d="" ref=
  ref="refs/artisan-gate/$sha"
  d=$(mktemp -d "${TMPDIR:-/tmp}/artisan-gate.XXXXXX") || return "$REMOTE_NO_CHECKOUT"
  git -C "$dir" update-ref "$ref" "$sha"
  if ! { git init -q "$d/w" && git -C "$d/w" fetch -q "$dir" "$ref" && git -C "$d/w" checkout -q --detach "$sha"; } >/dev/null 2>&1; then
    git -C "$dir" update-ref -d "$ref"; rm -rf "$d"; return "$REMOTE_NO_CHECKOUT"
  fi
  git -C "$dir" update-ref -d "$ref"
  (cd "$d/w" && sh -c "$cmd") >"$log" 2>&1 || rc=$?
  rm -rf "$d"
  return "$rc"
}

remote_host_up() {
  [ -n "$1" ] || return 1
  ! suite_host_is_local "$1" || return 0
  ssh -n -o ConnectTimeout=10 -o BatchMode=yes "$1" true >/dev/null 2>&1
}

remote_suite() {
  local host="$1" dir="$2" sha="$3" cmd="$4" log="$5"
  if suite_host_is_local "$host"; then local_suite "$dir" "$sha" "$cmd" "$log"; return; fi
  local ref="refs/artisan-gate/$sha" bundle="" rc=0 q=""
  bundle=$(mktemp "${TMPDIR:-/tmp}/artisan-gate.XXXXXX")
  git -C "$dir" update-ref "$ref" "$sha"
  git -C "$dir" bundle create -q "$bundle" "$ref" >/dev/null 2>&1 || rc=$REMOTE_NO_BUNDLE
  git -C "$dir" update-ref -d "$ref"
  if [ "$rc" -ne 0 ]; then rm -f "$bundle"; return "$rc"; fi
  q=$(printf '%s' "$cmd" | sed "s/'/'\\\\''/g")
  ssh -o ConnectTimeout=10 -o BatchMode=yes "$host" "d=\$(mktemp -d) && cat >\"\$d/gate.bundle\" && git init -q \"\$d/w\" && cd \"\$d/w\" \
    && git fetch -q \"\$d/gate.bundle\" $ref && git checkout -q --detach $sha || { rm -rf \"\$d\"; exit $REMOTE_NO_CHECKOUT; }
    sh -c '$q'; rc=\$?; cd /; rm -rf \"\$d\"; exit \$rc" \
    <"$bundle" >"$log" 2>&1 || rc=$?
  rm -f "$bundle"
  return "$rc"
}
