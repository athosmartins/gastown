#!/usr/bin/env bash
# gate-verdict-query.lib.sh (ga-mvarrlj, 2026-12-09) - sourced by quality-gate-dispatcher.sh.
# Defines gate_verdict_beads_json ONLY; no top-level command runs on source (the dispatcher sources
# it with the same `[ -r ] && { source && OK=1; } || true` idiom as its other libs, see GATE_VQ_LIB_OK).
#
# WHY: Phase C asks "which verdict beads belong to gate run X?" once per open run per sweep. Asked as
# `bd list --all -l type:quality-gate-verdict -l gate-run:X`, bd answers it with one hydrate query that
# LEFT JOINs `leases` and GROUP BYs the WHOLE labels / dependencies / comments tables before the label
# filter reaches them (hq: 59,670 issues, 233,612 labels). Measured 09/12 with 9 wa-workers: 34.8 s, past
# the 30 s client read_timeout -> "invalid connection" -> "verdict-bead query ... failed this sweep"
# -> the run is neither opened nor closed. The same lookup straight on `labels` (idx_labels_label)
# answered in 1-5 s on that server in the same minutes.
#
# CONTRACT (the dispatcher's rehydrate block depends on every line of it):
#   stdout  a JSON array `[{"id": "<bead id>", "labels": ["<label>", ...]}, ...]` - the shape the block
#           already read from `bd list --json` (it uses .id and .labels, nothing else). `[]` is a REAL
#           answer: this run has no verdict beads.
#   rc 0    the read ANSWERED (stdout is that array, possibly `[]`).
#   rc != 0 the read did NOT answer (or the run id is not a plain bead id) and stdout is EMPTY. The
#           caller must treat this as "unknown, retry next sweep", never as `[]`
#           (root-class:error-vs-empty): `bd sql --json` prints its ERROR ENVELOPE on stdout, so
#           the output is only trusted after the exit code AND the row shape are checked.
# Same visibility as the `bd list --all --include-infra --limit 0` it replaces: no status filter (a
# delivered verdict is a CLOSED bead), no row limit. Verdict beads are created non-ephemeral on purpose
# (see the Step 7 comment), so `labels` is the whole answer; `wisp_labels` holds none (0 rows, 09/12).
#
# Needs GC_CITY (the caller's), bd, jq.
gate_verdict_beads_json() {
  local run_id="${1:-}" q rows
  # The id is spliced into SQL text: only a plain bead id may get there (a space, a quote or `;` in a
  # run id is a corrupt read, not a query to run). Inert: nothing sent, caller sees "failed".
  case "$run_id" in
    ''|*[!A-Za-z0-9._-]*) return 2 ;;
  esac
  q="SELECT issue_id, label FROM labels WHERE issue_id IN (SELECT issue_id FROM labels WHERE label = 'gate-run:${run_id}') AND issue_id IN (SELECT issue_id FROM labels WHERE label = 'type:quality-gate-verdict') ORDER BY issue_id, label"
  rows=$(bd -C "$GC_CITY" sql --json "$q" 2>/dev/null) || return 1
  # rc 0 is not enough: an envelope / warning / schema drift must not read as "no verdict beads".
  printf '%s' "$rows" | jq -e 'type == "array" and all(.[]; (.issue_id | type == "string") and (.label | type == "string"))' >/dev/null 2>&1 || return 1
  printf '%s' "$rows" | jq -c 'group_by(.issue_id) | map({id: .[0].issue_id, labels: map(.label)})' 2>/dev/null || return 1
}
