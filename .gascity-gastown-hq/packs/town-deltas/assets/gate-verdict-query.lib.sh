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

# gate_labeled_beads_json <state> <closed_after> <label>...   (ga-nvd46nx.1, 2026-12-09)
# The same label-index read as above, for the gate's other `bd list -l A -l B` reads (the dispatcher's mid-sweep confirm reads and
# conflict-repair listing; see _gate_midsweep_read). Each of those asked `bd list`, i.e. the hydrate query described at the top of this
# file: 8-10 s per call on a quiet server, once per verdict that closes and twice per Phase C, past the 30 s read_timeout under load.
#   <state>        open | closed | any   - what `bd list` shows by default is `open` (every status but closed); `--status closed` is
#                                          `closed`; `--all` is `any`.
#   <closed_after> "" or YYYY-MM-DDTHH:MM:SSZ - only beads whose closed_at is on/after it (`bd list --closed-after`; `>=` keeps a bead closed
#                                          in that very second). Only meaningful with `closed`; anything else is refused.
#   <label>...     one or more plain labels, AND-ed. A label with any other character is refused (it is spliced into SQL text).
# Same visibility as `bd list --include-infra --limit 0`: ephemeral beads (the `wisps` / `wisp_labels` pair) are read too, no row limit.
# stdout / rc: exactly the contract of gate_verdict_beads_json - `[{"id": ..., "status": ..., "labels": [...]}, ...]` with rc 0 (`[]` is a
# REAL answer), or rc != 0 with EMPTY stdout when the read did not answer or the arguments are not plain (rc 2 = refused before any query).
# The caller must read rc != 0 as "unknown, retry", never as `[]` (root-class:error-vs-empty).
gate_labeled_beads_json() {
  local state="${1:-}" after="${2:-}" lab q cond="" rows sub_a sub_b
  shift 2 2>/dev/null || return 2
  [ "$#" -ge 1 ] || return 2
  case "$state" in
    open)   cond="AND i.status <> 'closed'" ;;
    closed) cond="AND i.status = 'closed'" ;;
    any)    cond="" ;;
    *)      return 2 ;;
  esac
  if [ -n "$after" ]; then
    [ "$state" = "closed" ] || return 2
    case "$after" in
      [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]Z) ;;
      *) return 2 ;;
    esac
    # Dolt's DATETIME and the ISO text bd prints are both compared as 'YYYY-MM-DD HH:MM:SS'.
    cond="$cond AND REPLACE(REPLACE(CAST(i.closed_at AS CHAR), 'T', ' '), 'Z', '') >= '$(printf '%s' "${after%Z}" | tr 'T' ' ')'"
  fi
  sub_a=""; sub_b=""
  for lab in "$@"; do
    case "$lab" in
      ''|*[!A-Za-z0-9._:-]*) return 2 ;;
    esac
    sub_a="$sub_a AND l.issue_id IN (SELECT issue_id FROM labels WHERE label = '$lab')"
    sub_b="$sub_b AND l.issue_id IN (SELECT issue_id FROM wisp_labels WHERE label = '$lab')"
  done
  q="SELECT l.issue_id AS issue_id, l.label AS label, i.status AS status FROM labels l JOIN issues i ON i.id = l.issue_id WHERE 1 = 1${sub_a} ${cond} UNION ALL SELECT l.issue_id AS issue_id, l.label AS label, i.status AS status FROM wisp_labels l JOIN wisps i ON i.id = l.issue_id WHERE 1 = 1${sub_b} ${cond} ORDER BY issue_id, label, status"
  rows=$(bd -C "${GC_CITY}" sql --json "$q" 2>/dev/null) || return 1
  # rc 0 is not enough: an envelope / warning / schema drift must not read as "no beads".
  printf '%s' "$rows" | jq -e 'type == "array" and all(.[]; (.issue_id | type == "string") and (.label | type == "string") and (.status | type == "string"))' >/dev/null 2>&1 || return 1
  printf '%s' "$rows" | jq -c 'group_by(.issue_id) | map({id: .[0].issue_id, status: .[0].status, labels: map(.label)})' 2>/dev/null || return 1
}
