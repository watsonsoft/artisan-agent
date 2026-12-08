# Static check (#590): "capability" is a machine's, and a CI provider's
# optional feature is a "provider feature". The glossary defines both, each
# with words to avoid, and the ADR and references that describe the provider
# contract never call its optional features capabilities.
# Bash 3.2-safe: grep only.

ROOT="$PLUGIN_ROOT/../.."
GLOSSARY="$ROOT/GLOSSARY.md"

# The provider-side docs: none of them may say "optional capability".
provider_docs() {
  printf '%s\n' \
    "$ROOT/docs/adr/0007-ci-goes-through-a-provider-seam.md" \
    "$PLUGIN_ROOT/references/checks.md" \
    "$PLUGIN_ROOT/scripts/README.md" \
    "$PLUGIN_ROOT/scripts/ci-provider.sh"
}

test_the_glossary_defines_both_terms_with_words_to_avoid() {
  local g=""
  g=$(cat "$GLOSSARY")
  assert_contains "$g" "**Capability**:
A thing a machine has that a check can need"
  assert_contains "$g" "**Provider feature**:
An optional operation a CI provider's adapter may offer"
  # Each entry's _Avoid_ line follows its definition.
  assert_eq "1" "$(grep -A2 '^\*\*Capability\*\*:' "$GLOSSARY" | grep -c '^_Avoid_: .*feature')"
  assert_eq "1" "$(grep -A2 '^\*\*Provider feature\*\*:' "$GLOSSARY" | grep -c '^_Avoid_: .*capability')"
}

test_the_provider_docs_call_its_optional_features_provider_features() {
  local f="" hits=""
  for f in $(provider_docs); do
    [ -f "$f" ] || fail "missing $f"
    hits="$hits$(grep -nIi 'optional capabilit' "$f" | sed "s|^|$f:|" || true)"
  done
  [ -z "$hits" ] || fail "a provider's optional feature is called a capability:
$hits"
  assert_contains "$(cat "$ROOT/docs/adr/0007-ci-goes-through-a-provider-seam.md")" "provider feature"
}

test_the_adr_keeps_capability_for_nothing_but_machines() {
  assert_eq "0" "$(grep -ci 'capabilit' "$ROOT/docs/adr/0007-ci-goes-through-a-provider-seam.md" || true)"
}
