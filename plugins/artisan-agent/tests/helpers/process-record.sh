#!/usr/bin/env bash
# Adds the process claims a worker's evidence record makes (plugin_version,
# skills: references/evidence-record.md) to a fake worker's record, as
# /artisan-agent:implement writes them (#453). Usage: process-record.sh <file>
# WORKER_PLUGIN_VERSION and WORKER_SKILLS (space-separated; "none" for no
# skills) override the defaults: the run's plugin version and the tdd and
# code-review skills.
set -euo pipefail
file=$1
pv=${WORKER_PLUGIN_VERSION-$(jq -r '.waves[-1].plugin_version // "unknown"' "$ARTISAN_RUN_DIR/state.json" 2>/dev/null || echo unknown)}
skills=${WORKER_SKILLS-mattpocock-skills:tdd mattpocock-skills:code-review}
[ "$skills" != none ] || skills=
jq --arg pv "$pv" --arg s "$skills" '. + {plugin_version: $pv, skills: ($s | split(" ") | map(select(. != "")))}' \
  "$file" >"$file.pr.tmp"
mv "$file.pr.tmp" "$file"
