"""A gate's packet, from the run's state file: the full packet for the
`review-gate` issue (variant B) and the compressed view for the chat.

The rules: ${CLAUDE_PLUGIN_ROOT}/references/review-gates.md.

Usage:
  python3 -I packet.py header
      the slice gate body's table header, which chats.sh finds the role by.
  python3 -I packet.py cards < view.json
      the gate's decision cards as a JSON array: every decision the workers
      of the gate's tickets made alone (tickets.<t>.evidence.decisions), in
      ticket order, numbered from 1, each with its ticket.
  python3 -I packet.py uncertainties < view.json
      the gate's uncertainties as a JSON array, numbered from 1 in the order
      the packet lists them: [{uncertainty, ticket, from, text}], from the
      worker or the verifier. `triage <uncertainty>` names one by number.
  python3 -I packet.py body < view.json
      the issue body, top to bottom: header, summary line, decision cards,
      the risk gates folded into it, uncertainties, evidence by criterion (with guardrails applied, checks
      proven to fail, cost against estimate and the diffs), overall action.
  python3 -I packet.py folded < view.json
      the "## Folded risk gates" section: each risk gate the run folded into
      this gate (#241: review_gates with folded_into its id; "end" for the
      end gate), with what raised it and its cards; then "## Risk gates
      reviewed after the fact" (#705: after_the_fact true), each with the
      tickets built on it and its cards; then "## Gates carried
      to the end gate": the slice and risk gates a small clean run carried
      there (#407: carried true), each with its cards; nothing when none.
  python3 -I packet.py risk < view.json
      the "Risk" section of an urgent ticket's end gate packet: the escalation
      tests it meets (plan.tickets.<t>.escalation), or "No escalation tests met."
  python3 -I packet.py chat < view.json
      the compressed packet: a counts line, one table row per decision
      (low confidence in bold), a line naming its Human checks, then "Keep
      all, or name one to change."
  python3 -I packet.py checks < view.json
      the end gate's "Human checks" section: every check still open, and
      every one deferred past the run with who deferred it and why.

view.json is what gate.sh assembles:
  {"gate": {kind, slice, title, issue?, role, tickets: [t...],
            dependents: [{number, title}], problem?, solution?, cards?,
            left_run?: [{number, status, title}]},
   "state": <the state file>,
   "guardrails": "<guardrails.sh table output, or an empty string>",
   "provisional": "<questions.sh provisional output, or an empty string>",
   "human_checks": [{ticket, for, title, body, carried_from?, state?, deferral?}],
   "build": {commit, worktree, branch}}
human_checks and build are optional (wave-lib.sh human_checks_view); a slice
gate's packet gets a "Human checks" section only when it has one.

Standard-library Python 3.
"""
import json
import sys

# The decision record has two confidences; provisional is the low one.
LOW = {"provisional"}


def cell(text):
    """One table cell: no pipes, no line breaks."""
    if text is None or text == "":
        return "-"
    return " ".join(str(text).replace("|", "/").split())


def money(usd):
    return "-" if usd is None else "$%.2f" % float(usd)


def is_low(card):
    return str(card.get("confidence", "provisional")) in LOW


def ticket_label(state, t):
    title = state.get("plan", {}).get("tickets", {}).get(t, {}).get("title")
    return "#%s (%s)" % (t, title) if title else "#%s" % t


def evidence_of(state, t):
    return (state.get("tickets", {}).get(t, {}) or {}).get("evidence") or {}


def cards(view):
    gate, state = view["gate"], view["state"]
    out = []
    for t in gate["tickets"]:
        for d in evidence_of(state, t).get("decisions") or []:
            if not isinstance(d, dict):
                continue
            card = dict(d)
            card["card"] = len(out) + 1
            card["ticket"] = t
            card.setdefault("by", "worker %s" % t)
            out.append(card)
    return out


def uncertainties(view):
    """(ticket, from, text) per uncertainty, in the order they are numbered
    from 1. A gate recorded with its numbered uncertainties keeps them."""
    gate, state = view["gate"], view["state"]
    if isinstance(gate.get("uncertainties"), list):
        return [(u["ticket"], u["from"], u["text"]) for u in gate["uncertainties"]]
    rows = []
    for t in gate["tickets"]:
        ev = evidence_of(state, t)
        for u in ev.get("unsure") or []:
            rows.append((t, "worker", u))
        for u in (ev.get("verifier") or {}).get("unsure") or []:
            rows.append((t, "verifier", u))
    return rows


