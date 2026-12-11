# Prints file:line: text for each line that pipes echo or printf into grep -q
# (any flag bundle holding q, --quiet or --silent; egrep and fgrep too),
# straight or through any number of middle stages. grep -q exits on its first
# match, so a writer or middle stage still writing then takes SIGPIPE, and
# under pipefail the pipeline fails though grep matched (#737, #742, #762).
# Read the input with a here-string instead: grep -q PATTERN <<<"$text".
# A line ending in a backslash is joined to the next before the check, and a
# hit on a continued line is reported at its first line. An || is not a pipe.
# Comment lines are skipped, so a comment may name the pattern.
function check(text, line) {
  if (text ~ /(^|[^[:alnum:]_])(echo|printf)[[:space:]][^|]*\|([^|]+\|)*[[:space:]]*[ef]?grep([[:space:]]+-[[:alpha:]]+)*[[:space:]]+(-[[:alpha:]]*q|--quiet|--silent)/)
    print FILENAME ":" line ": " text
}
FNR == 1 { held = ""; start = 0 }
held == "" && /^[[:space:]]*#/ { next }
{
  if (held == "") start = FNR
  if ($0 ~ /\\$/) { held = held substr($0, 1, length($0) - 1) " "; next }
  check(held $0, start)
  held = ""
}
END { if (held != "") check(held, start) }
