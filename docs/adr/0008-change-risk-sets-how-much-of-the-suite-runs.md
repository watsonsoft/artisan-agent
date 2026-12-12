# Change risk sets how much of the suite runs

A change runs its test selection, not the full suite, unless its change risk is high. The worker runs the floor at hand-in: the tests that name the files it changed, plus the guard tests. The verifier, which is independent of the worker, judges the change risk (low, medium or high) and adds tests for indirect effects. It runs only the tests it added, or the full suite when the risk is high. A path's floor in the project config can raise the risk but never lower it. A merge gate runs the test selection on CI when every ticket in its batch is low risk, and the full suite otherwise. The end gate runs the full suite on the integration branch before the PR to main, so nothing reaches main without a full run. Test selection is on by default (`test_selection: on`). `shadow` (computed and compared, never gating) and `off` remain settings.

It applies to a local merge gate as to a CI one. A project turns it on by recording a `selected_tests_command`, which project setup drafts and proves (a broken test inside the selection fails it, and a selection of one test runs only that test). With no such command, every run is the full suite. The project owns its risk floors, on its `areas`. The plugin ships only generic defaults, such as docs-only changes being low, which a project can override.

A miss is a test outside the selection that fails at the end gate, or shows up as a red base at a later full-suite gate. The run finds the ticket by splitting the merges since the last full green run and retesting them, and fixes it forward: a high-risk rework ticket in the run, which the end gate waits for. The ticket stays merged, so tickets built on it keep their work. From then on, every change in that run is at least medium risk, so its gates run the full suite. The failing test joins the floor for the paths that ticket changed. The retro reviews each miss, proposes the fix (a floor path, a tighter area, a prompt change), and recommends `shadow` for a project whose misses rise.

In run p717-1210 the full suite ran at least twice for every ticket, however small: at hand-in (#406) and at the merge gate. Over 44 attempts the hand-in suites took 395 minutes and the merge gates 325 minutes. A one-file change spent 10 to 35 minutes on each run, and five workers running the suite at once beside the CI pool pushed the PC's load to about 130. Decided in a grill with the Artisan, 2026-12-10.

## Considered Options

- **The full suite at hand-in and at every gate (status quo, #406):** catches a distant break before the merge gate, but costs every ticket two full runs whatever its size.
- **Drop the hand-in suite and keep the full gate:** saves the hand-in minutes, but leaves the gate minutes that hold up merges, and gives no measure of how risky a change is.
- **The worker selects its own tests:** cheapest and best informed, but the worker would set its own exam.
- **Shadow first, with the Artisan switching on:** no late discovery, but the savings wait until enough runs have passed. The end gate's full run makes a miss a late fix, not a shipped break.
- **On by default, with the verifier judging risk, the floor underneath, the full suite at the end gate, and automatic tightening after a miss (chosen).**

## Consequences

- This amends ADR 0006. A check still runs once per tree, but a low-risk tree may be vouched for by its test selection on CI, and the full suite vouches for the run's integration branch at the end gate.
- A miss costs more than an early failure: tickets built on the merge may need rework, and the bisect covers the run. The tightening after the first miss limits this to one late fix per run.
- The verifier's stage takes longer, because it runs the tests it added or the full suite. The worker's hand-in gets much shorter.
- The retro reports the miss rate and the minutes saved.
