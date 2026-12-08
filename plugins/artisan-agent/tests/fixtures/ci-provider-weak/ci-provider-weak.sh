# A fake CI provider with fewer provider features (#541): the GitHub adapter,
# over the fake gh, with every provider feature removed. WEAK_KEEP names the
# provider features to keep (runner_signals). A test copies it beside the
# adapters in a copy of the plugin's scripts. With $FAKE_GH_DIR/ci-red-once,
# only the first run started sees ci-red-if-file, so a second run of the same
# commit passes.
source "$(dirname "${BASH_SOURCE[0]}")/ci-provider-github-actions.sh"

eval "weak_ga_$(declare -f op_start)"
op_start() {
  local rc=0
  weak_ga_op_start "$@" || rc=$?
  [ ! -f "$FAKE_GH_DIR/ci-red-once" ] || rm -f "$FAKE_GH_DIR/ci-red-if-file"
  return "$rc"
}

unset -f op_rerun_failed op_test_report op_infra_failure op_step_summary op_api_budget
case " ${WEAK_KEEP:-} " in *" runner_signals "*) ;; *) unset -f op_runner_shortage ;; esac

op_capabilities() {
  jq -nc --arg keep " ${WEAK_KEEP:-} " '{provider: "weak", rerun_failed: false, test_report: false,
    infra_signals: false, runner_signals: ($keep | contains(" runner_signals ")), api_budget: false}'
}
