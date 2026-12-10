# shellcheck shell=bash
# The one definition of how a ticket's expected_files entries are matched
# (skills/implement-plan/references/parallel-waves.md, "Expected files"):
# paths from the repo root; an entry ending in "/" covers everything under it;
# any other entry is a file. Sourced by wave-width.sh (wave width) and
# gate-plan.sh (areas, #77), so a path means the same to both. Prepend
# "$PATHS_JQ" to a jq filter.
#   path_under(a; b): a equals b, or b is a directory ("/"-ended) holding a
#   paths_overlap(x; y): for two expected_files lists, the first shared path
#     (the narrower of the pair), null when none, "unknown" when either list
#     is null (a ticket that declares none overlaps everything). wave.sh uses
#     it too, for the retry brief's merged-since line (#708).
PATHS_JQ='
  def path_under($a; $b): $a == $b or ($b | endswith("/")) and ($a | startswith($b));
  def paths_overlap($x; $y):
    if $x == null or $y == null then "unknown"
    else first($x[] as $a | $y[] as $b | select(path_under($a; $b) or path_under($b; $a))
               | if path_under($a; $b) then $a else $b end) // null end;
'
