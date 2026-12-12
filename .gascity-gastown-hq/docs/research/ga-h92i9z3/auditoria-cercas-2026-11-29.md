# Fence audit (bead ga-h92i9z3.1) — read-only, measured 2026-11-29 23:00-23:20 local (2026-11-30 02:15Z)

## Contents

• Headline · Method and sources · Fence 1: gate guard / dispatcher refusals (30d unless noted)
• Fence 2: parking labels on currently-open beads (HQ + WA, non-closed; ages in days; bead-days = sum of age since created)
• Fence 3: story:approved with no activity > 3 days
• Where the 334 open beads really are (non-closed, classified once, in priority order)
• Top 5 levers (most flow into the gate) · Re-medição 2026-12-09 (janela 09/11-09/12, ga-dw96dvn) · Re-medição 2026-12-12 (fluxo 3 dias depois de desligar skill-mention, ga-nvlx9r1)
• UNMEASURED (reason)

## Headline
- The fences are NOT what keeps the gate queue empty. Every guard/dispatcher refusal and every hold label measured costs hours to a few days per bead, not weeks.
- Gate flow over 30d: 2,810 markers closed; 1,911 PASSED (63.7/day = 2.65/h), 808 failed, 42 superseded, 18 needs-rebase, 11 parked-needs-human, 7 error.
- Dominant limiter is **builder capacity**: Pilot log says `pool at session cap (2 active/creating >= 2 max)` and `local builder cap full (3/3: wa-worker+ps-worker+gastown.dog on the mini)`; at 23:05 `POOL-SATURATED sweep — dispatched=0 only because 46 candidate(s) are queued behind full worker capacity`. Saturated sweeps per day went from 0-8 (11/07-11/15) to 33-64 (11/20-11/29) after the 11/19 "builders all on Hetzner" change (ga-2hd02v.17); dispatches/day fell from ~50 to 16-19 on weekend days. The node pass that should absorb the overflow reports `candidatas WA=46 · elegíveis=37 · ficaram com o nó=0 · despachadas=0`.
- The "334 open" is inflated: 121 are non-work (step/convoy/molecule/session/decision), ~26 are leaked gate telemetry beads (reviewer-verdict/gate-run/ready-for-gate, HQ, median age 56d), 13+ are handoff beads, 26 more are work beads already labelled story:done / gate:passed / delivery:tested. Dispatchable stock is small: **28 WA beads are approved + ctx:ready + exec:auto with no hold** (16 of them untouched > 3d, 11 of those P3 leftovers).

## Method and sources
- Beads: `bd list --limit 0 --json` in HQ and WA. HQ non-closed = 113 (open 86, hooked 22, deferred 2, in_progress 2, blocked 1) — the 95 in the brief does not match 86/113 at measure time; WA non-closed = 261 (open 238 + deferred 14 + in_progress 9; `--status open` returned 239 in an earlier call, 238 in the later one, matching the brief within 1). Closed history: WA `--all` OK (10,833); HQ `--all` timed out (Dolt i/o timeout), so an HQ id that is not in the non-closed list is treated as closed.
- Gate markers: `bd list --label type:quality-gate-marker --status closed --closed-after 2026-10-30` = 2,810 markers (full 30d). close_reason separates reviewer FAIL from guard refusal.
- Guard log `.gc/logs/quality-gate-guard.log` only starts 2026-11-06 03:12 (rotated), so per-check log counts cover 11/06-11/29 (24d), not 30d. `.gc/quality-gate.jsonl` (events) covers the full 30d. Pilot log `.gc/logs/pilot-dispatcher.log` also starts 2026-11-06.
- Guard code: `packs/town-deltas/assets/quality-gate-guard.sh` (hardchecks block ~L9899-9960; E11 ~L5421-5700; A/B base test ~L3062-3330, L4674-4930; bash32 ~L4995-5112; third-state guard text L1185-1206). Hard checks 2b-2f run through `packs/town-deltas/assets/gate-hard-checks.sh`.
- Mode switch fact: `.gc/gate-hardchecks.observe` exists (since 2026-10-26 22:57) => steps 2b/2c/2d/2e/2f run and log but **never refuse**. `.gc/gate-e11-diff-cap.on` and `.all` exist (since 2026-10-07) => E11 enforces on every bead.
- "Real defect" proxy (stated, not guessed): the marker/bead later PASSED after a change, or the flagged condition is deterministic (line count, git conflict). Reviewer text comparison was not done (see UNMEASURED).
- Cost = bead-days. Guard fences: first refusal/fail -> bead's next pass or close. Label fences: age since created (upper bound; label-apply time is UNMEASURED) and Pilot-log exclusion span (lower bound, log from 11/06).

