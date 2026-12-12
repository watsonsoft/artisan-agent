# A check runs once per tree, and only CI vouches for a merge

A check runs once per tree. The worker runs the recorded checks once at hand-in, on its final commit. The verifier reuses those results and reruns one check, picked at random, as a spot check. The merge gate runs only when merges have produced a tree nothing has tested, and the only earlier result it reuses is a run the CI provider confirms by commit.

Results are reused through a results ledger. Each entry is keyed by tree, command and environment, and is written by the check runner, never by an agent, from a fresh checkout of a committed tree. Checks marked non-hermetic are never reused across environments. When a spot check disagrees with the ledger, every entry from that worker attempt is thrown away, the verifier reruns all checks, and a finding is filed.

On chorebucks (2026-12-06), one ticket's checks ran up to five times: the worker's checks, the worker's full suite, the worker's CI run, the verifier's checks and the merge gate. The first four mostly tested the same tree, because the verifier checks out the worker's commit and the worker merges the integration branch before hand-in (#269). Each layer had been added after its own failure. Decided on #537, map #508.

## Considered Options

- **Every stage reruns every check (status quo):** no stage trusts another, but four of five runs repeat the same tree, and none adds an independent verdict beyond the merge gate's.
- **Reuse any result in the worker's evidence:** fastest, but it trusts text an agent could write.
- **Drop the verifier's checks and rely on CI alone:** nothing would check results from the worker's own machine before merge, so a bad result would surface only as a failed attempt at the merge gate.
- **Reuse ledger results, spot-check one, CI-confirmed results only at the merge gate (chosen):** every merged tree keeps a verdict no agent produced, and the verifier's independent rerun costs one check, not all of them.

## Consequences

- A merge gate in local mode can't reuse anything, so it runs the suite every time.
- Each ticket's record carries seconds per stage, so the retro can measure the effect of this decision.
- Amended by ADR 0008: change risk decides whether a tree runs its test selection or the full suite at hand-in and at the merge gate. The end gate runs the full suite on the integration branch.