def proven(entry):
    """A criterion is proven when it is met and a test or check shows it."""
    ev = entry.get("evidence") or {}
    return bool(entry.get("met")) and bool(ev.get("tests") or ev.get("checks"))


def merge_gate_status(state, t):
    """A criterion only the merge gate can check (#174): the gate's result,
    from the ticket's suite record (wave.sh merge's local suite or CI run)."""
    k = state.get("tickets", {}).get(t) or {}
    suite = k.get("suite") or {}
    if suite.get("passed") is True or k.get("status") == "merged":
        result = "green"
        if suite.get("mode") == "ci" and suite.get("run_id"):
            result += ", CI run %s" % suite["run_id"] + (" (%s)" % suite["url"] if suite.get("url") else "")
    elif suite.get("passed") is False:
        result = "**red**"
    else:
        result = "not run yet"
    return "checked by the merge gate (run %s): %s" % (state.get("run_id") or "-", result)


def criteria(view):
    gate, state = view["gate"], view["state"]
    rows = []
    for t in gate["tickets"]:
        for a in evidence_of(state, t).get("acceptance") or []:
            rows.append((t, a))
    return rows


def headline(view, the_cards, unsure):
    low = sum(1 for c in the_cards if is_low(c))
    n = len(the_cards)
    line = "%d decision%s" % (n, "" if n == 1 else "s")
    if low:
        line += " (%d low confidence)" % low
    u = len(unsure)
    return line + ", %d uncertaint%s" % (u, "y" if u == 1 else "ies")


def blocked_list(gate):
    deps = gate.get("dependents") or []
    if not deps:
        return "none"
    return ", ".join(
        "#%s (%s)" % (d["number"], d["title"]) if d.get("title") else "#%s" % d["number"] for d in deps
    )


def left_run_line(gate):
    """The tickets of the gate that left the run (#164), or None."""
    left = gate.get("left_run") or []
    if not left:
        return None
    return "Left the run: %s. This slice can't be reviewed end to end; only what merged is here." % ", ".join(
        "#%s (%s, %s)" % (x["number"], x["title"], x["status"]) if x.get("title") else "#%s (%s)" % (x["number"], x["status"])
        for x in left)


def summary_lines(view):
    gate, state = view["gate"], view["state"]
    tickets = gate["tickets"]
    plan_tickets = state.get("plan", {}).get("tickets", {})
    problem = gate.get("problem") or "Build the %s slice: %s." % (
        gate.get("slice", "this"), ", ".join(ticket_label(state, t) for t in tickets))
    solution = gate.get("solution")
    if not solution:
        outs = [plan_tickets.get(t, {}).get("expected_output") for t in tickets]
        outs = [o for o in outs if o]
        solution = " ".join(outs) if outs else "Merged as %s." % ", ".join(
            "#%s at `%s`" % (t, str((state["tickets"].get(t) or {}).get("merge_commit") or "-")[:7]) for t in tickets)
    rows = criteria(view)
    met = sum(1 for _, a in rows if a.get("met"))
    prov = sum(1 for _, a in rows if proven(a))
    suites = [(state["tickets"].get(t) or {}).get("suite") or {} for t in tickets]
    suite_ok = all(s.get("passed") for s in suites) and suites
    verification = "%d of %d criteria verified across %d ticket%s: %d proven by a test or check, %d need%s you. %s" % (
        met, len(rows), len(tickets), "" if len(tickets) == 1 else "s", prov, len(rows) - prov,
        "s" if len(rows) - prov == 1 else "",
        "The full suite passed after every merge." if suite_ok else "The full suite's result after a merge is missing; see the evidence.")
    return problem, solution, verification