## Fence 1: gate guard / dispatcher refusals (30d unless noted)

| fence | where defined | refusals/parked 30d | real defects | stale/false | cost (bead-days) | verdict |
|---|---|---|---|---|---|---|
| E11 diff-size cap (800 prod / 1000 total lines), arm B, forced all | quality-gate-guard.sh ~L5421+, flag `.gc/gate-e11-diff-cap.{on,all}` | 40 markers refused (26+12+2 by close_reason) = 22 beads; 3-4 refusals on 7 beads (display "refusal 4/3" on ga-xjv29mb, ga-wagjc6w). 100 beads got `isento` (exempt) in 11/06-11/29 | 22/22 over cap (deterministic count: 603-1924 prod, 1001-2729 total). 10/22 beads PASSED 0.0-0.4d after first refusal; 12/22 closed without own pass (sliced into children, e.g. wa-9yukmx -> .1/.2/.3) | 0 check-bugs found. 1 write-not-confirmed WARN (ga-jem741f, wa-9yukmx 11/26) | 16.2 total, median 0.33d/bead (max 6.2d ga-9uv1xps) | KEEP |
| Reviewer FAIL (the gate itself, for scale) | gate-reviewer sessions -> marker close_reason "Gate marker terminal: FAILED" | 752 FAILED markers = 536 beads (28% of 2,719 pass+fail) | 527/536 beads later PASSED (98%); 1 fail 385, 2 fails 100, 3 fails 27, 4+ 24 | 9 beads never passed in window (ga-id0im4e, ga-tphd15o, wa-n6vabj.5, ps-zlni, wa-a35qzp, wa-axkxf5.34.23, ga-pj5bvdt, wa-x0776w, wa-icew1t.2) | 125.7; median fail->pass 0.11d, p90 0.39d, max 10.2d | KEEP (but it is the biggest rework consumer of builder slots: 752 returns) |
| Hard check 2c doc-rules-lint | gate-hard-checks.sh via guard L9899+ | observe mode: 0 enforced refusals; would-refuse on 12 markers (log 11/06-11/29) | marker later FAILED: 1/12 | 11/12 PASSED review anyway | 0 (not enforced) | KEEP in observe; do NOT enforce |
| Hard check 2e third-state-reads | same | observe: 0 enforced; would-refuse 10 markers; plus `aviso` 54 markers | FAILED later: 2/10 (would-refuse), 16/52 (aviso, 31% vs 28% base rate = no signal) | 8/10 PASSED anyway | 0 | KEEP in observe; no evidence it predicts reviewer FAIL |
| Hard check 2d E12 coverage | same | observe: `debito-previo` 15 markers (red on base too), 0 fail | FAILED later 2/15 | 13/15 PASSED | 0 | KEEP in observe |
| Hard checks 2b template parse, 2f test lock | same | 0 fail (2b: 24 ok, 1866 n/a; 2f: 12 ok) | 0 | 0 | 0 | KEEP (inert, nothing to cost) |
| Union of hardchecks "would refuse" | log `HARDCHECK-OBSERVE would refuse` | 19 markers | 2/19 later failed review (cause match UNMEASURED) | 17/19 passed => enforcing now would have blocked 17 good submissions | 0 now; est. ~17 extra refusal cycles if enforced | KEEP OBSERVE (do not flip to enforce) |
| A/B base-commit test (arm B) | quality-gate-guard.sh ~L3062-3330, L4674-4930 | 0 refusals logged 11/06-11/29 (refuses only on `passou-na-base`; none logged). Verdicts by bead: reprovou-na-base 436, nao-consegui-medir 237, sem-teste-novo 38 | n/a (no refusal) | 237 beads unmeasured = fail-OPEN (34% of measured submissions) | 0 | KEEP; fix the 237 unmeasured (check not trustworthy as coverage) |
| skill-mention check | guard "skillmention-check" block (~L9880-9897) | 0 fail: 29 ok, 12 nao-consegui-medir, 1306 n/a (11/06-11/29) | 0 | 0 | 0 | DISABLE-candidate only if guard CPU matters; zero hits, zero cost |
| bash-3.2 syntax check | guard L4995-5112 | 0 fail: 225 ok, 7 unmeasured, 1117 n/a | 0 | 0 | 0 | KEEP (inert) |
| branch-content-coherence (commit must cite bead id) | guard "COHERENCE-CHECK" | 1 refusal (ga-nf5k0v5 -> wa-2h615v.7) ; 5 unmeasured | 1/1 (fixed by adding commit fb9af9bbc) | 0 | ~0.2 | KEEP |
| Hand-made marker without /gate-done (ga-ni22de born-queued) | guard Step 0d | 2 refusals (ga-pw3ur2z, ga-4nk3457 11/07) | 2/2 replaced by real /gate-done (thies) | 0 | ~0.1 | KEEP |
| Dispatcher needs-rebase park (git conflict) | quality-gate-dispatcher.sh; events dispatcher_needs_rebase(+immediate,+pool_author) | 49 events; 18 markers = 17 beads (also 128 autorebase_not_attempted, 62 autorebase_retry*) | 17/17 later PASSED (real git conflicts) | 0 | 3.8; median 0.12d | KEEP |
| Step 5a park needs-human / needs-approval | guard Step 5a | 11 markers = 11 beads | 10/11 later passed | 0 | 1.1; median 0.09d | KEEP |
| Dispatcher park diff-too-large (reviewer cap 6000 lines) | dispatcher_park_diff_too_large | 5 events (wa-nen4us 7037 lines -> 4 slices; ga-qrm69k6 looped "estacionar->auto-destrave R2" from 05:38 to 11/09) | 5/5 real size | 1 loop (ga-qrm69k6) = a bug in the park/auto-unlock cycle | ~0.7 (wa-nen4us) | KEEP; the park-unpark loop is the only check-bug seen |
| Marker dedup / superseded | guard Step 4b | 42 superseded markers (35/38 beads later passed) | n/a (bookkeeping) | 0 | 3.5 | KEEP |
| Spawn abort / circuit break | dispatcher | 4 spawn_abort, 4 circuit_break_behind_dead | infra | 0 | not measured | UNMEASURED cost |
| Faixa rápida / lane routing | gate_lane events | 2705 unique markers: normal code-or-prompt 2433, task-rapida granted 181 (6.7%), scan-findings 38, policy 22, test-failed 18, test-unrunnable 8, fast 4 | n/a | doc/test-only bounced by check 25-28/wk (scan findings 21-24/wk since 11/23) | 0 | KEEP |

