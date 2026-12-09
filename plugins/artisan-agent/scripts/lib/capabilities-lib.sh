# shellcheck shell=bash
# What a machine can run (#542), for merge-gate.sh and remote-suite-lib.sh.

# capabilities_of OS DECLARED_JSON: the OS, then the declared capabilities. ci
# is no machine's, and an OS name is only ever detected, so both are dropped
# from what is declared.
capabilities_of() {
  jq -nc --arg os "$1" --argjson d "$2" '[$os] + ($d - ["ci", "macos", "linux", "windows"])'
}