def card_block(c):
    low = is_low(c)
    conf = str(c.get("confidence", "provisional"))
    conf_cell = "**%s (low)**" % conf if low else conf
    made = "%s, job %s, on #%s" % (c.get("by"), c.get("job", "-"), c["ticket"])
    if c.get("criterion") not in (None, "", "none"):
        made += ", controversy criterion %s" % c["criterion"]
    n = c["card"]
    lines = [
        "### Card %d: %s%s" % (n, cell(c.get("question")), " (low confidence)" if low else ""),
        "",
        "| | |",
        "|---|---|",
        "| Choice | %s |" % cell(c.get("choice")),
        "| Alternative considered | %s |" % cell(c.get("alternative")),
        "| Confidence | %s |" % conf_cell,
        "| Kind | %s |" % cell(c.get("kind")),
        "| Made by | %s |" % cell(made),
        "| Actions | keep · change (`change %d to <choice>`) · make it a guardrail (`guardrail %d <team, product or individual> <ticket, area <name> or everywhere>`) |" % (n, n),
    ]
    if c.get("why"):
        lines.insert(8, "| Why | %s |" % cell(c["why"]))
    return lines


# An urgent ticket's end gate packet names the escalation tests it meets (the
# names gate-plan.sh uses), with what to look over for each.
ESCALATION = {
    "new-seam": ("new seam or module boundary",
                 "who else will call it, and whether its shape is one you would want to keep"),
    "tracer-bullet": ("first tracer bullet through a new layer",
                      "that the thin path is the right one before more is built on it"),
    "vocabulary-adr": ("change to vocabulary or an ADR",
                       "the new wording or decision against GLOSSARY.md and docs/adr/"),
    "judgement-criteria": ("judgement-like acceptance criteria",
                           "that the reading the worker chose is the one you meant"),
}


def risk_section(view):
    state = view["state"]
    plan_tickets = state.get("plan", {}).get("tickets") or {}
    ts = [t for t in view["gate"]["tickets"] if plan_tickets.get(t, {}).get("urgent")]
    if not ts:
        return []
    rows = []
    for t in ts:
        for e in plan_tickets[t].get("escalation") or []:
            if e in ESCALATION:
                label, look = ESCALATION[e]
            elif e.startswith("area:"):
                label, look = "area %s gate setting" % e[5:], "that the change in this area is what you want"
            else:
                label, look = e, "what it asks of you"
            rows.append("- `%s`: %s (#%s). Look over: %s." % (e, label, t, look))
    return ["## Risk", ""] + (rows or ["No escalation tests met."]) + [""]


def folded_gates(view, carried=False, after=False):
    """The gates folded into this one: the risk gates folded by #241, or with
    carried, the slice and risk gates a small clean run carried here (#407),
    or with after, the risk gates reviewed after the fact (#705)."""
    gate_id = view["gate"].get("id") or ("end" if view["gate"].get("kind") == "end" else None)
    return [g for g in view["state"].get("review_gates") or []
            if gate_id is not None and g.get("folded_into") == gate_id and bool(g.get("carried")) == carried
            and bool(g.get("after_the_fact")) == after]


def after_section(view):
    """The risk gates reviewed after the fact (#705): their waiting tickets
    were dispatched on these cards, so each gate names the tickets built on it."""
    after = folded_gates(view, after=True)
    if not after:
        return []
    state = view["state"]
    out = ["## Risk gates reviewed after the fact", "",
           "These risk gates did not hold the tickets waiting on them: those tickets were built on the cards below "
           "as they stand. Approving the end gate answers each. Changing a card opens a rework ticket that names "
           "every ticket built on the old choice.", ""]
    for f in after:
        ts = [str(t) for t in f.get("tickets") or []]
        out += ["### %s: %s" % (f["id"], ", ".join(ticket_label(state, t) for t in ts)), "",
                "- **Raised for:** %s" % cell(f.get("why") or "-"),
                "- **Built on it:** %s" % ", ".join(ticket_label(state, str(t)) for t in f.get("built_on") or [])]
        out += cards_table(f.get("cards") or [])
    return out


def cards_table(cs):
    """A folded gate's cards, listed (at the end gate)."""
    if not cs:
        return ["- **Its cards:** none: no agent made a decision alone in it", ""]
    return (["", "| Card | Ticket | Decision | Confidence |", "|---|---|---|---|"]
            + ["| %s | #%s | %s → %s | %s |" % (c.get("card"), c.get("ticket"), cell(c.get("question")),
                                                 cell(c.get("choice")), c.get("confidence", "provisional"))
               for c in cs] + [""])


