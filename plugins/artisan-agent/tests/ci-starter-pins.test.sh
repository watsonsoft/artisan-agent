# whole-tree rule: every starter workflow template pins its third-party actions by commit SHA (#555)

test_the_templates_pin_every_action_by_sha() {
  local f="" bad=""
  for f in "$PLUGIN_ROOT"/templates/ci/github-actions/*.yml; do
    bad=$(grep -E '^[[:space:]]*-?[[:space:]]*uses:' "$f" | grep -vE 'uses: [^@ ]+@[0-9a-f]{40}( |$)' || true)
    [ -z "$bad" ] || fail "$f has an unpinned action: $bad"
  done
}