## Fence 2: parking labels on currently-open beads (HQ + WA, non-closed; ages in days; bead-days = sum of age since created)

| label | open n | median days since updated | median age since created | bead-days since created | no named assignee | all blocking deps already closed (stale) | verdict |
|---|---|---|---|---|---|---|---|
| pilot:no-auto-dispatch | 108 (HQ 37 / WA 71) | 4.4 | 11.2 | 2214 | 45 | 17 (11 work-type) | CLEAN-stale-labels (see list below) |
| pilot:held* | 3 (HQ 1 / WA 2) | 1.9 | 1.9 | 53 | 3 | 1 | KEEP |
| story:needs-human / needs-human | 0 | - | - | - | - | - | KEEP (nothing parked) |
| gate:needs-human* | 1 (WA) | 0.2 | 24.5 | 24 | 0 | 1 | KEEP |
| scope:needs-review | 0 | - | - | - | - | - | KEEP |
| aguarda:* | 1 (WA) | 0.0 | 51.7 | 52 | 0 | 0 | KEEP |
| waiting-on:* | 21 (HQ 18 / WA 3) | 29.5 | 44.6 | 902 | 15 | 2 | CLEAN-stale-labels |
| - of which engine-window (waiting-on:janela-engine/engine-window + needs:engine-window) | 12 (all HQ) | 40.4 | 46.5 | 579 | 11 | 0 | KEEP but flag: oldest big mass; window never opened |
| blocked-on:* | 6 (WA; blocked-on:ga-ev4owgc, wa-0ob8q7, wa-lioqlp) | 0.9 | 8.6 | 44 | 3 | 0 | KEEP |
| blocked:* | 3 (WA) | 0.2 | 2.5 | 16 | 1 | 0 | KEEP |
| next-action:athos* | 0 open now. Pilot log 11/06-11/29: 95 beads excluded, 82 now closed, 13 open, median span 1d, 225 bead-days (lower bound) | - | - | - | - | - | KEEP (works, short) |
| next-action:mayor / crew | 5 (WA) | 0.2 | 24.5 | 147 | 1 | 1 | KEEP |
| delivery:* | 21 (HQ 4 / WA 17) | 11.0 | 17.7 | 378 | 20 | 2 | CLEAN-stale-labels: these are post-merge states; 16 carry delivery:tested yet are still open |
| gate:needs-fix | 1 (WA) | 0.0 | 5.8 | 6 | 1 | 0 | KEEP |
| gate:needs-rebase | 0 | - | - | - | - | - | KEEP |
| gate:failed | 1 (WA) | 0.0 | 5.8 | 6 | 1 | 0 | KEEP |
| gate-sha-failed:* (stamp) | 9 (HQ 2 / WA 7) | 7.3 | 11.1 | 254 | 7 | 1 | KEEP |
| exec:manual | 7 (HQ 2 / WA 5) | 4.5 | 10.2 | 132 | 0 | 0 | KEEP (all have an assignee) |
| status=deferred | 16 (HQ 2 / WA 14) | 0.7 | 14.5 | 330 | 9 | 3 | CLEAN-stale-labels (3 have all blockers closed) |
| needs-label-review | 21 (WA) | 0.4 | 9.3 | 337 | 13 | 3 | CLEAN-stale-labels |
| lifecycle:label-conflict | 9 (WA) | 0.2 | 6.3 | 78 | 6 | 0 | CLEAN-stale-labels |
| pilot:refused-reason:* / pool:refused:* | 9 (HQ 1 / WA 8) | 0.4 | 22.5 | 236 | 2 | 1 | KEEP |
| traco-bim (held out of pool scope, crew-owned) | 18 (WA) | 7.0 | 23.9 | 466 | 4 | 6 | KEEP or reroute (decision, see lever 5) |
| node:never | 39 (HQ 5 / WA 34) | 1.6 | 6.8 | 446 | 27 | 8 | KEEP |