def carried_section(view):
    """The slice and risk gates a small clean run carried to the end gate
    instead of waiting on the Artisan (#407), each with its cards."""
    carried = folded_gates(view, carried=True)
    if not carried:
        return []
    state = view["state"]
    out = ["## Gates carried to the end gate", "",
           "The run was small (`small_run_tickets`), and when each of these gates was due no attempt had failed, "
           "nothing had been redirected and no exception gate had been raised, so they did not wait on you. "
           "Approving the end gate answers each.", ""]
    for f in carried:
        ts = [str(t) for t in f.get("tickets") or []]
        out += ["### %s: %s" % (f["id"], ", ".join(ticket_label(state, t) for t in ts)), ""]
        if f.get("why"):
            out.append("- **Raised for:** %s" % cell(f["why"]))
        out += cards_table(f.get("cards") or [])
    return out


def folded_section(view, the_cards=None):
    """The risk gates folded into this gate (#241). At a slice gate their
    cards are this gate's own, so they are named by number; at the end gate
    they are listed."""
    folded = folded_gates(view)
    if not folded:
        return []
    state = view["state"]
    out = ["## Folded risk gates", "",
           "Risk gates whose ticket nothing in the run waits on: none opened an issue of its own. "
           "Approving this gate answers each; redirect, defer and triage work on their cards as on this gate's own.", ""]
    for f in folded:
        ts = [str(t) for t in f.get("tickets") or []]
        out += ["### %s: %s" % (f["id"], ", ".join(ticket_label(state, t) for t in ts)), "",
                "- **Raised for:** %s" % cell(f.get("why") or "-")]
        if the_cards is not None:
            mine = [str(c["card"]) for c in the_cards if str(c.get("ticket")) in ts]
            out.append("- **Its cards:** %s" % (
                ("%s, under Decisions" % ", ".join(mine)) if mine else "none: no agent made a decision alone in it"))
            out.append("")
        else:
            out += cards_table(f.get("cards") or [])
    return out


GATE_HEADER = "| Gate | Role needed | Slice | Tickets blocked |"  # `packet.py header`


# ---- Human checks (references/human-checks.md) -------------------------------

def section(body, heading):
    """The lines under a `## heading` of an issue body, up to the next one."""
    out, inside = [], False
    for line in (body or "").splitlines():
        if line.startswith("## "):
            inside = line[3:].strip().lower() == heading.lower()
            continue
        if inside:
            out.append(line)
    return out


def check_parts(check):
    """What to check (one line) and the criteria (joined), from its body."""
    what = " ".join(l.strip() for l in section(check.get("body"), "What to check") if l.strip())
    crit = []
    for l in section(check.get("body"), "Acceptance criteria"):
        l = l.strip()
        for box in ("- [ ] ", "- [x] ", "- [X] ", "* [ ] "):
            if l.startswith(box):
                crit.append(l[len(box):].strip())
    return what, "; ".join(crit)


def build_line(view):
    b = view.get("build") or {}
    commit = (b.get("commit") or "")[:7]
    where = "`%s`" % commit if commit else "the integration branch's tip"
    if b.get("worktree"):
        where += " in `%s`" % b["worktree"]
    if b.get("branch"):
        where += " (branch `%s`)" % b["branch"]
    return where


def checks_table(view, deferred=False):
    rows = []
    for c in view.get("human_checks") or []:
        what, crit = check_parts(c)
        label = "#%s (%s)" % (c["ticket"], c["title"]) if c.get("title") else "#%s" % c["ticket"]
        verifies = "#%s" % c.get("for")
        if c.get("carried_from"):
            verifies += ", carried from %s" % c["carried_from"]
        if c.get("waiting_on"):
            last = "waiting on rework #%s: it can't be answered until it merges" % c["waiting_on"]
        elif deferred:
            d = c.get("deferral") or {}
            last = "deferred by %s: %s; return condition: %s" % (d.get("by", "-"), d.get("why", "-"), d.get("return", "-"))
        else:
            n = c["ticket"]
            last = "`check %s pass` · `check %s fail --why <what failed>` · `check %s later`" % (n, n, n)
        rows.append("| %s | %s | %s | %s | %s |" % (cell(label), cell(verifies), cell(what), cell(crit), last))
    return ["| Human check | Verifies | What to check | Criteria | %s |" % ("Deferred" if deferred else "Answer"),
            "|---|---|---|---|---|"] + rows


