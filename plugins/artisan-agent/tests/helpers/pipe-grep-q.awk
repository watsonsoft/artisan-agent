# Prints file:line: text for each line that pipes echo or printf straight into
# grep -q (any flag bundle holding q, --quiet or --silent; egrep and fgrep
# too). grep -q exits on its first match, so a writer still writing then takes
# SIGPIPE, and under pipefail the pipeline fails though grep matched (#737,
# #742). Read the input with a here-string instead: grep -q PATTERN <<<"$text".
# Only a direct pipe is flagged: a line continuation, or a stage between the
# writer and grep -q, is not.
# Comment lines are skipped, so a comment may name the pattern.
/^[[:space:]]*#/ { next }
/(^|[^[:alnum:]_])(echo|printf)[[:space:]][^|]*\|[[:space:]]*[ef]?grep([[:space:]]+-[[:alpha:]]+)*[[:space:]]+(-[[:alpha:]]*q|--quiet|--silent)/ {
  print FILENAME ":" FNR ": " $0
}