Pilot-log view of the same fences (11/06-11/29, beads excluded at least once; "now open" = still open):
| Pilot exclusion | beads | now open | now closed | bead-days (lower bound) | median span |
|---|---|---|---|---|---|
| next-action:athos* | 95 | 13 | 82 | 225 | 1d |
| next-action:mayor | 25 | 7 | 18 | 27 | 1d |
| exec:manual | 45 | 8 | 36 | 208 | 2d |
| blocked by unresolved dependency | 189 | 15 | 174 | 365 | 1d |
| refused-reason traco-bim/calibration | 11 | 5 | 6 | 132 | 8d |
| refused-reason other | 21 | 3 | 18 | 101 | 2d |
| pool:refused:* | 20 | 5 | 15 | 62 | 1d |
| pilot:held / held-until | 43 | 7 | 28 | 170 | 1d |
| empty-description | 30 | 1 | 29 | 31 | 1d (fence works: bead gets a description and moves on) |
| blocked-on:* / blocked:* | 11 | 3 | 8 | 32 | 2d |
| waiting-on:* | 7 | 2 | 4 | 31 | 2d |
| story:epic-split container | 11 | 4 | 7 | 46 | 3d |
| already in gate lifecycle (not a fence) | 583 | 10 | 570 | 604 | 1d |
| origin branch already exists (not a fence) | 633 | 12 | 618 | 719 | 1d |
| assignee active-owner (not a fence) | 1153 | 104 | 1046 | 2876 | 1d |

Stale pilot:no-auto-dispatch (all blocking deps closed, label still holds): HQ ga-v8p1tx.1.5, ga-v8p1tx.1, ga-ke5w2ie.5; WA wa-10lk98.4, wa-icew1t.3, wa-yampdd.6, wa-plqdwv, wa-25odi9, wa-pyhlj2, wa-l4hyf5, wa-th60sa. Also held yet already `story:done` / merged: wa-7ykup6, wa-ryjfjy, wa-ticeli, wa-hpr4gm (close, do not unhold). Held with no reason label, only autoheal "observando": wa-6f7d3h, wa-si16m1, wa-slalva, wa-nibc35.