def checks_section(view):
    """A slice gate's Human checks: one checklist, with the build to try."""
    checks = view.get("human_checks") or []
    if not checks:
        return []
    return ["## Human checks", "",
            "Try each on the build: %s. Keep all leaves them open; one you don't answer carries to the next gate." % build_line(view),
            ""] + checks_table(view) + [""]


def screens_section(view):
    """A slice gate's journey steps (#334): each step's design screenshot
    beside the built one, with the differences the verifier listed."""
    screens = view.get("screens") or []
    if screens == "unreadable":
        return ["## Journey steps", "",
                "The design and built screenshots of this slice could not be read (gate-screens.sh failed; see the run's log). Look at the built screenshots in the run folder.", ""]
    if not screens:
        return []
    rows = []
    for s in screens:
        design = "![design](%s)" % s["design"] if s.get("design") else "no design screenshot found"
        built = "<br>".join(
            "![built](%s)" % b["url"] if b.get("url") else "`%s` (in the run folder, not uploaded)" % b.get("file")
            for b in s.get("built") or []) or "none stored"
        diffs = "<br>".join(cell(d) for d in s.get("differences") or []) or "None seen"
        rows.append("| #%s | %s | %s | %s | %s |" % (s["ticket"], cell(s["step"]), design, built, diffs))
    return ["## Journey steps", "",
            "Each changed step as designed and as built, with what the verifier saw differ. Judge the match by eye: keep all ticks the matching items of the Human checks below.",
            "", "| Ticket | Step | Design | Built | Differences |", "|---|---|---|---|---|"] + rows + [""]


def end_checks(view):
    """The end gate's Human checks: open ones hold the approval; deferred ones are listed."""
    checks = view.get("human_checks") or []
    opened = [c for c in checks if c.get("state") != "deferred"]
    deferred = [c for c in checks if c.get("state") == "deferred"]
    out = ["## Human checks", ""]
    if not checks:
        return out + ["None open.", ""]
    if opened:
        out += ["No PR is cut while one is open. Try each on the build: %s. Answer with `gate.sh check`, or defer it past the run with `end-gate.sh defer-check <run-dir> <n> --why <reason>`." % build_line(view), ""]
        out += checks_table(dict(view, human_checks=opened)) + [""]
    if deferred:
        out += ["Deferred past the run (still open on the tracker):", ""]
        out += checks_table(dict(view, human_checks=deferred), deferred=True) + [""]
    return out


