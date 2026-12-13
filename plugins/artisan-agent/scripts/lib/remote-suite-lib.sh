# The suite on another machine over ssh (#386, #406): a worker's full suite
# before hand-in runs this way (the merge gate's local fallback did too, until #461). The
# commit goes there as a git bundle into a fresh clone that is removed after,
# so nothing on the host has to be set up per project and two runs never
# share a checkout.
#
#   suite_host_setting DIR
#       The suite host a worker in DIR sends its full suite to (#543), or
#       nothing: suite_host in this machine's host.json (individual home),
#       with no default; "" there says none. A machine with no suite_host key
#       still reads the project's old ci_gate.fallback_host, until a setup
#       rerun rewrites it. Needs jq and SCRIPT_DIR (for config.sh).
#   suite_host_is_local HOST
#       This machine is HOST (#438): its short hostname or full hostname is
#       HOST, or HOST is one of this machine's own names: own_names in its
#       host.json (#570; machine-setup.sh suite-host --own-names), for a name
#       that isn't its hostname, such as the ssh alias the other machines use
#       for it, or one of the space-separated names in ARTISAN_SUITE_HOST_NAMES.
#   remote_host_up HOST
#       HOST answers ssh within 10 seconds, or is this machine (no ssh then).
#       Fails for an empty HOST.
#   remote_suite HOST DIR SHA CMD LOG [SETUP [SECS [LIMIT]]]
#       runs CMD (sh -c) on HOST in a clone of SHA from the repo at DIR,
#       output to LOG. SETUP, when given, is the project's worktree_setup
#       (#479): it runs first in the clone for at most SECS seconds (default
#       900), its output into LOG; a failure stops there with
#       REMOTE_SETUP_FAILED and a line "setup: `SETUP` exited N" (or
#       "setup: timeout after Ns: ...") ending LOG. The
#       clone has no main checkout, so ARTISAN_MAIN is DIR on this machine
#       and unset on another one. On this machine (suite_host_is_local) the
#       clone is made here, with no ssh and no bundle. Returns CMD's exit
#       status, REMOTE_SETUP_FAILED when SETUP failed, REMOTE_NO_CHECKOUT when
#       the clone could not be made there, 255 when the ssh link failed, or
#       REMOTE_NO_BUNDLE when the bundle could not be made here (before ssh).
#       LIMIT, when given, is the whole run's seconds there (#763): the clone,
#       the setup and CMD together. Past it the setup or CMD is stopped and
#       the return is 124. CMD that ends by itself writes a last line
#       "$SUITE_EXIT_MARK N" to LOG, so suite_stopped_at_limit LOG tells
#       the limit's 124 from CMD's own (#914).
#
# Portable to bash 3.2 (macOS) and Linux.

REMOTE_NO_CHECKOUT=86
REMOTE_NO_BUNDLE=87
REMOTE_SETUP_FAILED=88

# SUITE_TIMER: perl that runs its command (after the seconds) in a process
# group of its own and stops the whole group when the seconds are up (exit
# 124). For a host without `timeout` (macOS has none).
SUITE_TIMER='$n = shift; setpgrp(0, 0); $p = fork; exit 125 unless defined $p;
if (!$p) { exec @ARGV; exit 127 }
$SIG{ALRM} = sub { $SIG{TERM} = "IGNORE"; kill "TERM", -$$; exit 124 };
alarm $n; waitpid($p, 0); exit($? & 127 ? 128 + ($? & 127) : $? >> 8)'

# suite_timed_command CMD SECONDS: shell text that runs CMD (sh -c) for at
# most SECONDS, exiting 124 when it is stopped.
suite_timed_command() {
  local q=""
  q=$(printf '%s' "$1" | sed "s/'/'\\\\''/g")
  printf "if timeout 1 true >/dev/null 2>&1; then timeout %s sh -c '%s'; else perl -e '%s' %s sh -c '%s'; fi" \
    "$2" "$q" "$SUITE_TIMER" "$2" "$q"
}