## Fence 3: story:approved with no activity > 3 days
- HQ: 10 approved, 8 untouched > 3d: epic/umbrella containers 3 (ga-v8p1tx.1, ga-v8p1tx, ga-oe7o1p; median 48d), waiting external 2 (ga-xl6e49, ga-88pmhi; 36d), exec:manual 1 (ga-8iknst; 45d), pilot:no-auto-dispatch 2 (ga-v8p1tx.1.5, ga-esorlre.6; 15d).
- WA: 99 approved, 46 untouched > 3d. Parked by: pilot:no-auto-dispatch hold 13 (median 11d; wa-z3xoov.3, wa-z3xoov, wa-h5ia1z, wa-yampdd.6, wa-adn833.11, wa-arf5o1, wa-plqdwv, wa-25odi9 ...); **no hold at all, simply queued behind full pool capacity: 16 (median 21d, none assigned; wa-kdaady.4, wa-7xdeov, wa-f3bf9a, wa-4qu2n6.3, wa-20u09x, wa-03xu6e, wa-63sbwx, wa-o027c6 ...)**; blocked by open dependency 4 (wa-safc12.3, wa-kdaady.9/.8/.5); waiting external 3; epic containers 3; label-review/conflict 2 (wa-ay1zv6, wa-txi3w1; 42d); deferred 2; exec:manual 2; next-action 1.
- So the only approved beads with nothing blocking them (16 WA, 358 bead-days) are waiting for a builder slot, not for a fence.

## Where the 334 open beads really are (non-closed, classified once, in priority order)
| bucket | HQ (113) | WA (261) |
|---|---|---|
| non-work (step/convoy/molecule/session/decision) | 20 | 101 |
| in flight / hooked (HQ: handoff + molecules) | 20 | 10 |
| deferred | 2 | 13 |
| epic / umbrella container | 8 | 11 |
| waiting external (waiting-on / blocked-on / needs:engine / aguarda) | 17 | 10 |
| blocked by OPEN dependency | 10 | 7 |
| gate-returned (needs-fix/needs-human/failed) | 1 | 6 |
| delivery:* post-merge state | 0 | 11 |
| next-action / exec:manual | 1 | 4 |
| pilot:no-auto-dispatch hold (no other reason) | 9 | 37 |
| label-review / conflict | 0 | 4 |
| **READY: approved + ctx:ready + exec:auto, nothing holding it** | 0 | **28** |
| approved but missing ctx:ready/exec:auto | 0 | 1 |
| not approved / no story label (refino pending; HQ 24 of 25 are leaked reviewer-verdict/gate-run beads) | 25 | 18 |