def body(view):
    gate, state = view["gate"], view["state"]
    the_cards = gate.get("cards") or cards(view)
    unsure = uncertainties(view)
    problem, solution, verification = summary_lines(view)
    out = [
        "# %s" % gate["title"],
        "",
        GATE_HEADER,
        "|---|---|---|---|",
        "| %s | %s | %s | %s |" % (
            gate["kind"], cell(gate.get("role")),
            cell(", ".join(ticket_label(state, t) for t in gate["tickets"])), cell(blocked_list(gate))),
        "",
        "**%s.**" % headline(view, the_cards, unsure).capitalize(),
        "",
    ]
    if left_run_line(gate):
        out += ["**%s**" % left_run_line(gate), ""]
    out += [
        "- **Problem:** %s" % cell(problem),
        "- **Solution:** %s" % cell(solution),
        "- **Verification:** %s" % cell(verification),
        "",
        "## Decisions",
        "",
    ]
    if the_cards:
        for c in the_cards:
            out += card_block(c) + [""]
    else:
        out += ["No agent made a decision alone in this slice.", ""]
    prov = (view.get("provisional") or "").strip().splitlines()
    if len(prov) > 2:
        out += ["Provisional cards from earlier tickets, not yet shown at a gate:", ""] + prov + [""]
    out += folded_section(view, the_cards)

    out += ["## Uncertainties", ""]
    if unsure:
        out += ["| Uncertainty | Ticket | From | Unsure of |", "|---|---|---|---|"]
        out += ["| %d | #%s | %s | %s |" % (i, t, who, cell(u)) for i, (t, who, u) in enumerate(unsure, 1)]
    else:
        out += ["None recorded."]
    out += ["", "## Evidence", "", "### By criterion", ""]
    rows = criteria(view)
    if rows:
        out += ["| Ticket | Criterion | Status | Evidence |", "|---|---|---|---|"]
        for t, a in rows:
            ev = a.get("evidence") or {}
            shown = "; ".join(
                [str(x) for x in ev.get("tests") or []]
                + ["%s: %s" % (c.get("command"), c.get("result")) for c in ev.get("checks") or [] if isinstance(c, dict)]
                + ([ev["why"]] if ev.get("why") else []))
            status = merge_gate_status(state, t) if a.get("gate") else "proven" if proven(a) else "**needs you**"
            out.append("| #%s | %s | %s | %s |" % (t, cell(a.get("criterion")), status, cell(shown)))
    else:
        out += ["No criteria recorded."]
    plan_tickets = state.get("plan", {}).get("tickets") or {}
    in_areas = [(t, plan_tickets.get(t, {}).get("areas") or []) for t in gate["tickets"]]
    in_areas = [(t, a) for t, a in in_areas if a]
    if in_areas:
        out += ["", "### Areas", "", "| Ticket | Areas |", "|---|---|"]
        out += ["| #%s | %s |" % (t, cell(", ".join(a))) for t, a in in_areas]
    out += ["", "### Guardrails applied", ""]
    waves = state.get("waves") or []
    version = waves[-1].get("plugin_version") if waves else None
    if version:
        out += ["Plugin version %s." % version, ""]
    guard = (view.get("guardrails") or "").strip()
    out += [guard if guard.count("\n") >= 2 or guard.startswith("Could not") else "None in force."]
    out += ["", "### Checks proven to fail", ""]
    checks = state.get("plan", {}).get("checks") or []
    if checks:
        out += ["| Check | Covers | Proven to fail |", "|---|---|---|"]
        for c in checks:
            out.append("| `%s` | %s | %s |" % (
                cell(c.get("command")), cell(c.get("covers")),
                "yes" if c.get("proven_to_fail") else "**no: its results prove nothing**"))
    else:
        out += ["**None recorded at the plan step**: no check's passing result can be trusted until it has been seen to fail."]
    out += ["", "### Cost against estimate", "", "| Ticket | Cost | Estimate |", "|---|---|---|"]
    total_c = total_e = 0.0
    for t in gate["tickets"]:
        k = state["tickets"].get(t) or {}
        cost = k.get("cost_usd")
        est = state.get("plan", {}).get("tickets", {}).get(t, {}).get("estimate_usd")
        total_c += float(cost or 0)
        total_e += float(est or 0)
        out.append("| #%s | %s | %s |" % (t, money(cost), money(est)))
    out.append("| **Slice** | **%s** | **%s** |" % (money(total_c), money(total_e)))
    out += ["", "### Diffs", "", "Verification is behaviour, not a line-by-line review; open any diff you want to see.", "",
            "| Ticket | Merged as | Open it |", "|---|---|---|"]
    for t in gate["tickets"]:
        sha = (state["tickets"].get(t) or {}).get("merge_commit")
        out.append("| #%s | %s | %s |" % (
            t, "`%s`" % sha[:7] if sha else "-",
            "`git diff %s^1 %s`" % (sha[:7], sha[:7]) if sha else "-"))
    out += [""] + screens_section(view) + checks_section(view)
    if out[-1] == "":
        out.pop()
    out += ["", "## Overall action", "",
            "Answer with the choice alone; why, confidence, guardrail level and reach are optional.", "",
            "| Say | Does |", "|---|---|",
            "| `keep all` | approves the slice: every card kept and this issue closed; %s%s |" % (
                "%s can then dispatch in the next wave" % blocked_list(gate) if gate.get("dependents")
                else "nothing in the run waits on it",
                "; the screenshot items of its Human checks are ticked" if view.get("screens") else ""),
            "| `change <card> to <choice>` | a rework ticket in this run for that card; the rest are kept when you approve |",
            "| `change <card> to <choice>, a bug` | the same, and records a bug found at this gate in the card's ticket: tighten evidence for its areas at the retro (`--bug`); a redirect takes it too |",
            "| `guardrail <card> <level> <reach>` | keeps the card and records it as a guardrail to make (level team, product or individual; reach ticket, area or everywhere) |",
            "| `triage card <n>` or `triage uncertainty <n>`, with the case and the harm | sends it to the Decision chat as an open decision (`gate-action.sh triage`); this gate stays approvable and nothing is reverted, but the end gate holds until it is ruled on |"]
    if any(not c.get("waiting_on") for c in view.get("human_checks") or []):
        out += ["| `check <n> pass` | the Human check passed: it closes, with the result posted (`gate.sh check <run-dir> <n> pass [--notes T]`); `pass all checks` passes every one here (`gate.sh check <run-dir> all pass --gate <issue>`) |",
                "| `check <n> fail: <why>` | a bug in its agent ticket: a rework ticket in this run, as a redirect (`gate.sh check <run-dir> <n> fail --why W`; `--not-bug` when it isn't one) |",
                "| `check <n> later` | not done yet: it carries to the next gate |"]
    return "\n".join(out) + "\n"