# suite_clone_script CMD SETUP SECS [LIMIT]: the shell text run inside the
# clone: SETUP (if any) under its limit, then CMD. With LIMIT (whole seconds,
# #763), what is left of it (LIMIT less the seconds since T0, the epoch second
# the clone started, from the environment) caps SETUP, when less than SECS, and
# then CMD; stopped there, the script exits 124. Each runs under one timer, never
# nested: a nested timer's own process group would outlive the outer one.
suite_clone_script() {
  local cmd="$1" setup="$2" secs="${3:-900}" limit="${4:-}" q="" left=""
  case "$secs" in ''|*[!0-9]*|0) secs=900 ;; esac
  case "$limit" in
    ''|*[!0-9]*) limit="" ;;
    *) left=$(printf 'R=$((%s - $(date +%%s) + ${T0:-$(date +%%s)})); [ "$R" -gt 0 ] || R=1' "$limit") ;;
  esac
  if [ -n "$setup" ]; then
    q=$(printf '%s' "$setup" | sed "s/'/'\\\\''/g")
    printf "S='%s'\n" "$q"
    if [ -n "$limit" ]; then
      printf '%s\nif [ "$R" -lt %s ]; then SL=$R; else SL=%s; fi\n' "$left" "$secs" "$secs"
      printf '%s || { rc=$?; if [ $rc -eq 124 ] && [ "$SL" -lt %s ]; then echo "setup: stopped at the run'"'"'s limit: \\`$S\\`"; exit 124; fi; if [ $rc -eq 124 ]; then echo "setup: timeout after %ss: \\`$S\\` was killed"; else echo "setup: \\`$S\\` exited $rc"; fi; exit %s; }\n' \
        "$(suite_timed_command "$setup" '$SL')" "$secs" "$secs" "$REMOTE_SETUP_FAILED"
    else
      printf '%s || { rc=$?; if [ $rc -eq 124 ]; then echo "setup: timeout after %ss: \\`$S\\` was killed"; else echo "setup: \\`$S\\` exited $rc"; fi; exit %s; }\n' \
        "$(suite_timed_command "$setup" "$secs")" "$secs" "$REMOTE_SETUP_FAILED"
    fi
  fi
  if [ -z "$limit" ]; then printf '%s\n' "$cmd"; return; fi
  # CMD writes SUITE_EXIT_MARK and its own exit status when it ends by
  # itself. A 124 with no such line is the limit's (#914): telling them
  # apart by the wall clock misread a stopped run as red when the clock
  # stepped under load.
  printf '%s\n%s\n' "$left" "$(suite_timed_command "$cmd
r=\$?; echo \"$SUITE_EXIT_MARK \$r\"; exit \$r" '$R')"
}

# SUITE_EXIT_MARK: the line a command run under a LIMIT writes, with its exit
# status, when it ends by itself (suite_clone_script).
SUITE_EXIT_MARK='artisan-suite: the command exited'

# suite_stopped_at_limit LOG: whether a run that returned 124 under a LIMIT
# was stopped by it: its command never wrote SUITE_EXIT_MARK.
suite_stopped_at_limit() { ! grep -q "^$SUITE_EXIT_MARK " "$1" 2>/dev/null; }

# shellcheck source=capabilities-lib.sh
. "${BASH_SOURCE[0]%/*}/capabilities-lib.sh"

# suite_host_file: this machine's host.json.
suite_host_file() { printf '%s\n' "${ARTISAN_HOME:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/artisan-agent}/host.json"; }

suite_host_setting() {
  local f="" h=""
  f=$(suite_host_file)
  if [ -f "$f" ]; then
    if ! h=$(jq -r 'if has("suite_host") then "=" + (.suite_host // "") else "" end' "$f" 2>/dev/null); then
      echo "suite host: $f is not readable JSON" >&2; h=""
    fi
    case "$h" in =*) printf '%s\n' "${h#=}"; return 0 ;; esac
  fi
  h=$(cd "$1" && "$SCRIPT_DIR/config.sh" get ci_gate.fallback_host 2>/dev/null) || return 0
  jq -r '. // ""' <<<"$h"
}

suite_host_is_local() {
  local host="$1" n=""
  [ -n "$host" ] || return 1
  for n in $(hostname -s 2>/dev/null) $(hostname 2>/dev/null) ${ARTISAN_SUITE_HOST_NAMES:-}; do
    [ "$n" = "$host" ] && return 0
  done
  jq -e --arg h "$host" 'any(.own_names[]?; . == $h)' "$(suite_host_file)" >/dev/null 2>&1
}