## Top 5 levers (most flow into the gate)
1. Builder capacity / overflow path. 46 WA candidates queued "behind full worker capacity"; saturation 33-64 sweeps/day since 11/20; node pass `elegíveis=37, ficaram com o nó=0, despachadas=0` with vetoes 9-10 (`mini:moles`, `caminho-fora-do-formato`). Beads: ga-in9ebr (queue-not-fake-dispatch), ga-93yxc (pool top-up), ga-2hd02v.17 (3/3 local builder cap, 11/19 decision), ga-2hd02v.9 (WA node pass), ga-5fn5p3 (P0 wa-wlvxwe / P1 wa-safc12.2 waiting for capacity). This is the one lever sized to the symptom.
2. Release the 28 READY WA beads in value order; 12 are P2 (wa-7xdeov, wa-f3bf9a, wa-kdaady.4, wa-kdaady.2, wa-tblbc5, wa-07avyu, wa-xmslij, wa-ezwj3j.2, wa-rhgcpa, wa-kg4v0p, wa-utfrw3, wa-xba2s6-type), 16 are P3 residues untouched 8-50d (wa-wk3ohi, wa-z5yk7p, wa-ma88il, wa-owvb0e, wa-ygnrx7, wa-gu0l2t.14, wa-ryjfjy.11, wa-o027c6, wa-63sbwx ...). Close or re-prioritise the P3 residues so slots go to P2.
3. Cut builder rework: 752 reviewer FAILs on 536 beads returned work to builders (385 once, 100 twice, 51 three+); each return re-consumes a scarce slot. Pre-gate-review / fixing the repeated reasons is cheaper than adding capacity (pre-gate infra: packs/town-deltas/assets/pre-gate-review.sh; `.gc/pregate.off` exists = pre-gate is OFF).
4. Clean non-work and finished beads so the metric stops lying (and pilots stop scanning them): 26 leaked HQ gate telemetry beads (reviewer-verdict 21, gate-run 3, ready-for-gate 2; e.g. ga-f8fcg, ga-5wqeg, ga-p5zsj, ga-5y04v, ga-e5lf42, ga-3mcci6, ga-pr0i1o, ga-gt04p1; oldest 103d), 13 handoff beads (dc-*), 26 work beads already story:done/gate:passed/delivery:tested (HQ ga-9s8k2fw, ga-2hd02v, ga-dzexg3i, ga-21odp3c, ga-l7n3v; WA wa-qpvt8a, wa-u5xxcf, wa-7ykup6, wa-ryjfjy, wa-ticeli, wa-hpr4gm, wa-e2culp ...). Plus 17 stale pilot:no-auto-dispatch (list above) and 3 stale deferred.
5. Decide the Traço BIM and engine-window blocks: 18 traco-bim beads (466 bead-days, 15 refused out of pool scope: wa-u2jib2, wa-h5ia1z, wa-x6eadn, wa-fmyhy5.1, wa-h9gh68 ... owned by batista-wa, Pilot excludes them ~20k times) and 12 HQ beads waiting on the engine window (579 bead-days; ga-gn35963, ga-lfsbdnc, ga-epdbe3, ga-e5jbpl, ga-ica007, ga-0y849e, ga-473mkh, ga-bxyawq, ga-xl6e49, ga-vjlwso). Either give them a builder/owner or a dated window; today they only age.

## Re-medição 2026-12-09 (janela 09/11-09/12, ga-dw96dvn)
- Resultado: a conclusão de 29/11 se mantém — nenhuma cerca que BLOQUEIA tem 0 achado real em 30d. Uma cerca que só mede e não tem custo (skill-mention) foi desligada pelo critério do Athos; nada mais.
- Fonte: marcadores fechados com `bd list --label type:quality-gate-marker --status closed --closed-after 2026-11-09` (2.792) e `.gc/logs/quality-gate-guard.log` de 09/11 em diante. Rótulo `gate-guard:refused-*` + `source-bead:` ligam a recusa à bead; "real" = bead depois PASSOU ou o limite é contagem determinística.

| cerca | 30d (09/11-09/12) | achado real | decisão |
|---|---|---|---|
| E11 diff-size cap | 53 marcadores / 34 beads recusados (única `gate-guard:refused-*` que apareceu); 12/34 beads tiveram PASSED depois; os outros 22 não, dentro da janela (não separei fatiadas de pendentes) | 34/34 acima do teto (contagem determinística) | MANTER |
| needs-rebase (git conflito) | 18 marcadores (era 18) | conflito real | MANTER |
| hard checks 2c/2e/2f (modo observe, desde 26/10) | 32 marcadores "would refuse" (2c 14, 2e 15, 2f 6); 23 passaram na revisão, 7 reprovaram | 7/32 | MANTER em observe; ligar o bloqueio travaria 23 submissões boas |
| A/B teste na base | 0 recusas por `passou-na-base`; vereditos: reprovou-na-base 963, nao-consegui-medir 491, sem-teste-novo 82 | sem recusa, mas é o sinal de qualidade do teste | MANTER; 491 não-medidos (32%) passam fail-open |
| bash-3.2 | 465 ok, 0 falhas, 13 nao-consegui-medir, 2225 sem .sh alterado | 0 | MANTER ligado (sem interruptor documentado; desligar exigiria mudança de código no guard, custo ~0) |
| **skill-mention** | 33 ok, **0 fail**, 50 nao-consegui-medir, 2620 sem prompt alterado | **0** | **DESLIGADA em 2026-12-09** |
| coerência commit×bead | 2 recusas | 2/2 | MANTER |
| revisor FAIL (a própria revisão) | 806 FAILED em 574 beads; 550 (96%) passaram depois; 411 falharam 1×, 122 2×, 21 3×, 20 4×+ | — | MANTER |