def chat(view):
    gate, state = view["gate"], view["state"]
    the_cards = gate.get("cards") or cards(view)
    unsure = uncertainties(view)
    ref = "#%s" % gate["issue"] if gate.get("issue") else "(not opened)"
    out = ["%s %s: %s. Blocks %s." % (gate["title"], ref, headline(view, the_cards, unsure), blocked_list(gate)), ""]
    if left_run_line(gate):
        out += [left_run_line(gate), ""]
    if the_cards:
        out += ["| Card | Ticket | Decision | Confidence |", "|---|---|---|---|"]
        for c in the_cards:
            conf = str(c.get("confidence", "provisional"))
            out.append("| %d | #%s | %s → %s | %s |" % (
                c["card"], c["ticket"], cell(c.get("question")), cell(c.get("choice")),
                "**%s (low)**" % conf if is_low(c) else conf))
        out.append("")
    if unsure:
        out += ["| Uncertainty | Ticket | From | Unsure of |", "|---|---|---|---|"]
        out += ["| %d | #%s | %s | %s |" % (i, t, who, cell(u)) for i, (t, who, u) in enumerate(unsure, 1)]
        out.append("")
    checks = [c for c in view.get("human_checks") or [] if not c.get("waiting_on")]
    waiting = [c for c in view.get("human_checks") or [] if c.get("waiting_on")]
    if checks:
        out += ["Human checks: %s; answer each with check <n> pass, fail or later (keep all leaves them open)." % ", ".join(
            "#%s (%s)" % (c["ticket"], c["title"]) if c.get("title") else "#%s" % c["ticket"] for c in checks), ""]
    if waiting:
        out += ["Human checks waiting on a rework: %s." % ", ".join(
            "#%s (rework #%s)" % (c["ticket"], c["waiting_on"]) for c in waiting), ""]
    folded = folded_gates(view)
    if folded:
        out += ["Folded risk gates, answered with this one: %s." % ", ".join(
            "%s (%s)" % (f["id"], f.get("why") or "-") for f in folded), ""]
    out.append("Keep all, or name one to change.")
    return "\n".join(out) + "\n"


def main():
    if len(sys.argv) == 2 and sys.argv[1] == "header":
        print(GATE_HEADER)
        return
    if len(sys.argv) != 2 or sys.argv[1] not in ("cards", "uncertainties", "body", "chat", "risk", "checks", "folded"):
        sys.stderr.write(__doc__)
        sys.exit(2)
    view = json.load(sys.stdin)
    cmd = sys.argv[1]
    if cmd == "cards":
        json.dump(cards(view), sys.stdout)
        sys.stdout.write("\n")
    elif cmd == "uncertainties":
        json.dump([{"uncertainty": i, "ticket": t, "from": who, "text": u}
                   for i, (t, who, u) in enumerate(uncertainties(view), 1)], sys.stdout)
        sys.stdout.write("\n")
    elif cmd == "checks":
        sys.stdout.write("\n".join(end_checks(view)) + "\n")
    elif cmd == "folded":
        lines = folded_section(view) + after_section(view) + carried_section(view)
        if lines:
            sys.stdout.write("\n".join(lines) + "\n")
    elif cmd == "risk":
        sys.stdout.write("\n".join(risk_section(view)) + "\n")
    elif cmd == "body":
        sys.stdout.write(body(view))
    else:
        sys.stdout.write(chat(view))


if __name__ == "__main__":
    main()