# suite_host_capabilities HOST: what HOST can run (#575), as a JSON array:
# this machine's own when it is HOST, else HOST's OS and its own host.json,
# read over ssh. Non-zero when they can't be read.
suite_host_capabilities() {
  local out="" os="" declared=""
  if suite_host_is_local "$1"; then
    out=$("$SCRIPT_DIR/merge-gate.sh" show) || return 1
    jq -c .capabilities <<<"$out"; return
  fi
  out=$(ssh -n -o ConnectTimeout=10 -o BatchMode=yes "$1" \
    'uname -s; f="${ARTISAN_HOME:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/artisan-agent}/host.json"; if [ -f "$f" ]; then cat "$f"; else echo "{}"; fi' 2>/dev/null) || return 1
  case ${out%%$'\n'*} in
    Darwin) os=macos ;;
    MINGW* | MSYS* | CYGWIN*) os=windows ;;
    *) os=linux ;;
  esac
  declared=$(tail -n +2 <<<"$out" | jq -ce '.capabilities // []') || return 1
  capabilities_of "$os" "$declared"
}

# local_suite DIR SHA CMD LOG [SETUP [SECS [LIMIT]]]: remote_suite's
# clone-run-remove, on this machine.
local_suite() {
  local dir="$1" sha="$2" cmd="$3" log="$4" setup="${5:-}" secs="${6:-}" limit="${7:-}" rc=0 d="" ref="" t0=""
  ref="refs/artisan-gate/$sha" t0=$(date +%s)
  d=$(mktemp -d "${TMPDIR:-/tmp}/artisan-gate.XXXXXX") || return "$REMOTE_NO_CHECKOUT"
  git -C "$dir" update-ref "$ref" "$sha"
  if ! { git init -q "$d/w" && git -C "$d/w" fetch -q "$dir" "$ref" && git -C "$d/w" checkout -q --detach "$sha"; } >/dev/null 2>&1; then
    git -C "$dir" update-ref -d "$ref"; rm -rf "$d"; return "$REMOTE_NO_CHECKOUT"
  fi
  git -C "$dir" update-ref -d "$ref"
  (cd "$d/w" && T0="$t0" ARTISAN_MAIN="$dir" sh -c "$(suite_clone_script "$cmd" "$setup" "$secs" "$limit")") >"$log" 2>&1 || rc=$?
  # Shadow mode (#846): the files the suite wrote that match ARTISAN_COLLECT_GLOB
  # are kept in ARTISAN_COLLECT_DIR, since the clone is removed.
  if [ -n "${ARTISAN_COLLECT_DIR:-}" ] && [ -n "${ARTISAN_COLLECT_GLOB:-}" ]; then
    # shellcheck disable=SC2086
    ( cd "$d/w" && shopt -s nullglob && set -- $ARTISAN_COLLECT_GLOB \
        && { [ $# -eq 0 ] || tar -cf - "$@" | tar -xf - -C "$ARTISAN_COLLECT_DIR"; } ) >/dev/null 2>&1 || true
  fi
  rm -rf "$d"
  return "$rc"
}

remote_host_up() {
  [ -n "$1" ] || return 1
  ! suite_host_is_local "$1" || return 0
  ssh -n -o ConnectTimeout=10 -o BatchMode=yes "$1" true >/dev/null 2>&1
}

remote_suite() {
  local host="$1" dir="$2" sha="$3" cmd="$4" log="$5" setup="${6:-}" secs="${7:-}" limit="${8:-}"
  if suite_host_is_local "$host"; then local_suite "$dir" "$sha" "$cmd" "$log" "$setup" "$secs" "$limit"; return; fi
  local ref="refs/artisan-gate/$sha" bundle="" rc=0 q=""
  bundle=$(mktemp "${TMPDIR:-/tmp}/artisan-gate.XXXXXX")
  git -C "$dir" update-ref "$ref" "$sha"
  git -C "$dir" bundle create -q "$bundle" "$ref" >/dev/null 2>&1 || rc=$REMOTE_NO_BUNDLE
  git -C "$dir" update-ref -d "$ref"
  if [ "$rc" -ne 0 ]; then rm -f "$bundle"; return "$rc"; fi
  q=$(printf '%s' "$(suite_clone_script "$cmd" "$setup" "$secs" "$limit")" | sed "s/'/'\\\\''/g")
  ssh -o ConnectTimeout=10 -o BatchMode=yes "$host" "T0=\$(date +%s); export T0; d=\$(mktemp -d) && cat >\"\$d/gate.bundle\" && git init -q \"\$d/w\" && cd \"\$d/w\" \
    && git fetch -q \"\$d/gate.bundle\" $ref && git checkout -q --detach $sha || { rm -rf \"\$d\"; exit $REMOTE_NO_CHECKOUT; }
    sh -c '$q'; rc=\$?; cd /; rm -rf \"\$d\"; exit \$rc" \
    <"$bundle" >"$log" 2>&1 || rc=$?
  rm -f "$bundle"
  return "$rc"
}