### Desligado
- **skill-mention** (`gate-prompt-skill-check.sh`, passo do guard): criado `$GC_CITY/.gc/gate-skillmention.off` (interruptor documentado em `quality-gate-guard.sh` ~L10294). O guard passa a gravar `verdict=desligado reason=interruptor` e não mede. Reverter: `rm .gc/gate-skillmention.off`. Nada foi apagado. Arquivo é estado de runtime (`.gc/` está no .gitignore); a decisão e a data ficam aqui e no comentário da bead.
- Efeito esperado: tira uma passada de git/fetch por submissão de prompt e uma fonte de fail-open (50 não-medidos). Não muda o fluxo do gate de forma mensurável; está na lista porque o critério do Athos é literal.

### Fluxo — antes (09/12 ~10:00 local) e a medir de novo em 12/12
| medida | 29/11 (Mayor) | 09/12 (esta medição) |
|---|---|---|
| PASSED/h, 30d | 2,65 | 2,52 |
| PASSED/h, 3d | — | 2,75 |
| PASSED/h, 24h | — | 2,58 |
| revisadas (PASSED+FAILED)/h, 30d / 3d / 24h | ~3,8 (30d; derivado de 2.719/720 h; os 3,0/h da bead vêm de outra medida, não reproduzida) | 3,63 / 4,51 / 4,62 |
| fila do gate (`gate-queue-composition.sh`) | vazia | 21 marcadores: 19 reais, 2 fantasma, 0 ilegíveis |
- Meta do Athos: 8/h. Continuamos em ~2,6 PASSED/h e ~4,6 revisadas/h: o gargalo medido em 29/11 (capacidade de construtor) não mudou, e a fila agora tem 19 marcadores reais esperando revisor.
- A medida "3 dias depois do desligamento" (entrega da bead) foi feita em 2026-12-12: ver "Re-medição 2026-12-12" abaixo.

## Re-medição 2026-12-12 (fluxo 3 dias depois de desligar skill-mention, ga-nvlx9r1)
- Resultado: o fluxo do gate subiu ~2x depois de 09/12 (PASSED/h 3d 2,76 → 5,35; 24h 2,58 → 5,04) e a fila caiu de 21 para 4 marcadores. A cerca desligada NÃO coincide com piora. Que ela tenha CAUSADO a melhora não está provado (ver "Atribuição"). Meta do Athos: 8/h — ainda não atingida.
- Método: o mesmo da seção de 09/12. Marcadores `bd list --label type:quality-gate-marker --status closed --closed-after 2026-11-09 --limit 0 --json` (3.355 em 12/12 ~09:32 local = 12:32Z), janelas por `closed_at` (30d = 720 h, 3d = 72 h, 24h = 24 h), PASSED = `close_reason` começa com "Gate marker terminal: PASSED", FAILED = "Gate marker terminal: FAILED". Corte novo: 2026-12-12T12:32:25Z.
- Recontagem da coluna 09/12 pelo MESMO método (corte 2026-12-09T13:00Z = 10:00 local): PASSED/h 2,52 / 2,76 / 2,58 e revisadas/h 3,63 / 4,51 / 4,58 (30d/3d/24h) — bate com o doc (2,52 / 2,75 / 2,58 e 3,63 / 4,51 / 4,62; diferença só de arredondamento e de marcadores fechados depois da primeira leitura). A diferença de 09/12 → 12/12 abaixo é, portanto, de fato, não de definição.

| medida | 29/11 (Mayor) | 09/12 | 12/12 (esta medição) |
|---|---|---|---|
| PASSED/h, 30d | 2,65 | 2,52 | 2,83 (2.038 PASSED / 720 h) |
| PASSED/h, 3d | — | 2,75 | **5,35** (385 / 72 h) |
| PASSED/h, 24h | — | 2,58 | **5,04** (121 / 24 h) |
| revisadas (PASSED+FAILED)/h, 30d / 3d / 24h | ~3,8 | 3,63 / 4,51 / 4,62 | 4,01 / 7,13 / 6,50 |
| FAILED em 3d | — | 126 | 128 (a taxa de reprovação por revisão caiu de 39% para 25%) |
| fila do gate (`gate-queue-composition.sh`) | vazia | 21: 19 reais, 2 fantasma, 0 ilegíveis | **4: 4 reais, 0 fantasma, 0 ilegíveis** (3 `needs-rebase`, 1 `dispatching`) |
| `.gc/gate-skillmention.off` | — | criado 09/12 10:06 local | existe, mtime 09/12 10:06 (inalterado) |

- Dia a dia (UTC, PASSED / FAILED): 12/05 85/40; 12/06 48/25; 12/07 89/32; 12/08 69/53; 12/09 68/51; **12/10 132/54; 12/11 150/35**; 12/12 (até 12:32Z) 65/13. O degrau começa em 12/09 ~17Z (de 12/09 17Z a 12/10 23Z: 1-9 PASSED por hora, uma só hora vazia — 12/09 23Z —, contra 1-7 por hora e várias horas com 1 na manhã de 12/09) e se mantém por 12/10 e 12/11 inteiros.
- Antes/depois do corte da cerca (12/09 13:06Z, momento do `.off`): 72 h antes 199 PASSED / 127 FAILED = 2,76 PASSED/h e 4,53 revisadas/h; 71,4 h depois 384 / 127 = 5,38 PASSED/h e 7,15 revisadas/h.
- Atribuição: o efeito esperado da cerca desligada era NENHUM no fluxo (uma passada de git/fetch a menos por submissão de prompt; ver "Desligado"), e a série é um antes/depois sem grupo de controle. O que mais mudou no intervalo não foi isolado: o teto de conserto de achado raro (ga-dnap4dj, commit de 11/12 10:48) e `wa-worker` 12→10 por fila com revisor sem abrir (ga-kzulj9w, 11/12 11:51) vêm DEPOIS do início do degrau (12/09 ~17Z), então não o explicam — no máximo ajudam a mantê-lo; o que mudou em 12/09 ~17Z não foi investigado. O modo foco do gate está desligado agora (`.gc/gate-focus.state`: `active=0`, `depth=0`, desde 11/12 16:54Z); não medi se esteve ligado dentro da janela. Conclusão honesta: sem piora; melhora real do fluxo; a parcela devida à cerca não é mensurável com estes dados. Se o Athos quiser a prova, a única forma é religar a cerca (`rm .gc/gate-skillmention.off`) por uma janela de 3 dias e medir de novo — custo: uma passada de git por submissão de prompt e voltar a ter ~50 "nao-consegui-medir" fail-open em 30d.
- Leitura (não medida nesta rodada): a fila de 4 marcadores, 3 deles em `needs-rebase` (esperam o construtor, não o revisor), indica que hoje o revisor não é o limite; o que separa ~5,3/h de 8/h é o que chega ao gate. Se a causa ainda é capacidade de construtor, como em 29/11, esta rodada não remediu.
- Não medido nesta rodada: P3+ não separado (a contagem inclui toda prioridade); FAILED/h por tipo de reprovação; se a queda da taxa de reprovação (39% → 25% em 3d) vem de menos retrabalho ou de outra mistura de beads.

## UNMEASURED (reason)
- Guard-log refusals per check for 2026-10-30..11-05: `.gc/logs/quality-gate-guard.log` starts 11/06 03:12 (older tail file ends 10/14). E11, reviewer FAIL, needs-rebase, needs-human, error counts are from marker beads and DO cover the full 30d; A/B, hardchecks, skill-mention, bash32, coherence cover 24d only.
- Time each parking label was applied: `bd history` times out (30s Dolt read timeout), not retried to avoid load. Cost for label fences is therefore age-since-created (upper bound) and Pilot-log span from 11/06 (lower bound).
- Whether a hardcheck would-refuse (or aviso) names the same problem the reviewer later cited: needs reading reviewer verdict text per marker; only pass/fail outcome was compared (2/19 would-refuse later failed; one marker comment read, no match found).
- HQ closed-bead status (bd list --all timed out): ids absent from the HQ non-closed list were treated as closed.
- Reviewer FAIL "same problem confirmed by fix commit": only the later-PASS proxy was measured.
- Cost of spawn_abort / circuit_break_behind_dead (4 + 4 events): no bead-days computed.
- Open-bead counts: HQ `status=open` = 86 at measure time vs 95 in the brief; difference not reconciled (bead states move continuously).
- Workers' real wall-clock per bead (why 2 slots yield ~16-50 dispatches/day) not measured.
