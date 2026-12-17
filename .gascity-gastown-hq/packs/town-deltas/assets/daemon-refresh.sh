#!/usr/bin/env bash
# daemon-refresh.sh — post-deploy daemon refresh + freshness verification (ga-iwv0).
#
# THE BUG (ga-iwv0): the story-delivery deploy step is effectively `git pull`.
# It updates files on disk but does NOT restart long-lived launchd daemons, so a
# daemon-side feature merged into an already-running process stays DORMANT until
# that process happens to restart for some other reason — while the story is
# marked story:done. (ga-d81: com.whatsapp.ban-risk-dashboard served 5-day-old
# code; every new endpoint 404'd until an ops agent kickstarted it.)
#
# THIS HELPER closes the gap. Called by story-delivery.sh AFTER a deploy, given
# the pre/post deploy SHAs and the deploy timestamp, it:
#   1. Computes the source files the deploy actually changed (git diff).
#   2. Discovers the rig's long-lived launchd daemons from their plists
#      (ProgramArguments → the .py entrypoint it runs, following wrapper .sh).
#   3. Marks a daemon AFFECTED when its entrypoint changed, when a changed
#      shared module (routes/*.py, lib/*.py, …) is imported by its entrypoint
#      (the exact ga-d81 dashboard-mounts-route scenario), OR when a changed
#      Jinja template (*.html/*.htm/*.jinja/*.jinja2/*.j2) is rendered by its
#      entrypoint via render_template(...) — templates are compiled and cached
#      in-process (TEMPLATES_AUTO_RELOAD off in prod), so a disk-only template
#      edit was otherwise invisible here (ga-jkj0: com.whatsapp.map-viewer
#      served a stale layout twice despite "deployed + verified").
#   4. SAFE daemons (read-only dashboards): kickstart -k, then VERIFY the new
#      process actually started AFTER the deploy timestamp. A daemon that stays
#      stale (restart did not take / crash-loop) FAILS verification.
#   5. SENSITIVE hot-path daemons (central_sender, webhook_receiver,
#      slot_scheduler, conversation_monitor — matched via SENSITIVE_DAEMONS):
#      NEVER auto-bounced (in-flight messages/webhooks must be drained first).
#      They are FLAGGED for a guarded restart unless a DRAIN_CMD_<label> is
#      provided, in which case drain → kickstart → verify.
#   6. (ga-ylr2m) SENSITIVE_DAEMONS is a small, hand-maintained substring list
#      — the exact registry-drift gap this closes: it silently auto-kickstarted
#      frota_dashboard/demand_dashboard/campaign_dashboard, all notify_only_
#      locked or vetoed for a physical or in-flight-state reason in WA's own
#      restart_policy.yaml, because nobody had copied their names here yet.
#      When the rig ships that file at $RUNTIME_DIR/daemons/restart_policy.yaml
#      (e.g. whatsapp_automation), it is consulted DIRECTLY: a daemon whose
#      .py entrypoint is not explicitly listed under that file's 'auto'/
#      'deploy_restart' allowlists is ALSO treated SENSITIVE here — matching
#      the policy file's own documented default ("unlisted = manual"),
#      instead of requiring a human to keep a second copy of the same list in
#      sync. SENSITIVE_DAEMONS and the policy file are a UNION (either source
#      calling a daemon sensitive makes it sensitive) — this only ever ADDS
#      scrutiny, never removes it, and a rig with no restart_policy.yaml
#      behaves identically to before. Independently, any daemon named in that
#      file's 'restart_guard_scripts:' has its guard script consulted
#      immediately before EVERY kickstart of it (SAFE or drained-SENSITIVE) —
#      this script was a 4th, previously-unguarded restart trigger alongside
#      WA's own three (deploy_daemons.sh's two loops + auto_restart_daemons.py's
#      deploy_restart branch), closing the classification_dashboard
#      send-in-flight gap for this trigger too.
#   7. (ga-j3j6s; refined ga-puq8z) Before flagging a SENSITIVE daemon at all
#      (drain path or not), check whether its CURRENT live process already
#      started after the code was COMMITTED (COMMIT_EPOCH — the committer date
#      of POST_DEPLOY_SHA, computed near Step 1 below) — the same pid-start
#      primitives verify_fresh() uses to confirm a restart THIS script
#      performed, just compared against a different reference point. If it's
#      already fresh, some OTHER mechanism (e.g. the rig's own auto-deploy, or
#      a sibling bead's own guarded restart on the same shared daemon) already
#      restarted it; flagging NEEDS_GUARDED_RESTART here is a false positive
#      that pushes a human toward an unnecessary, non-zero-risk hot-path
#      restart (real incident: com.whatsapp.map-viewer flagged ~1m45s after
#      auto-deploy had already restarted it and was serving the new template).
#      Deliberately NOT a file-mtime comparison — a daemon can serve from a
#      different tree than the changed file, which would make an mtime check
#      lie; a pid-start-epoch is a process-clock timestamp, compared only
#      against the live PID's own start time (never a file path).
#      ga-puq8z GATE-FIX: the ga-j3j6s original compared against DEPLOY_EPOCH
#      (this check's OWN "now", captured by the CALLER right before its
#      deploy step) rather than COMMIT_EPOCH. DEPLOY_EPOCH can be minutes-to-
#      hours after the commit itself (gate-queue wait, deploy retry/backoff —
#      ga-d5rrr — or just a slow sweep cycle), and any restart that already
#      happened via another path is, by construction, always BEFORE "now" —
#      so the DEPLOY_EPOCH-only comparison was nearly impossible to satisfy
#      and under-caught exactly the case point 7 exists to catch (measured
#      2026-09-01: com.whatsapp.demand-dashboard flagged twice in 15 minutes,
#      both times already running code newer than the commit each check was
#      verifying).
#      ga-puq8z GATE-FIX-2 (gate_run=ga-9a45d, Reviewer-1 FAIL): the first
#      gate-fix's own safety claim here — "COMMIT_EPOCH <= DEPLOY_EPOCH always
#      holds, so this only ever ADDS true-fresh detections, never masks a real
#      stale daemon" — does not hold. The named SENSITIVE daemons run under
#      launchd KeepAlive=true; an unrelated crash/jetsam-OOM respawn landing
#      in the (COMMIT_EPOCH, DEPLOY_EPOCH) gap restarts the process from
#      whatever is STILL on disk — pre-commit code, since THIS deploy's own
#      checkout update (DEPLOY_EPOCH) has not happened yet — giving a
#      pid-start > COMMIT_EPOCH for a daemon that is in fact still stale. A
#      pid-start after COMMIT_EPOCH but NOT after DEPLOY_EPOCH is therefore a
#      real, useful CORRELATION (it rules out the common false-positive this
#      point exists to catch) but not a PROOF the live code matches — a
#      pid-start that ALSO clears DEPLOY_EPOCH is the identical bar
#      verify_fresh() uses and stays a genuine positive confirmation.
#      already_fresh() below skips the guarded-restart flag either way —
#      reverting to DEPLOY_EPOCH-only would just reintroduce the original
#      over-flagging bug — but reports PROOF=not_verified (never verified)
#      for the commit-only tier: the same disambiguation this script already
#      applies to every other case it cannot positively confirm (see the
#      PROOF block above).
#   8. (ga-y108i) Complementary to point 7's "is the PROCESS fresh?" question:
#      "does this CHANGE need a restart AT ALL?" A rig can declare, in its own
#      restart_policy.yaml, a global no_restart_paths: [glob, ...] list (e.g.
#      ["daemons/static/**"]) naming paths a daemon re-reads from disk on
#      EVERY request — a live process serving one is never stale, so its age
#      is irrelevant (real incident: a commit touching only daemons/static/
#      demand_previsao.js flagged the SENSITIVE demand-dashboard daemon for a
#      guarded restart; verified by hand that the live-served md5 already
#      matched the merged blob under the pre-merge PID — restarting would have
#      changed nothing). Checked FIRST, against the FULL raw changed-file set
#      (Step 1, before the *.py/template split below) — when EVERY changed
#      file matches a declared glob, this emits OK/asset_served_per_request
#      immediately, before daemon discovery or SENSITIVE/GUARDED classification
#      ever run. Path-based, deliberately NOT extension- or directory-guessed:
#      a *.py helper can be just as exemptable as a *.js file if the RIG says
#      so (e.g. a module that only proxies static bytes), and the reverse
#      holds too — this same rig's templates/ genuinely DOES need a restart
#      (Jinja is compiled+cached at import, point 3/ga-jkj0), so a
#      no_restart_paths glob covering only static/ must never accidentally
#      swallow templates/. A partially-covered changed set (even one file
#      outside every declared glob) does NOT exempt anything — falls straight
#      through to today's classification. An undeclared/absent key is a pure
#      no-op: identical to pre-ga-y108i behavior.
#   9. (ga-dk7fw) Point 8's no_restart_paths is opt-in per rig — real, but it
#      means a rig that never declared restart_policy.yaml (or forgot to list
#      a path there) gets ZERO benefit even for path classes that are
#      universally, unconditionally daemon-irrelevant on EVERY rig: a test
#      file (tests/**) or a doc file (docs/**, *.md) is never imported by any
#      daemon's runtime code, full stop — no rig-specific judgment call is
#      needed to know that, unlike static/ (point 8's own "a *.py helper can
#      be just as exemptable... if the RIG says so"). So this is a SECOND,
#      unconditional short-circuit, framework-default rather than rig-
#      declared, covering exactly {tests/**, docs/**, *.md} — deliberately NOT
#      static/** or templates/**, which stay point-8-only (rig opt-in) because
#      they are NOT universally safe (templates/ especially: blanket-exempting
#      it here would silently reintroduce the point-3/ga-jkj0 stale-Jinja-
#      template regression). Checked first in Step 1, same all-or-nothing
#      shape as point 8 (a mixed lib/+tests/ commit is NOT exempted — falls
#      through to full evaluation on its lib/ file, unchanged).
#  10. (ga-tdzsh) A plist that fails to parse (point 2's plist_args() exit 1
#      path) used to log the identical WARN regardless of whether that label
#      is a live, loaded daemon (real coverage gap: its code can go stale
#      with nobody warned — this hid com.gastown.dolt-server, the CITY'S
#      OWN DATA PLANE, until 2026-09-02/ga-dgrzf) or nothing loaded at all
#      (dead symlink, stale file — harmless). The harmless case is common
#      and noisy enough that it buried the real one. Now split by
#      daemon_is_loaded() (launchd LOAD status — NOT daemon_pid()/live-PID
#      presence, which is empty for both "not loaded" and "loaded but
#      idle" and so can't tell them apart): a loaded label gets an
#      ERROR-level log line naming it and lands in the new PARSE_ERROR_LOADED
#      output field/JSON key; an unloaded one gets a low-priority note and
#      lands in PARSE_ERROR_UNLOADED instead. Neither list feeds VERDICT —
#      an unrelated daemon's broken plist must never block THIS rig's
#      deploy gate — they exist purely so a consumer (a human, or a future
#      watchdog) can grep the structured output for a real gap without
#      reparsing log text.
#  11. (ga-q617u) Point 3's import-level match is single-hop: it only inspects
#      each entrypoint's OWN file for an import of the changed module. A
#      module imported ONLY by a daemons/routes/*.py blueprint file — never
#      by the entrypoint that mounts it — was invisible (real incident:
#      lib/assertiva_cache.py's read_pessoas_ref_items changed; its only
#      caller was daemons/routes/pregao.py, mounted by
#      classification_dashboard.py via `from routes import ..., pregao,
#      ...`; classification_dashboard.py itself never imports
#      assertiva_cache, so it was never flagged, while two UNRELATED
#      daemons that import assertiva_cache directly — for a DIFFERENT
#      function — were flagged instead: a false negative on the one daemon
#      that mattered, hidden behind two false positives on daemons that
#      didn't). daemon_imports_stem_via_routes() adds exactly one more hop,
#      scoped to <entrypoint-dir>/routes/*.py (mirrors the .sh-wrapper-follow
#      pattern in Step 2): a routes file only counts when the entrypoint
#      itself actually mounts it (imports its stem) — otherwise every
#      dashboard sharing one daemons/routes/ directory would inherit every
#      OTHER dashboard's route changes. Still not a full transitive closure
#      (a THIRD hop stays invisible), so the NEEDS_GUARDED_RESTART REASON
#      text now says the affected/guarded list itself can be INCOMPLETE (a
#      false negative), not only that a listed daemon can be a false
#      positive — pre-fix the message warned about just the latter.
#  12. (wa-jts45) Points 1-11 all answer "is a DAEMON's live PROCESS running
#      fresh code?" — a question that structurally cannot see a *.plist this
#      deploy adds/edits for a brand-new SCHEDULED job: it has no live PID to
#      compare staleness against (nothing to flag), and if the deploy touched
#      no .py/template file at all (e.g. scheduling an already-existing,
#      unchanged script for the first time), Step 1's own "no python source
#      or template changed" short-circuit emits OK/not_applicable without
#      ever looking at the new plist. Measured live (wa-sas9j): a merged,
#      gate:passed bead whose new launchd/*.plist was never copied into
#      LAUNCH_AGENTS_DIR at all — "no old process to flag" and "no process,
#      period" collapsed into the identical green signal for a month. Step 1b
#      (right after Step 1's CHANGED, before any early-exit) closes this: any
#      *.plist this deploy changed is checked for (a) present under
#      LAUNCH_AGENTS_DIR and (b) `launchctl list` sees its label — a new
#      VERDICT=JOB_NOT_INSTALLED when either fails. Deliberately NOT also
#      requiring "has it produced a successful run yet" — a job installed by
#      THIS deploy may legitimately not have reached its next scheduled
#      window (a daily 04:35 job checked at 23:00 has nothing to show), so
#      that would false-positive on every ordinary nightly-job delivery
#      instead of catching a real gap; left to the human follow-up named in
#      JOB_NOT_INSTALLED's own ACTION text.
#  13. (ga-pntex) Step 3's import-level/routes-hop matching (daemon_imports_
#      stem(), below) checks each daemon against each changed-file "stem" —
#      for N daemons x M changed .py files, up to N*M checks. Pre-fix, each
#      check re-invoked a fresh python3 ast.parse of the SAME entrypoint file
#      regardless of which stem it was being checked against — measured
#      live: a 33min citywide quality-gate stall (the serial dispatcher calls
#      this synchronously in its critical path), ~1-2 daemons/min processed,
#      ~1% CPU throughout (the cost was process-SPAWN overhead, not
#      computation). Fixed two ways: (a) each file's import-stem set is now
#      computed ONCE and cached (daemon_all_import_stems()), so a subsequent
#      check against the SAME file for a DIFFERENT stem is an in-memory
#      lookup, zero extra python3 spawns; (b) a changed tests/**/docs/** file
#      never contributes its own basename as a candidate stem in the first
#      place (CHANGED_STEMS, precomputed above) — same universal claim point
#      9/ga-dk7fw already established for the whole-changeset short-circuit,
#      applied per-file. (b) is not just a perf nit: pre-fix, a changed test
#      file whose basename happened to collide with a real module name some
#      daemon genuinely imports produced a false-positive AFFECTED.
#  14. (ga-9lsuq0) Points 11/13 still leave Step 3's .py-side matching a BARE-
#      NAME stem comparison (daemon_imports_stem(): every dot-separated
#      import component or "from X import Y" alias, with NO path resolution)
#      at most TWO hops deep (entrypoint + one routes/*.py hop, ga-q617u) —
#      unsound in BOTH directions: two unrelated real modules that happen to
#      share a basename (e.g. lib/x.py vs. daemons/routes/x.py) are
#      indistinguishable to a bare-name check (false positive: importing one
#      flags the daemon when the OTHER is what actually changed), and a real
#      dependency reached only through a THIRD hop or deeper is invisible
#      (false negative). Measured live (2 production deliveries cited on
#      ga-9lsuq0): reproducing the reported changed-file shapes against this
#      script's unmodified matching, in the investigating session's own
#      repro, did NOT reproduce the reported false-positive COUNTS (likely a
#      wider PRE/POST range than the isolated per-story diff used to repro,
#      or a measurement error in the original report — never isolated; see
#      the bead's resolution comment) — but the STRUCTURAL claim holds by
#      inspection regardless of that discrepancy: bare-name matching IS
#      collision-prone, and 2-hop IS not transitive. Separately,
#      whatsapp_automation already computes and SHIPS the correct answer:
#      daemons/deploy_deps.json (scripts/gen_daemon_deps.py) is a real,
#      path-resolved, fully RECURSIVE import closure per daemon entrypoint —
#      the SAME file scripts/compute_deploy_restarts.py already trusts for
#      its own (more consequential — unconditional auto-kickstart) restart
#      decision. Consulted here when present (opt-in by file presence,
#      mirroring restart_policy.yaml's own pattern — point 6): for any
#      entrypoint the file has a "closure" entry for, that closure ALONE
#      (intersected against this deploy's changed files) decides whether
#      THAT entrypoint counts as changed — REPLACING, not supplementing, the
#      ad-hoc direct/import-level/routes-hop checks for it (supplementing
#      via union would still let a bare-name false positive leak through).
#      An entrypoint the file does NOT mention (never generated for this
#      rig, or added after the last gen_daemon_deps.py run) still gets the
#      existing ad-hoc scan, UNCHANGED — coverage is only ever gained per
#      entrypoint, never lost, and a rig with no deploy_deps.json at all
#      (every rig but whatsapp_automation, today) is byte-for-byte
#      unaffected. Scoped to "closure" (the .py import graph) only —
#      template/asset matching (point 3/ga-jkj0) is untouched, a
#      structurally separate question the file tracks under a different key
#      ("assets") this fix does not consume.
#  15. (ga-1ivcn4) The precondition below (PRE_DEPLOY_SHA==POST_DEPLOY_SHA)
#      answers "did THIS invocation's own git-pull change anything" — a
#      question about a RACE, not about the bead. If some OTHER path (a
#      rig's 5-min cron, town-root-reconciler, a manual pull) already
#      advanced RUNTIME_DIR to the merge before this call's own deploy step
#      ran, PRE/POST_DEPLOY_SHA are BOTH already at (or past) that merge —
#      their delta is empty even though the merge itself may have changed
#      live runtime code no daemon has picked up yet. Measured live
#      (wa-ycyf8, 2026-09-17): exactly this let a P0 close with
#      VERDICT=SKIPPED/not_applicable while the affected daemon (notify_
#      only_locked, never auto-restarted) kept serving the old code — closed
#      as delivered with zero verification. When the caller also passes
#      BEAD_MERGE_PRE_SHA/BEAD_MERGE_SHA (point 14's own attribution inputs —
#      quality-gate-dispatcher.sh already computes and threads both
#      through), a true no-op pull now falls back to THAT range instead of
#      declaring SKIPPED outright: same guard chain Step 1b already
#      established (ga-agracx) — never trust the inputs blindly, only fall
#      back when both are non-empty, distinct, and BEAD_MERGE_PRE_SHA is a
#      confirmed ancestor of BEAD_MERGE_SHA in THIS runtime checkout. Every
#      step below (CHANGED, Step 1b, discovery, AFFECTED, restart/guard,
#      verdict) then runs exactly as it would for any other genuine delta —
#      a bead whose own merge is docs/tests-only still legitimately resolves
#      to OK/not_applicable (point 9), and one that reaches a live,
#      not-yet-restarted daemon now correctly reaches NEEDS_GUARDED_RESTART
#      instead of being hidden behind the race. Any guard failure (inputs
#      absent/unresolvable/not-an-ancestor/equal) — including every caller
#      that simply doesn't pass them, e.g. story-delivery.sh's own primary
#      call (it has its own separate MERGE_OWN_* side-channel probe instead
#      — see ga-6zkhci) — falls straight through to today's exact
#      SKIPPED/not_applicable behavior, zero regression.
#  16. (wa-flysp) GUARDED itself stays a single flat list (unchanged — callers
#      already parse it), but every label added to it is ALSO independently
#      classified as own-file-changed vs. closure-only: did THIS label's own
#      entrypoint file/template appear in the diff, or was it flagged only
#      because it (transitively) imports something else that changed? Real
#      incident this answers (wa-aknpy/wa-h140n, 2026-09-18): a daemon whose
#      OWN .py file changed — the single strongest signal this script has —
#      was buried inside a same-day 27-daemon GUARDED list dominated by
#      closure-only noise, and nobody could tell which of the 27 actually
#      mattered without manually re-deriving what Step 3 already knew and
#      threw away. GUARDED_OWN/GUARDED_CLOSURE_ONLY (new fields, always
#      present even empty — same convention as AFFECTED_NOT_RUNNING/
#      PARSE_ERROR_LOADED) surface that split structurally, and REASON's text
#      renders OWN-FILE-CHANGED first, CLOSURE-ONLY second, so the actionable
#      half is never buried under the noise. Presentation/attribution only —
#      changes NEITHER which labels land in GUARDED NOR the VERDICT; a
#      closure-only daemon is still exactly as blocking as before (point 1's
#      false-negative caveat — a real reachability gap can hide in either
#      bucket — is unaffected). A FORCE_RESTART_LABELS entry (point 5's
#      static override — reached only via that separate loop, never via
#      Step 3's own_hit computation, exactly because Step 2 couldn't resolve
#      an entrypoint for it at all — see T50/T61) is classified GUARDED_OWN
#      by construction: it is an explicit operator directive, the strongest
#      signal this script has, never "known closure-only noise".
#  17. (ga-8q1ulq, building on wa-th4b1) Point 16's split is still file-level:
#      "this label's own file is in the diff" vs. "this label only imports a
#      file that is". Measured live 18/09 on three real halts (wa-46k9n,
#      wa-6m0ec, wa-ut5lc): even with that split, each one still left 19-29
#      daemons with no way to tell which, if any, actually EXECUTES the
#      changed code — a human (thies-wa) walked the call graph by hand every
#      time, and the real answer was 1 daemon (or 0) each time (confirmed
#      even inside GUARDED_OWN: wa-ut5lc's com.whatsapp.conversation-monitor
#      had its own file in the diff yet was NOT among the daemons thies-wa
#      confirmed actually call a changed symbol — an own-file change can
#      still touch code nothing calls). The rig's own scripts/
#      compute_symbol_reachability.py (wa-th4b1, already gate-passed and
#      live) already answers "does this entrypoint's call graph reach a
#      symbol that actually changed", not just "does it import the file that
#      changed" — but nothing in this HQ copy ever called it: the WA rig's
#      own scripts/daemon-refresh.sh wrapper and daemon_refresh_advisory.py
#      do, but story-delivery.sh calls THIS file, which didn't (confirmed
#      live by the Mayor on wa-th4b1: "ela nunca chama o
#      compute_symbol_reachability.py ... só ranqueia own-file ×
#      closure-only"). When $RUNTIME_DIR/scripts/compute_symbol_
#      reachability.py exists, every label in GUARDED (both point-16
#      buckets — see the conversation-monitor case above) is independently
#      classified a THIRD way, via symbol_reachability_manifest_entry() +
#      one batched compute_symbol_reachability.py --batch call (ga-4oh2r6 —
#      see point 18 below for why this is one call, not one per label):
#        SYMBOL-CONFIRMED         — the entrypoint's call graph reaches a
#                                   symbol that changed in this window
#                                   (via=direct or via=graph).
#        SEM EVIDÊNCIA DE SÍMBOLO — ran cleanly, found no such path (still
#                                   just import-closure noise; same caveat as
#                                   CLOSURE-ONLY — not a full transitive
#                                   closure, a false negative can hide here).
#        NÃO CALCULADO            — no resolved entrypoint, the batch
#                                   invocation gave no usable answer at all
#                                   (nonzero exit or total-budget timeout), or
#                                   this label's own line never arrived in the
#                                   batch's output (killed mid-run — the
#                                   calculator flushes each entry as it
#                                   completes, so this only affects whichever
#                                   entries hadn't finished yet), or its answer
#                                   was reaches=false but the calculator's own
#                                   warnings flag the analysis as partial or
#                                   unrunnable (point 19). NEVER folded
#                                   into SEM EVIDÊNCIA — an unanswered
#                                   question is not a negative answer (the
#                                   same distinction PROOF's not_verified
#                                   already draws for the verdict as a whole,
#                                   applied here per daemon).
#      Presentation/attribution only, exactly like point 16: NEVER changes
#      VERDICT, NEVER removes a label from GUARDED or moves it between
#      GUARDED_OWN/GUARDED_CLOSURE_ONLY — only adds an independent, always-
#      present-even-empty third split (GUARDED_SYMBOL_CONFIRMED/_NO_EVIDENCE/
#      _NOT_COMPUTED) and a matching REASON section, rendered after the
#      point-16 sections. Window: prefers BEAD_MERGE_PRE_SHA/BEAD_MERGE_SHA
#      (this bead's own attribution range, point 14/ga-agracx) over the wider
#      PRE_DEPLOY_SHA/POST_DEPLOY_SHA when the same ancestor-guard used there
#      passes — a narrower, more relevant diff makes for a more precise
#      reachability answer, the same reason attribution prefers it elsewhere
#      in this file. Closure: the entrypoint's real deploy_deps.json closure
#      (point 14) when covered, else the full $CHANGED_PY set — coarser, but
#      Step 3's ad-hoc matching (direct/import-stem/routes-hop) does not
#      retain which specific changed file triggered a given label, and
#      threading that through its exactly-tuned branches is out of scope
#      here (see json_closure_for_entry()'s call site in
#      symbol_reachability_manifest_entry()). A same-named-function collision
#      this coarser closure can invite is the underlying tool's own
#      documented, accepted bias — it promotes toward SYMBOL-CONFIRMED rather
#      than hiding a real one. A rig without the script behaves identically
#      to today, no error: SYMBOL_SCRIPT simply doesn't exist, the whole
#      block is skipped, and all three new fields stay empty. Bounded cost:
#      SYMBOL_REACHABILITY_TOTAL_TIMEOUT for the ONE batch invocation (see
#      point 18) — tripping it degrades every label that hadn't finished
#      yet to NÃO CALCULADO rather than stalling the halt (the caller
#      already wraps this whole script in `timeout 180`).
#  18. (ga-4oh2r6, replacing point 17's per-label subprocess) Point 17 called
#      compute_symbol_reachability.py once PER GUARDED label — bounded by
#      SYMBOL_REACHABILITY_TIMEOUT (5s) per call and SYMBOL_REACHABILITY_
#      TOTAL_TIMEOUT (30s) for the whole loop. Measured live 18/09, the first
#      real production run after merge (story-delivery.log:120141-120158):
#      6 of 17 daemons hit the 5s per-daemon timeout, the other 11 were
#      skipped once the 30s total budget was already spent — 17/17 landed on
#      NÃO CALCULADO, the feature shipped live and delivered nothing on its
#      first real run. Root cause: each subprocess re-fetched (git show) and
#      re-parsed (ast) every file in its own entrypoint+closure from
#      scratch, with zero sharing across daemons — measured on this rig's
#      real deploy_deps.json, closures run 130-211 files each and overlap
#      ~86% between daemons (2517 summed paths across 17 daemons, 340
#      distinct). Fix: compute_symbol_reachability.py's --batch mode
#      (wa-zqyi4, companion bead, same "consult the rig, don't vendor a
#      second copy" choice this whole point-17/18 layer already made) takes
#      ALL of this run's GUARDED entries in one manifest and answers them in
#      one process with a shared (ref,path) cache — measured on the real
#      repro window (979f89533..d5383b04b, whatsapp_automation, same 17
#      daemons): ~3-5s total, where the unbatched loop had been timing out
#      at 30s on roughly half of repeated runs under this machine's real
#      load (`uptime` load average ~30 — fork/exec of hundreds of `git show`
#      subprocesses competes for scheduler CPU under load in a way one
#      persistent process's pipe I/O does not; see GitBatchReader in the
#      rig's compute_symbol_reachability.py). SYMBOL_REACHABILITY_TIMEOUT
#      (the old per-daemon bound) is gone — there is only one process now,
#      so only SYMBOL_REACHABILITY_TOTAL_TIMEOUT still applies, to that one
#      call. Classification semantics (SYMBOL-CONFIRMED/SEM EVIDÊNCIA DE
#      SÍMBOLO/NÃO CALCULADO, never promoted into VERDICT, never removing a
#      label from GUARDED) are UNCHANGED from point 17 — this point only
#      changes HOW the answer is computed, never what it means.
#  19. (ga-j3lh6p) A guarded daemon that restart_policy.yaml lists as
#      notify_only_locked ("Trava humana: NUNCA auto" — e.g. demand_dashboard
#      hosts the outreach_worker in-process, a restart halts outreach) can never
#      be made fresh by ANY automation. A consumer that holds a delivery for "a
#      still-stale guarded daemon" therefore holds it FOREVER once that is the
#      only one left (wa-z66jb 20/09: delivery:deploy-pending permanent, closed
#      by hand after ~20min of investigation, then wa-ho1ol the same day) —
#      even when point 17's split already says that daemon's entrypoint has NO
#      call-graph path to any symbol this window changed: staleness that is
#      cosmetic and never going to clear. Nothing consumed that answer.
#      GUARDED_LOCKED_COSMETIC names, in ONE place that owns both facts (the
#      policy file and the split), the GUARDED subset that is (a) locked — at
#      least one entrypoint in notify_only_locked and NOT explicitly
#      allow-listed in auto/deploy_restart (the same "explicitly safe first"
#      precedence policy_says_sensitive() applies), and only when the policy
#      PARSED (an unreadable file proves nothing is locked) — AND (b) in
#      GUARDED_SYMBOL_NO_EVIDENCE. It only ANNOTATES: VERDICT and GUARDED never
#      change; the consumers (story-delivery.sh Step 5b, quality-gate-
#      dispatcher.sh) decide, and release only on POSITIVE membership — every
#      still-stale label named here — never on an emptiness inferred from a
#      missing field. A locked daemon whose symbol IS reached (SYMBOL-CONFIRMED)
#      or was never computed stays a real hold: this is NOT "ignore
#      notify_only_locked".
#      What makes (b) trustworthy: compute_symbol_reachability.py returns
#      reaches=false not only for "analysed cleanly, found no path" but ALSO for
#      an unparseable or absent ENTRYPOINT ("reaches=False por padrão seguro",
#      "não dá pra avaliar") and after DROPPING a closure file whose structural
#      diff failed (a possible false negative). Those used to land in SEM
#      EVIDÊNCIA DE SÍMBOLO — harmless while that section was only presentation,
#      unsound the moment a release depends on it. They are NÃO CALCULADO now:
#      the same erro != vazio distinction point 17 already draws for a crash or a
#      missing line, applied to the calculator's own warnings. The ONE warning
#      that leaves the answer trustworthy is "<closure file>: ausente em --after
#      (<sha>) — ignorado" (a file added by a commit later than the range
#      examined, or deleted): nothing else about the analysis is affected, and
#      demanding zero warnings would only ever release a story merged at the tip
#      of the runtime (the closure JSON is the runtime's CURRENT one). A result
#      with no "warnings" list at all (a calculator that predates the field)
#      cannot be verified clean and is NÃO CALCULADO too.
#      The bound this puts on the claim: "no call-graph path" is not proof — a
#      changed module-level constant read by an unchanged function, or a call
#      chain the AST walk does not follow, is invisible to it (see point 17's
#      "not a full transitive closure"). For a daemon that automation may
#      restart that residual risk is what the guarded-restart hold exists for;
#      for one that automation may NEVER restart, the alternative is a hold that
#      can never clear, which is why only the locked class is released on it.
#  20. (ga-abofl6) Points 1-19 all answer "does this entrypoint's CLOSURE/import-
#      graph reach a changed file?" — a family of increasingly careful
#      REIMPLEMENTATIONS of that question, never a consultation of the rig's
#      OWN answer. MEDIDO 21/09: at the same instant, closure (what this script
#      used) said 16 daemons needed a restart; whatsapp_automation's own
#      scripts/detect_stale_daemons.py --mode own (already tested, already
#      scheduled daily via com.whatsapp.stale-daemons-daily, already the tool
#      that ESCALATES real staleness to a bead) said 2 — and of those 2, one
#      (campaign_scheduler) was itself cosmetic for a reason neither detector
#      alone could see (an added parameter whose else-branch is byte-identical
#      to the old code). Cost: four same-shaped alerts in one day demanding a
#      guarded restart of up to 14 production daemons — including
#      demand_dashboard, which hosts outreach and carries a human lock — each
#      requiring a human to read a diff by hand to learn it wasn't needed.
#      FIX (per CLAUDE.md's own "Deploy / Restart Hygiene": restart only who
#      actually USES the new symbol): when the rig exposes a verdict tool,
#      CONSUME it, don't reimplement it — two implementations of the same
#      question diverge by construction, which is exactly what happened here.
#      DESIGN CONSTRAINT this fix cannot violate: not every rig has this
#      detector, and "the rig said no" must never look identical to "the rig
#      has no way to say" — today those two collapse into the same silence.
#      So: $RUNTIME_DIR/scripts/detect_stale_daemons.py, when present, is
#      invoked ONCE (--mode own --no-fetch --json, bounded by
#      RIG_STALE_DETECTOR_TIMEOUT) for a {"known":[...],"affected":[...]}
#      answer keyed by entrypoint relpath — mirroring deploy_deps.json's own
#      K:/A: shape (header point 14) precisely so Step 3 below reuses the
#      identical "trust exclusively when covered, fall through only when it
#      isn't" pattern, with the rig detector taking precedence OVER deploy_
#      deps.json's broader closure (own mode already folds in registered
#      template/static assets AND one-hop imports — see detect_stale_
#      daemons.py's own docstring — so a covered entry's verdict already
#      accounts for what the ad-hoc/JSON-closure checks would otherwise ask).
#      RIG_DETECTOR_USED (rig-level: was it consulted successfully this run —
#      0 for both "absent" and "present but crashed/timed out/bad JSON", the
#      same fail-soft default every other point-14-shaped consultation in
#      this file already uses) plus AFFECTED_RIG_DETECTOR/GUARDED_RIG_
#      DETECTOR (label-level: which of THIS run's AFFECTED/GUARDED members
#      came from it) are the new always-present fields that let a consumer
#      tell "the rig detector ran and confirmed nothing needed restarting"
#      apart from "it was never asked" — the exact distinction this bead's
#      own description demanded, and the one thing an annotation-only layer
#      (points 16-19) could never provide, because none of those change
#      membership. This one does, deliberately: suppressing the false
#      positive IS the fix, not a side effect of one.
#  21. (ga-jjgcaw) Every point above asks WHICH daemon a changed file reaches;
#      none asks whether the file changed in a way a running process could
#      notice. MEDIDO 29/09 (wa-7oqxq): commit 36146a6ba edited lib/
#      human_name_guard.py only in comment lines (ast.dump of old and new is
#      identical), yet the delivery HALTED asking for a guarded restart of
#      three importers — one of them conversation-monitor, which processes
#      inbound — for a restart that changes nothing. The Mayor released four
#      such halts by hand that day, proving AST equality each time. Now a
#      changed *.py whose old and new versions parse to the SAME AST
#      (comments, blank lines, quote style, wrapping) is dropped from $CHANGED
#      before any closure/import matching (Step 1c below), and from the
#      per-daemon narrowing set (ga0fawwr_narrow_changed).
#      THAT ALONE DOES NOT REACH A DAEMON THE RIG DETECTOR COVERS (gate
#      ga-yxz43u): point 20 trusts detect_stale_daemons.py EXCLUSIVELY for those
#      entries — in production every WA daemon, the three incident importers
#      included — and its --mode own is a bare timestamp rule (newest commit on
#      the daemon's file + registered assets + one-hop imports is newer than the
#      process start) that never reads $CHANGED. Being stateless it also re-flags
#      those importers on the NEXT deploy with any real python change, whose own
#      window holds no cosmetic file. So Step 3b (rig_detector_cosmetic_only)
#      re-examines every label the detector flagged, against the code its process
#      LOADED (newest commit at or before its start, not the deploy window — a
#      real change from an earlier unrestarted deploy is then still seen), and
#      downgrades it ONLY when every changed file that could explain the flag
#      (own file, registered assets, deploy_deps.json closure, anything imported)
#      parses to the same AST as that version. Anything else keeps the label
#      flagged and logs why: an entry the detector does not cover, a changed
#      template it renders, no live pid or start time, no commit to compare
#      against, an entrypoint that does not parse, no changed file that explains
#      the flag (unexplained is not cosmetic), a classifier failure, or any file
#      that is not AST-identical — a changed asset of any extension included,
#      since only *.py can be classified. FORCE_RESTART_LABELS is never
#      reconsidered. A cosmetic-only deploy still exits at the early OK below
#      before the detector is consulted; the importers it leaves stale-by-
#      timestamp are cleared by Step 3b on the deploy that follows.
#      Detector-side only: it removes a false positive, nothing restarts.
#      Deliberately NARROWER than "no runtime effect", because a wrongly
#      dropped file hides a real stale daemon while a wrongly kept one costs a
#      restart request: docstrings are NOT stripped (click/typer/FastAPI/
#      argparse serve them and __doc__ is readable); a shebang edit, a mode-
#      only change (same bytes), an added or deleted file, an unparsable file,
#      a file over 2 MiB and a missing blob all KEEP the file — "could not
#      tell" is not "cosmetic". The classifier compares BLOBS, not modes, so a
#      chmod combined with a comment edit in one deploy is dropped; a chmod
#      alone (identical bytes) is kept.
#      Accepted residuals: line numbers shift (tracebacks, %(lineno)d) and a
#      module that reads its own source text would see different bytes. On the
#      $CHANGED-based path (daemons the rig detector does not cover), "the
#      running process already executes identical code" holds only if the
#      daemon is running the PRE-deploy version: one left stale by an EARLIER
#      unrestarted deploy, with no .perdaemon "stuck" record (ga-n2jnsa widens
#      those back regardless), used to be re-flagged incidentally by any later
#      touch of the same file and now is not (untouched files already had that
#      blind spot). On the rig-detector path Step 3b instead compares with the
#      process's own loaded version, taken from git history at its start time;
#      a process started while the runtime checkout lagged that history could
#      have loaded something older (the assumption the rig detector's own
#      _mudou_interface makes too). The early OK for a cosmetic-only deploy sits
#      before the FORCE_RESTART_LABELS fold, exactly like the pre-existing "no
#      python changed" OK just after it: a forced label is not restarted by a
#      deploy that changed no daemon code.
#      The per-COMMIT probe inside ga0fawwr_daemon_closure_epoch is left raw:
#      it only ever removes flags (already_fresh), and a python spawn per
#      commit per label is not worth it. Not applied to *.sh — a shell "#"
#      line can be data (heredoc body, multi-line quoted string) and there is
#      no parser here to tell the two apart.
#  22. (ga-0bw1ic) Point 3's template match compared FILE NAMES only, and
#      `index.html` is the most common template name in the rig. MEDIDO 03/10
#      (wa-5wnpjt.1): a diff touching only viewer/index.html (a static page
#      served from S3, rendered by no daemon) marked br.urblink.processo
#      OWN-FILE-CHANGED and held the gate — because processo_lookup/app.py does
#      render_template("index.html"), from its own processo_lookup/templates/.
#      Now the name is resolved to the PATH its daemon loads it from — the Flask
#      app's template_folder (default <entrypoint dir>/templates, or a literal
#      template_folder=) — and compared with the changed files as FILES, not as
#      spellings of a path (device+inode when both exist, else real path, else
#      literal path for a file this deploy deleted), so neither a tracked
#      symlink such as templates -> ../shared/templates nor a case-insensitive
#      filesystem ("Templates/" vs "templates/") can hide an edit. A
#      same-named file elsewhere is dismissed ONLY when all of this is proven:
#      the resolved file exists at its own real path, did not change, and the
#      entrypoint configures no loader of its own (Flask's default loader reads
#      the app's template folder before any blueprint's). A dismissal that
#      actually set a same-named changed file aside is logged at every place it
#      can take a label out of AFFECTED (Step 3, the rig-detector cosmetic
#      check, the ga-0fawwr narrowing window). own_hit's OWN/CLOSURE_ONLY split
#      never dismisses anything, but when it keeps OWN on a by-name match alone
#      it says so (OWN_TEMPLATE_BY_NAME, a log line, a qualifier in REASON).
#      Anything not proven keeps the old name match — "could not tell" stays
#      flagged: no or several Flask(...) calls, a computed template_folder,
#      root_path=, **kwargs, jinja_options=, an assigned app.jinja_loader /
#      template_folder / jinja_env, jinja_env.loader or .searchpath touched, one
#      of the jinja2 loader classes in LOADER_CLASSES, an entrypoint that
#      does not parse or cannot be read, a resolved file not on disk (a
#      blueprint's loader may serve it), reachable only through a symlink that
#      matched no changed file, or a RUNTIME_DIR whose place in its git repo
#      cannot be read (see the "Changed paths" residual below). The rig-detector cosmetic check words such a hit
#      as a guess ("MAY have changed ... matched by file name only"), never as
#      fact. Such a label is listed in
#      AFFECTED_TEMPLATE_BY_NAME with a log line naming the files, so the count
#      of verdicts resting on a name guess is visible; a label whose OWN-FILE-
#      CHANGED class (not its AFFECTED status) rests on that guess is listed in
#      OWN_TEMPLATE_BY_NAME. A python3 failure in the
#      matcher is the same third state. Does NOT loosen ga-jkj0: a template the
#      process cached still needs a restart; only name -> path changed. All
#      four template call sites (Step 3 affected and own_hit,
#      rig_detector_cosmetic_only, ga0fawwr_label_hits) share ONE function,
#      daemon_renders_changed_template(), so they cannot disagree.
#      Accepted residuals (named so a "clear" is not read as more than it is):
#      - own_hit (OWN-FILE-CHANGED) is still set for a by-name match: a guess must
#        not move a label into CLOSURE_ONLY, the bucket the symbol-reachability
#        check may downgrade. It is not silent any more (gate FAIL 2, ga-0bw1ic):
#        a label whose own_hit rests ONLY on a name-matched template (no
#        entrypoint .py of its own in the diff, no template matched by path) is
#        listed in OWN_TEMPLATE_BY_NAME, logged, and worded in REASON as a guess.
#        This is separate from AFFECTED_TEMPLATE_BY_NAME, which covers only a label
#        whose whole AFFECTED verdict is the template: Step 3 does not look at a
#        template once another mechanism (an import, say) has flagged the label.
#      - "The entrypoint configures no loader" is proven from the entrypoint's own
#        AST only (same single-hop reach as the render_template match). A loader
#        swapped in by an IMPORTED module (init_app(app) setting app.jinja_loader),
#        through an aliased handle (env = app.jinja_env; env.loader = ...), or by
#        a loader class bound under another name is invisible: absence of evidence
#        there is read as a clear.
#      - Changed paths come from git (diff --name-only) relative to the git
#        TOPLEVEL, while <entrypoint dir>/<folder>/<name> is relative to
#        RUNTIME_DIR. The first version compared the two as one root, which is
#        wrong for rig "gascity" (runtime_dir .gascity-gastown-hq inside git_repo
#        /Users/athos/gt): a real edit to the daemon's own template found no
#        match and was DISMISSED (gate FAIL on 47aa86223). The matcher now roots
#        every changed path at RUNTIME_DIR with `git rev-parse --show-prefix`,
#        asked once per RUNTIME_DIR (template_git_prefix): "" means RUNTIME_DIR is
#        the toplevel, "sub/" means it sits below it, and a changed file outside
#        RUNTIME_DIR becomes a ../-path (a different file, never equal to one
#        inside). If git cannot say, there is no path comparison and no clear: the
#        name match is kept, marked BY NAME, and the log says why. The .py
#        entrypoint matchers are unchanged by this bead: they try the exact path
#        first and fall back to the basename, so below the toplevel they fail
#        toward flagging; the no_restart_paths and deploy_deps matchers were not
#        re-examined here.
#      - git prints a path with non-ASCII characters in its quoted form
#        ("caf\303\251.html") unless core.quotepath is off, and the
#        `git diff --name-only` calls that feed $CHANGED use the default. A
#        changed template with such a name matches nothing, by path or by name,
#        and is read as unchanged with no log line (measured with a template
#        named café.html). Not changed by this bead: the fix is
#        `-c core.quotepath=off` on every call that feeds $CHANGED, which touches
#        every matcher, not just this one. No tracked template in ~/gt or the
#        rig repos has a non-ASCII name today (measured 03/10: 154 templates, 0).
#      - render_template("/abs/x.html") makes os.path.join drop the folder; Flask
#        does not load absolute names, so this is not a realistic input.
#      - rig_detector_cosmetic_only looks at this deploy's templates only, as the
#        name match always did; an earlier window's template is seen only if the
#        rig registers it as an asset.
#
#  23. (ga-n3czl1) Every point above asks WHICH daemon a change reaches and whether
#      its process got NEWER. None asks whether the new process can RUN. MEDIDO
#      06/10: wa-acp18q merged `from lib import dispensada` into a route; the
#      classification_dashboard (Pregao, :8086) launches with only lib/ and
#      daemons/ on sys.path (the repo root is not there), so it died at import,
#      launchd crash-looped it, and verify_fresh() above called every respawn
#      FRESH (a new pid, started after DEPLOY_EPOCH) — VERDICT=OK, PROOF=verified,
#      502 until the Athos reported it. The tests had passed because pytest runs
#      from the repo root. Two checks close it, both feeding the existing
#      FRESH_FAIL -> VERDICT=VERIFY_FAILED path (so story-delivery.sh and
#      quality-gate-dispatcher.sh hold, announce and mail the Mayor with no change):
#      (a) IMPORT SMOKE, per label, BEFORE the restart (and, for a sensitive
#          daemon, before its drain): daemon-import-smoke.py rebuilds the launch
#          from the plist (interpreter, entrypoint, WorkingDirectory,
#          EnvironmentVariables on launchd's minimal env — the CALLER's PYTHONPATH
#          is not inherited; a bash wrapper is read, never run) and executes the
#          entrypoint's top level in a new process, minus its __main__ block. It
#          answers PASS / FAIL / UNKNOWN. Only FAIL (ImportError or SyntaxError)
#          blocks: the label goes to IMPORT_SMOKE_FAIL + FRESH_FAIL, is NOT
#          restarted, and the running process keeps serving the previous code. PASS
#          and UNKNOWN proceed exactly as before; UNKNOWN (a launch form it does
#          not emulate, no interpreter, a timeout, any non-import exception at
#          import time) is listed in IMPORT_SMOKE_UNKNOWN so "not smoked" is never
#          readable as "smoked". Skipped under DRY_RUN (a freshness probe is not a
#          restart). DAEMON_SMOKE_TIMEOUT bounds one run (default 45 s; measured
#          7-11 s wall for the Pregao dashboard under load 60).
#      (b) STABILITY, after the restarts: the same pid must be present at
#          RESTART_STABLE_SECS/2 and at RESTART_STABLE_SECS after the label was
#          verified fresh (default 60/30 s; 0 turns it off). Two samples, not
#          "same pid as at verify", because `kickstart -k` has a known port-bind
#          race (ga-l7n3v) in which the first process dies once and its respawn is
#          healthy; a crash loop at launchd's 10 s respawn throttle changes the pid
#          between any two samples 30 s apart. A daemon that crashes LESS often
#          than the gap (say every 40 s) can still get through both samples: this
#          is a check for the boot-time crash loop, not a health probe. A label
#          that fails goes to
#          RESTART_UNSTABLE + FRESH_FAIL. The wait is absolute per label, so a
#          batch of restarts shares one window instead of stacking them.
#      Not covered, named so a PASS is not read as more than it is: an import
#      error that only fires lazily (inside a handler or thread), an entrypoint
#      whose wrapper is dynamic or indented, `-m`/gunicorn launches (UNKNOWN), a
#      daemon that is up and bound but wedged, and any restart done by a path
#      other than this script (the rig's own deploy_daemons.sh / auto-restart).
#
#  24. (ga-8hfols) Everything above decides a daemon's freshness from the DIFF: which
#      commits touch its closure, and whether its process started after the newest
#      one's COMMIT time. The rig baseline (story-delivery.sh) only ever advanced on
#      that kind of verdict, so a reboot that restarted every KeepAlive daemon proved
#      nothing to it. MEDIDO 11/10: reboot 10/10 23:40, every WA daemon lstart
#      23:41:51, yet the rig marker stayed on e078b5686 (09/10) and 29 daemons read
#      "guarded" on every later delivery, because a notify_only_locked daemon nobody
#      may restart held the whole rig back. What was missing is the PROCESS proof:
#      the OS says when each daemon started, the checkout's reflog says what HEAD was
#      then, and a process that started while HEAD was H runs code at or after H —
#      PROVIDED it runs $RUNTIME_DIR's checkout, the one reflog the consumer reads. For
#      a daemon whose code lives in another clone (EXTRA_RUNTIME_ROOTS: painel-prod is
#      hand-synced minutes behind HEAD) the same start time proves nothing, so the
#      helper also reports WHICH labels it cannot tie to $RUNTIME_DIR.
#      This helper only REPORTS, raw: LSTART_EPOCHS (output below) is the start epoch
#      of every daemon whose baseline is in question (GUARDED, FRESH_FAIL, or recorded
#      'stuck' in DAEMON_BASELINE_OVERRIDES) AND positively pinned to $RUNTIME_DIR;
#      LSTART_UNPINNED names the questioned ones that are not. It decides nothing and
#      changes no verdict; story-delivery.sh joins it with the reflog. Three states per
#      label, never collapsed: a number (pinned, readable), UNPINNED (the clone it runs
#      is another one or cannot be told: no epoch is printed for it at all), or neither
#      (pinned but no live pid / ps or date unreadable). Nothing is ever written as 0 or
#      as "fresh": absent means "não sei".
#
#  25. (ga-lksmar) `python -m pkg.mod` launches. Step 2 used to learn a daemon's
#      entrypoint only from a `.py` token — in the plist's ProgramArguments, or in
#      a wrapper .sh the plist runs. The WA discador-cockpit is neither: its
#      wrapper does `cd "$BASEDIR/lib"` and then `exec …/python3 -m
#      predictive_dialer.screen_pop_web`. It resolved to NO entrypoint, was
#      registered (ga-fzfqsu) with an empty entry set, and so no diff could ever
#      mark it AFFECTED: wa-8uld04.5.1 changed lib/fila_ligacoes.py, which the
#      cockpit executes (route /ligacoes), and the post-merge check listed
#      map-viewer alone — the cockpit kept running the old code until someone
#      restarted it by hand ("merged" is not "live").
#      Now: resolve_dash_m() ties a `-m` module to a file by trying, in order, the
#      dirs the wrapper `cd`s into (the last one first), the plist's
#      WorkingDirectory and the runtime root, each as <mod>.py then
#      <mod>/__main__.py. It reads the wrapper's text only (cd targets and
#      `python… -m <module>` on one line, comments stripped) — it never runs or
#      sources it. Also fixed: the direct plist `-m` branch passed a bare
#      relative path to resolve_relpath(), which only accepts absolute or
#      $VAR-prefixed tokens, so that branch never resolved anything. MEASURED on
#      the WA rig (DRY_RUN, 23/10): 8 labels that were registered with no
#      entrypoint now resolve (the cockpit, discador-metrics, 4 email-companion-*,
#      2 cpf-status-monitor*); a change to
#      lib/predictive_dialer/screen_pop_web.py went from AFFECTED=<empty> ("touches
#      no live daemon") to AFFECTED=com.whatsapp.discador-cockpit.
#      What it does NOT do:
#        - follow a launch shaped `"$PY" -m mod`, a `-m` on one line and its module
#          on the next, a computed `cd`, or PYTHONPATH entries other than the
#          runtime root. Those are not guessed.
#        - reach further than Step 3 already does. Resolving the entrypoint is
#          necessary, not sufficient, for the exact wa-8uld04.5.1 case: the cockpit
#          reaches lib/fila_ligacoes.py through lib/predictive_dialer/
#          fila_ligacoes_web.py (two hops, the first not under routes/), which the
#          one-hop-plus-routes rule of point 11 does not follow — the same dry-run on
#          that commit still says "touches no live daemon". That half belongs to the
#          deploy_deps.json closure generator (wa-8tgg8s, WA repo).
#      Not silent any more: when a launch leaves a RUNNING label with no entrypoint
#      at all, or names a `-m` module that matches no file, stderr gets a "NÃO
#      RESOLVIDO" line per label and stdout gets UNRESOLVED_ENTRYPOINTS=. A label
#      with no live process is not listed (it loads current code at its next start;
#      measured on the WA rig: 52 of the 59 unresolved labels were not running, so
#      the list is 7 instead of 59). A launch
#      that merely HAS a missed `-m` next to a `.py` that did resolve is not seen at
#      all, so it is not reported. A third-party module (`-m flask`) is correctly
#      unresolved and reported too: "which file does flask run" is exactly what
#      this script cannot tell.
#
#  26. (ga-5ul9r0) `$VAR/file.py` where the WRAPPER assigns VAR. The WA
#      anuncios-dashboard and leiloes-dashboard wrappers do
#      DIR="$BASEDIR/daemons/anuncios" and then `exec python3
#      "$DIR/anuncios_dashboard.py"`. The `.py` pass of the wrapper-follow drops the
#      `$DIR/` prefix and looks for the bare file name at the runtime root, where it
#      is not (it is under daemons/anuncios/), so both — live processes — stayed
#      NÃO RESOLVIDO (point 25) and no diff could mark them AFFECTED.
#      Now: for every `$VAR/rest.py`, `${VAR}/rest.py` or `"$VAR"/rest.py` in the
#      wrapper's non-comment text, resolve_var_py() tries the directory of each plain
#      assignment to VAR (`VAR=…`, `export VAR=…`, `readonly VAR=…`; the last one
#      first) and takes the first that holds rest.py. Same text-only rule as point
#      25: the wrapper is never run, sourced or eval'd. A leading `$X/` in the value
#      is ASSUMED to be the wrapper's base directory (it is the runtime root), as
#      resolve_reldir() assumes for a `cd` target; the file must exist there.
#      What it does NOT do (each stays NÃO RESOLVIDO for a running label, none is
#      guessed): a computed value (`$(…)`, backticks), a single-quoted one, a `..`
#      component in the value or in rest, a directory that does not hold the file, a
#      variable the wrapper never assigns, and a chain (`A="$B/x"` after
#      `B="$BASEDIR/y"`: B is taken as the root, so only a lucky same-named
#      directory could resolve it). Not covered either: the wrappers that exec
#      nothing from the repo (com.phoneproxy.adbforward*, com.phoneproxy.relay*,
#      com.urblink.dialer-ari-tunnel) — "could not check" is the right answer there.
#
#  27. (ga-maor6ab) already_fresh()'s floor was the COMMIT time of the change, but a
#      commit is dated when its author made it, not when the code reached the
#      checkout the daemons run from. MEDIDO 11/11 (wa-j0af6b): the fix to
#      daemons/inbound_sweep.py was committed 08:57:33, arrived in the runtime
#      checkout at 09:17:55 (HEAD reflog), and com.urblink.inbound-sweep had started
#      09:05 — after the commit, before the code. already_fresh() read that as "plausibly
#      already running the new code", the label went to ALREADY_FRESH, and the one
#      daemon whose OWN file was in the diff was missing from the NEEDS_GUARDED_RESTART
#      list (the verdict named central-sender and procob-api instead — not false
#      positives: both reach the file through their import closure, central-sender via
#      lib/device_human_sender.py's deferred `from daemons import inbound_sweep`). Same class on
#      17/10 (demand-dashboard). The floor is now the LATER of the commit time and the
#      time the floor commit became reachable from $RUNTIME_DIR's HEAD
#      (runtime_arrival_epoch(), the helper story-delivery.sh already uses for its
#      own re-probe floor). Only ever stricter than before: it can turn a false
#      "already fresh" into "not fresh", never the reverse. Three states: arrival
#      known (floor = max) / arrival cannot be read (reflog missing, the commit not in
#      HEAD, a timestamp that does not parse) -> the daemon is NOT claimed fresh, a
#      log line says why, and the usual guarded/safe restart path runs / the bounded
#      walk hits its cap -> the oldest entry seen, which is later than the true
#      arrival, so still the strict side.
#  28. (ga-kqdrpdz) PROBE MODE — `PROBE_LSTART_LABELS="<label> ..."` (env). The task
#      reconciler in story-delivery.sh holds a bead as delivery:pending-restart until the
#      daemons its gate comment names run code at or after the merge, and used to never look
#      again (23 of 24 held WA beads had every daemon restarted days earlier, 10/12). Its
#      re-check (ga-kqdrpdz, story-delivery.sh Step 1b) asks through this mode: given the labels, the helper skips every other step and
#      prints ONE line `PROBE_LSTART=<label>=<state> ...` (exit 0), then stops. Same RUNTIME_DIR
#      / EXTRA_RUNTIME_ROOTS / LAUNCH_AGENTS_DIR / LAUNCHCTL_BIN / PS_BIN inputs as the
#      LSTART_EPOCHS report of point 24, same pin classifier (lstart_pin_classify), same epoch.
#      Five states, never collapsed:
#        <epoch>     live process, positively pinned to $RUNTIME_DIR: its start time (unix)
#        UNPINNED    live process — or a scheduled job between runs — whose code is NOT positively
#                    the runtime checkout (an EXTRA_RUNTIME_ROOT clone, an unreadable plist): a start
#                    time is no proof, and neither is "the next run loads what is on disk" (ga-qmplpyp)
#        NOTLOADED   launchd answers and says the label does not exist (`launchctl list <label>` rc 113,
#                    "Could not find service"): nothing runs the old code. Any other failure of that
#                    call is "não sei" (ga-qmplpyp)
#        SCHEDULED   loaded, no live process, plist has StartInterval/StartCalendarInterval and no
#                    KeepAlive, AND positively pinned to $RUNTIME_DIR: the next run loads whatever is
#                    on disk then
#        (absent)    não sei — loaded but no live pid and not scheduled (a KeepAlive daemon that is
#                    down), a PID key launchctl printed that could not be read (a running job we
#                    cannot see), ps/date unreadable, launchd not answering or failing for a reason
#                    other than "no such service". NEVER read as fresh.
#      It only REPORTS; it restarts nothing and decides nothing. The consumer joins an <epoch>
#      with the checkout's reflog (runtime_head_at_epoch) to say whether the merge was in it.
#
# VERDICT (last-resort gate): the caller must NOT mark a story:done unless the
# verdict is OK/SKIPPED. A dormant or unverifiable daemon halts delivery.
#
# PROOF (ga-vmq1i): VERDICT=OK/SKIPPED collapses two very different situations
# — "we positively confirmed a live daemon came up fresh" and "we never
# actually confirmed anything is running the new code" — into the same green
# light. The caller used to phrase BOTH as "deployed + verified in prod",
# which is a false claim for the second case. PROOF disambiguates:
#   verified       — a live daemon was confirmed running code from after
#                     DEPLOY_EPOCH: either restarted by THIS script and then
#                     confirmed fresh, or (ga-j3j6s) found ALREADY fresh via
#                     some OTHER restart path whose pid-start ALSO clears
#                     DEPLOY_EPOCH — same bar, same confidence, either way.
#                     (gate-fix-2, gate_run=ga-9a45d: an already-fresh match
#                     whose pid-start clears ONLY COMMIT_EPOCH — not also
#                     DEPLOY_EPOCH — is a commit-vs-check-time correlation, not
#                     this same positive confirmation; see already_fresh()'s
#                     AFR_TIER. Reported not_verified, even though the
#                     verdict still skips an unneeded guarded restart.)
#   not_applicable — structurally certain there was nothing live to verify
#                     (no source changed, no rig daemons exist at all, or the
#                     only daemon(s) tied to the change have no live PID to
#                     begin with — e.g. a scheduled job, not a dormant one).
#   asset_served_per_request (ga-y108i) — a stronger, path-proven refinement
#                     of not_applicable: every changed file matched a
#                     rig-declared restart_policy.yaml no_restart_paths glob
#                     (header point 8), so the content is structurally proven
#                     safe rather than merely un-flagged by extension. Callers
#                     must treat it identically to verified/not_applicable
#                     (never as not_verified) — see story-delivery.sh and
#                     quality-gate-dispatcher.sh's own PROOF case arms.
#   not_verified   — everything else: environment prevented checking (not a
#                     git work tree), or changed code could not be confidently
#                     tied to any live daemon by this script's (documented,
#                     single-hop) detection — which is NOT the same as
#                     confidently ruled out. Default when unset — fail closed.
#
# Output: machine-readable key=value lines + a trailing JSON object on STDOUT;
# all human logging goes to STDERR.
#   VERDICT=OK|SKIPPED|VERIFY_FAILED|NEEDS_GUARDED_RESTART|JOB_NOT_INSTALLED
#   AFFECTED=<labels>   RESTARTED=<labels>   FRESH_FAIL=<labels>   GUARDED=<labels>
#   IMPORT_SMOKE_FAIL=<labels>   RESTART_UNSTABLE=<labels>   (ga-n3czl1, header
#     point 23: always present, even empty. Both are SUBSETS of FRESH_FAIL and say
#     WHY a label is there: IMPORT_SMOKE_FAIL = never restarted, its merged code
#     cannot import under its own launchd launch (the running process keeps
#     serving the previous code); RESTART_UNSTABLE = restarted, then did not keep
#     the same pid for RESTART_STABLE_SECS. FRESH_FAIL minus both = the original
#     meaning, restarted but never fresh.)
#   IMPORT_SMOKE_UNKNOWN=<labels>   (ga-n3czl1: always present. Labels that went
#     through a restart WITHOUT an import-smoke verdict — a launch form the helper
#     does not emulate, no interpreter, a timeout, a non-import exception at import
#     time, or a helper that did not run. NOT a pass: "not smoked" is never
#     "smoked", and a consumer that wants to know how much of a restart batch was
#     actually covered reads this.)
#   GUARDED_OWN=<labels>   GUARDED_CLOSURE_ONLY=<labels>   (wa-flysp, header
#     point 16: always present, even empty. A partition of GUARDED — every
#     label in GUARDED is in exactly one of these two, never both, never
#     neither. OWN = this label's own entrypoint file/template is itself in
#     the diff. CLOSURE_ONLY = flagged only via a transitively-changed import/
#     route-hop/JSON-closure member, its own file untouched.)
#   GUARDED_SYMBOL_CONFIRMED=<labels>   GUARDED_SYMBOL_NO_EVIDENCE=<labels>
#     GUARDED_SYMBOL_NOT_COMPUTED=<labels>   (ga-8q1ulq, header point 17: a
#     THIRD, independent split of GUARDED, orthogonal to GUARDED_OWN/
#     GUARDED_CLOSURE_ONLY above — not a subdivision of either bucket. Always
#     present, even empty. All three stay empty when $RUNTIME_DIR/scripts/
#     compute_symbol_reachability.py does not exist.)
#   GUARDED_LOCKED_COSMETIC=<labels>   (ga-j3lh6p, header point 19: always
#     present, even empty. The subset of GUARDED that is BOTH notify_only_locked
#     in restart_policy.yaml (no automation may ever restart it) AND cleanly
#     classified GUARDED_SYMBOL_NO_EVIDENCE. Annotation only — VERDICT and
#     GUARDED never change. A consumer may stop holding a delivery for such a
#     daemon ONLY on positive membership: every still-stale label named here.)
#   LSTART_EPOCHS=<label>=<epoch> ...   (ga-8hfols, header point 24: always
#     present, even empty. The start time (unix epoch, from `ps -o lstart=` of the
#     label's live pid) of every daemon this run was asked about: GUARDED and
#     FRESH_FAIL labels, plus every label DAEMON_BASELINE_OVERRIDES records as
#     'stuck' — and that is positively pinned to $RUNTIME_DIR (see LSTART_UNPINNED).
#     Raw fact only — VERDICT/GUARDED never change. A label with no live
#     pid or an unreadable start time is simply not listed, and an empty line is
#     "nothing could be read", never "everything is fresh".)
#   LSTART_UNPINNED=<labels>   (ga-8hfols gate fix 1, header point 24: always
#     present, even empty, and ALWAYS printed together with LSTART_EPOCHS. The
#     questioned labels whose start time is NO proof because their plist does not
#     positively tie the code to $RUNTIME_DIR: a path under an EXTRA_RUNTIME_ROOT
#     (interpreter, entrypoint, WorkingDirectory, PYTHONPATH), a symlink that leaves
#     the checkout, a `-m` launch outside it, a wrapper whose base directory is not one
#     literal path, a plist that is missing or cannot be read. They get no epoch.
#     A consumer that sees LSTART_EPOCHS without this line must take NO process proof:
#     a missing line is "não sei which clone", not "all pinned" — and that holds for the
#     consumer's locked-cosmetic excuse too, with or without LSTART_EPOCHS beside it.
#     Not modelled (classified pinned): a wrapper that `source`s a file reassigning its
#     base variable, or that `cd`s / exports PYTHONPATH into another clone from inside
#     the script, an inline `bash -c` launch, an editable install in the interpreter's
#     venv, a third clone nobody listed in EXTRA_RUNTIME_ROOTS.)
#   RIG_DETECTOR_USED=0|1   AFFECTED_RIG_DETECTOR=<labels>
#     GUARDED_RIG_DETECTOR=<labels>   (ga-abofl6, header point 20: always
#     present. RIG_DETECTOR_USED is rig-level — 1 only when $RUNTIME_DIR/
#     scripts/detect_stale_daemons.py exists AND this run's --mode own --json
#     call succeeded; 0 covers both "absent" and "present but failed", so a
#     consumer must check it before treating an empty AFFECTED_RIG_DETECTOR as
#     "the rig confirmed everything fresh" rather than "never asked". The
#     other two are label-level: unlike GUARDED_OWN/CLOSURE_ONLY (a partition
#     of GUARDED) or GUARDED_SYMBOL_* (an annotation that never changes
#     membership), these mark labels whose AFFECTED/GUARDED membership itself
#     was DECIDED by the rig detector — this layer suppresses false positives,
#     it does not just describe them.)
#   AFFECTED_TEMPLATE_BY_NAME=<labels>   (ga-0bw1ic, header point 22: always
#     present, even empty. The subset of AFFECTED that Step 3 flagged ONLY
#     through a changed template matched by file name, because the folder/file
#     the daemon loads it from could not be proven. A label flagged at Step 3
#     for a template and NOT listed here was matched by path on at least one of
#     its entries: the very file it loads changed. Later stages (narrowing
#     window, downgrades) decide independently, so a listed label can stay in
#     AFFECTED for another reason; the list only over-reports, never hides.)
#   OWN_TEMPLATE_BY_NAME=<labels>   (ga-0bw1ic, header point 22, gate FAIL 2:
#     always present, even empty. The subset of GUARDED_OWN whose OWN-FILE-CHANGED
#     class rests ONLY on a changed template matched by file name — no
#     entrypoint .py of the label is in the diff and no template matched by
#     path — because the folder/file the daemon loads could not be proven. It is
#     independent of AFFECTED_TEMPLATE_BY_NAME: a label flagged through an import
#     is never in that one, yet can be here. A label in GUARDED_OWN and NOT listed
#     here either has its own entrypoint .py or a template matched by path in the
#     diff, or is a FORCE_RESTART_LABELS entry (OWN by construction: own_hit is
#     never evaluated for it, so this field has nothing to say about it). The
#     class is kept (never moved to CLOSURE_ONLY on a guess); this field and the
#     REASON qualifier say it is one.)
#   WOULD_RESTART=<labels>   (ga-omfwe: DRY_RUN=1 only — labels that would be
#     restarted for real; RESTARTED is always empty under DRY_RUN=1, so the
#     two never collapse into the same string)
#   PARSE_ERROR_LOADED=<labels>   PARSE_ERROR_UNLOADED=<labels>   (ga-tdzsh:
#     always present, even empty — launchd-loaded vs. not, for any plist
#     that failed to parse; see header point 10. Informational only, never
#     feeds VERDICT.)
#   UNRESOLVED_ENTRYPOINTS=<labels>   (ga-lksmar, header point 25: always
#     present, even empty. Labels whose launch named a `python -m <module>` (in
#     the plist or in the wrapper .sh it runs) that matches no file under
#     $RUNTIME_DIR, or that ended with no entrypoint at all — and that have a LIVE
#     process (a scheduled job between runs loads current code at its next start, so
#     nothing about it can be stale). For these, not being in AFFECTED means "could
#     not (fully) check", never "checked clean". Annotation only —
#     VERDICT and every other list are unchanged by it. The same labels get a
#     "NÃO RESOLVIDO" line on stderr.)
#   REASON=<text>   PROOF=verified|not_applicable|asset_served_per_request|not_verified
# Exit 0 when VERDICT is OK/SKIPPED (or DRY_RUN=1); non-zero otherwise.
#
# Inputs (env):
#   RUNTIME_DIR       deployed git work tree (e.g. /Users/athos/gt/whatsapp_automation)
#                     (ga-ylr2m) if $RUNTIME_DIR/daemons/restart_policy.yaml
#                     exists, it is consulted directly — see header point 6
#                     (and point 8/ga-y108i for its no_restart_paths key).
#   PRE_DEPLOY_SHA    HEAD before deploy
#   POST_DEPLOY_SHA   HEAD after deploy
#   DEPLOY_EPOCH      unix epoch captured immediately before deploy
#   SENSITIVE_DAEMONS space/newline-separated launchd-label substrings (hot-path)
#   EXTRA_RUNTIME_ROOTS (ga-00ptz) space/newline-separated absolute paths of
#                     OTHER independently-deployed clones of this same rig's
#                     repo (e.g. painel-prod, a hand-synced second checkout of
#                     whatsapp_automation kept fresh by its own deploy-sync
#                     job, not by this pipeline's git-pull). A plist entrypoint
#                     under one of these is resolved to the relpath it shares
#                     with RUNTIME_DIR — see resolve_relpath() — so a daemon
#                     running from a second clone of the SAME source is still
#                     discovered. Never invents an entrypoint: the relpath must
#                     also actually exist under RUNTIME_DIR. Empty = none
#                     (identical to pre-ga-00ptz behavior).
#   DRY_RUN           1 = report only, no kickstart/verify (default 0)
#   DRAIN_CMD_<label> optional graceful-drain command for a sensitive daemon
#                     (<label> sanitized: non-alnum → _)
#   DAEMON_BASELINE_OVERRIDES (ga-0fawwr) optional per-daemon baseline
#                     narrowing — one "<label> <sha>" pair per line. See the
#                     big comment at its point of use (end of Step 3, just
#                     before Step 4) for the full rationale. Empty (default)
#                     = identical behavior to before this fix.
# Test seams:
#   LAUNCH_AGENTS_DIR (default $HOME/Library/LaunchAgents)
#   LAUNCHCTL_BIN     (default launchctl)
#   PS_BIN            (default ps)
#   VERIFY_TIMEOUT    seconds to wait for a fresh process (default 20)
#   VERIFY_INTERVAL   poll interval seconds (default 1)
#   DAEMON_SMOKE_SCRIPT   (ga-n3czl1, header point 23) path of
#                     daemon-import-smoke.py (default: next to this file)
#   DAEMON_SMOKE_TIMEOUT  seconds one import smoke may run (default 45)
#   RESTART_STABLE_SECS   seconds a restarted daemon must keep running the
#                     same pid, checked at half and full (default 60; 0 = off)
#   SYMBOL_REACHABILITY_TOTAL_TIMEOUT   seconds for the ONE batched
#                     compute_symbol_reachability.py --batch call covering
#                     every GUARDED label this run (default 30; ga-8q1ulq,
#                     header point 17, batched by point 18/ga-4oh2r6 — there
#                     used to be a SYMBOL_REACHABILITY_TIMEOUT per-daemon
#                     bound too, removed with the per-label subprocess loop
#                     it governed) — tripping it degrades whichever labels
#                     hadn't finished yet to NÃO CALCULADO.
#   RIG_STALE_DETECTOR_TIMEOUT   seconds for the ONE $RUNTIME_DIR/scripts/
#                     detect_stale_daemons.py --mode own --json call (default
#                     30; ga-abofl6, header point 20) — tripping it, or the
#                     script failing/being absent, leaves RIG_DETECTOR_USED=0
#                     and every entrypoint falls through to today's exact
#                     deploy_deps.json/ad-hoc behavior (fail-soft).

set -uo pipefail

RUNTIME_DIR="${RUNTIME_DIR:-}"
PRE_DEPLOY_SHA="${PRE_DEPLOY_SHA:-}"
POST_DEPLOY_SHA="${POST_DEPLOY_SHA:-}"
DAEMON_BASELINE_OVERRIDES="${DAEMON_BASELINE_OVERRIDES:-}"
# ga-agracx: OPTIONAL attribution-narrowing inputs, distinct from PRE/POST_
# DEPLOY_SHA above. PRE/POST_DEPLOY_SHA is the WIDE runtime-checkout window
# (correct for "is ANY daemon/job stale on this rig") — when the runtime
# fell behind (a previous deploy failed/skipped), that window can span
# SEVERAL beads' merges at once, so Step 1b's plist-installation check below
# used to attribute a gap to whichever bead's deploy happened to close the
# window, not the one that actually introduced it (same root class ga-3bdttu
# fixed for story-delivery.sh's own blame decision, one caller up the stack —
# see tests/story-delivery-daemon-refresh-attribution.test.sh). When a caller
# passes BOTH of these (its own merge's pre-image and the merge commit
# itself — quality-gate-dispatcher.sh already computes both as MERGE_PRE_
# MAIN_SHA/MERGE_SHA before this call), Step 1b narrows JUST the blocking
# JOB_NOT_INSTALLED verdict to gaps that range actually introduced, without
# ever suppressing the underlying alert (see SJ_UNATTRIBUTED_REASON below).
# Left empty by any caller that doesn't pass them (e.g. story-delivery.sh's
# own call) — falls back to today's exact behavior, zero regression.
BEAD_MERGE_PRE_SHA="${BEAD_MERGE_PRE_SHA:-}"
BEAD_MERGE_SHA="${BEAD_MERGE_SHA:-}"
DEPLOY_EPOCH="${DEPLOY_EPOCH:-0}"
SENSITIVE_DAEMONS="${SENSITIVE_DAEMONS:-}"
EXTRA_RUNTIME_ROOTS="${EXTRA_RUNTIME_ROOTS:-}"
# ga-fzfqsu: launchd labels the caller wants ALWAYS restarted+verified
# regardless of whether Step 2/3 below can discover or entrypoint-match them
# (delivery-runbooks.toml's daemon_restarts — a static, unconditional list;
# see the Step 3 boundary below for how this merges into AFFECTED). Space-
# separated. Empty (the default) changes nothing about existing behavior.
FORCE_RESTART_LABELS="${FORCE_RESTART_LABELS:-}"
DRY_RUN="${DRY_RUN:-0}"
LAUNCH_AGENTS_DIR="${LAUNCH_AGENTS_DIR:-$HOME/Library/LaunchAgents}"
LAUNCHCTL_BIN="${LAUNCHCTL_BIN:-launchctl}"
PS_BIN="${PS_BIN:-ps}"
# ga-8q1ulq (header point 17), batched by point 18/ga-4oh2r6: bounds the cost
# of the ONE symbol-reachability --batch call covering every GUARDED label
# this run — a rig-side git-show+AST-heavy computation, not a cheap check.
# Tripping it degrades whichever label(s) hadn't finished yet to NÃO
# CALCULADO, never blocks the halt past it. There used to be a second,
# per-daemon SYMBOL_REACHABILITY_TIMEOUT bound here too; it governed the
# per-label subprocess loop point 18 replaced, and has no meaning against a
# single batched call, so it's gone — only the total budget remains.
SYMBOL_REACHABILITY_TOTAL_TIMEOUT="${SYMBOL_REACHABILITY_TOTAL_TIMEOUT:-30}"
# ga-abofl6 (header point 20): bounds the ONE detect_stale_daemons.py --json
# call below. Same "trip it, degrade to today's exact fallback" shape as
# SYMBOL_REACHABILITY_TOTAL_TIMEOUT above, never blocks the halt past it.
RIG_STALE_DETECTOR_TIMEOUT="${RIG_STALE_DETECTOR_TIMEOUT:-30}"
VERIFY_TIMEOUT="${VERIFY_TIMEOUT:-20}"
VERIFY_INTERVAL="${VERIFY_INTERVAL:-1}"

log() { echo "[daemon-refresh] $*" >&2; }

# ga-n3czl1 (header point 23). A typo here must not silently turn a check off:
# a value that is not a number falls back to the default and says so.
DAEMON_SMOKE_SCRIPT="${DAEMON_SMOKE_SCRIPT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/daemon-import-smoke.py}"
DAEMON_SMOKE_TIMEOUT="${DAEMON_SMOKE_TIMEOUT:-45}"
RESTART_STABLE_SECS="${RESTART_STABLE_SECS:-60}"
case "$DAEMON_SMOKE_TIMEOUT" in
  ''|*[!0-9.]*|.|*.*.*) log "WARN: DAEMON_SMOKE_TIMEOUT='$DAEMON_SMOKE_TIMEOUT' is not a number — using 45."; DAEMON_SMOKE_TIMEOUT=45 ;;
esac
case "$RESTART_STABLE_SECS" in
  ''|*[!0-9]*) log "WARN: RESTART_STABLE_SECS='$RESTART_STABLE_SECS' is not a non-negative integer — using 60."; RESTART_STABLE_SECS=60 ;;
esac

# ── restart_policy.yaml consultation (ga-ylr2m) ───────────────────────────────
# See header point 6. Parsed once, up front, into space-separated .py-basename
# lists (POLICY_AUTO / POLICY_DEPLOY_RESTART / POLICY_NOTIFY_ONLY_LOCKED) plus
# a "daemon.py=script/relpath" pair list (POLICY_GUARDS) plus a space-separated
# glob-pattern list (POLICY_NO_RESTART_PATHS — ga-y108i, header point 8).
# Three distinct states,
# kept distinct on purpose (self-audit finding — "not found" and "found but
# unreadable" must NOT collapse to the same value just because both end up with
# empty POLICY_* lists):
#   no file at all       → RESTART_POLICY_YAML doesn't exist. This rig genuinely
#                           has no stricter registry; defer entirely to
#                           SENSITIVE_DAEMONS, IDENTICAL to pre-ga-ylr2m behavior.
#   file exists, parses  → POLICY_PARSE_OK=1. Empty lists here are a REAL "this
#                           policy clears nothing", handled correctly by
#                           policy_says_sensitive()'s normal per-entrypoint logic.
#   file exists, does
#   NOT parse (rare —
#   e.g. a future edit
#   breaks this subset
#   parser's assumptions) → POLICY_PARSE_OK stays unset even though the file is
#                           present. We cannot prove this rig has nothing extra
#                           to be careful about — the third state — so
#                           policy_says_sensitive()/guard_allows_restart() below
#                           treat this as "everything on this rig is sensitive
#                           and every restart is refused" until the file parses
#                           again. This can only ADD caution vs. the no-file
#                           case, never silently fall back to it.
RESTART_POLICY_YAML="$RUNTIME_DIR/daemons/restart_policy.yaml"
POLICY_AUTO=""; POLICY_DEPLOY_RESTART=""; POLICY_NOTIFY_ONLY_LOCKED=""; POLICY_GUARDS=""; POLICY_NO_RESTART_PATHS=""; POLICY_PARSE_OK=""
# ga-gjum0y: scheduled-job labels a rig owner has deliberately decided NOT to
# install/load (recorded decision, not a gap) — see Step 1b below, at its
# point of use, for the full incident this closes.
POLICY_SCHEDULED_JOB_OPT_OUT=""
if [ -f "$RESTART_POLICY_YAML" ]; then
  eval "$(python3 - "$RESTART_POLICY_YAML" <<'PY' 2>/dev/null
import re, shlex, sys

def scalar(v):
    v = v.strip()
    if v[:1] in "'\"" and v[-1:] == v[:1]:
        return v[1:-1]
    low = v.lower()
    if low in ("true", "false"):
        return low == "true"
    if low in ("null", "~", ""):
        return None
    if low == "{}":
        return {}
    if re.fullmatch(r"-?\d+", v):
        return int(v)
    return v

def load_policy(path):
    # Subset-YAML reader mirroring whatsapp_automation/scripts/
    # lint_restart_policy.py's load_policy(): top-level 'k: v', '- item'
    # lists, indented 'k: v' nested dicts; full-line and trailing ' #'
    # comments stripped. Keep the two in sync if that file's supported
    # subset ever changes — this is a deliberate, documented duplication of
    # a small (~30-line) already-reviewed parser, not a second design.
    out = {}
    cur_key = None
    cur_kind = None  # 'list' | 'dict'
    for raw in open(path, encoding="utf-8"):
        line = raw.split(" #", 1)[0].rstrip() if " #" in raw else raw.rstrip()
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        indented = line[0] in " \t"
        s = line.strip()
        if not indented:
            key, _, val = s.partition(":")
            key = key.strip()
            if val.strip() == "":
                out[key], cur_key, cur_kind = None, key, None
            else:
                out[key], cur_key, cur_kind = scalar(val), None, None
        elif s.startswith("- "):
            if cur_kind != "list":
                out[cur_key], cur_kind = [], "list"
            out[cur_key].append(scalar(s[2:]))
        else:
            if cur_kind != "dict":
                out[cur_key], cur_kind = {}, "dict"
            k, _, v = s.partition(":")
            out[cur_key][k.strip()] = scalar(v)
    return out

try:
    policy = load_policy(sys.argv[1])
except Exception:
    policy = None   # distinct from "parsed to an empty dict" — see bash comment above

def strlist(key):
    return " ".join(str(x) for x in (policy.get(key) or []) if isinstance(x, str))

# Only emit POLICY_* (including the OK marker) on a SUCCESSFUL parse. On
# failure this prints nothing at all, so the eval below is a no-op and every
# POLICY_* var (POLICY_PARSE_OK included) keeps its pre-set empty default —
# the signal bash checks for the unparseable third state.
if policy is not None:
    print("POLICY_AUTO=" + shlex.quote(strlist("auto")))
    print("POLICY_DEPLOY_RESTART=" + shlex.quote(strlist("deploy_restart")))
    print("POLICY_NOTIFY_ONLY_LOCKED=" + shlex.quote(strlist("notify_only_locked")))
    print("POLICY_NO_RESTART_PATHS=" + shlex.quote(strlist("no_restart_paths")))
    print("POLICY_SCHEDULED_JOB_OPT_OUT=" + shlex.quote(strlist("scheduled_job_opt_out")))
    guards = policy.get("restart_guard_scripts") or {}
    if isinstance(guards, dict):
        pairs = " ".join(f"{d}={s}" for d, s in guards.items()
                          if isinstance(d, str) and isinstance(s, str))
        print("POLICY_GUARDS=" + shlex.quote(pairs))
    print("POLICY_PARSE_OK=1")
PY
)" 2>/dev/null || true
  if [ -z "$POLICY_PARSE_OK" ]; then
    log "WARN: $RESTART_POLICY_YAML exists but could not be parsed — cannot verify its content, so every daemon on this rig is treated as policy-sensitive and every guarded restart is refused until it parses again (fail closed, not silently ignored)."
  fi
fi

# helper: epoch of a pid's start time (parses `ps -o lstart=`)
pid_start_epoch() {  # pid_start_epoch <pid>
  local pid="$1" ls
  [ -n "$pid" ] || return 1
  ls="$($PS_BIN -o lstart= -p "$pid" 2>/dev/null)"
  ls="${ls%"${ls##*[![:space:]]}"}"   # rtrim trailing whitespace ps pads with
  [ -n "$ls" ] || return 1
  date -j -f "%a %b %e %T %Y" "$ls" +%s 2>/dev/null
}

# helper: current PID for a launchd label
daemon_pid() {  # daemon_pid <label>
  $LAUNCHCTL_BIN list "$1" 2>/dev/null \
    | awk -F'=' '/"PID"/ {gsub(/[^0-9]/,"",$2); print $2; exit}'
}

# lstart_pin_classify (ga-8hfols, gate fix 1): for each label named, one line
# "<label><TAB>pinned|unpinned<TAB><why>". "pinned" = the plist POSITIVELY ties the
# daemon's code to $RUNTIME_DIR — the one checkout whose HEAD reflog the consumer
# reads. A start time only proves "this process runs the code that was at HEAD at
# epoch E" for such a daemon; for one that runs another clone (EXTRA_RUNTIME_ROOTS —
# painel-prod, hand-synced minutes behind) the same number proves nothing about that
# code, and a launch whose clone cannot be told is "não sei", never "the runtime
# checkout". What follows fails toward unpinned (the cases it does NOT catch are listed after it):
#   - the plist is missing/unparseable, or ties nothing to the checkout at all;
#   - an entrypoint, the interpreter, the WorkingDirectory or a PYTHONPATH entry
#     lives in an EXTRA_RUNTIME_ROOT, or an entrypoint under the checkout is a
#     symlink that leaves it (judged by realpath, not by the spelling);
#   - a `-m` launch whose WorkingDirectory is not the checkout (the module comes
#     from cwd/sys.path, not from a path anyone can see);
#   - a wrapper script under the checkout that execs "$VAR/....py" where VAR is not
#     assigned EXACTLY ONCE, to a literal absolute path (other $VARs and $HOME may
#     appear inside it): unassigned, computed ($(...), dirname), ${X:-default}
#     (overridable), assigned twice, or touched by eval/read/for/printf -v.
# Not modelled (documented limit) — each of these is classified PINNED although the
# daemon may run other code: a wrapper that `source`s a file which reassigns the
# variable, a wrapper under the checkout that `cd`s into another clone and runs a
# relative .py or exports PYTHONPATH to another clone from inside the script, an
# inline `bash -c` launch whose WorkingDirectory is the checkout (the script body is
# not read), an editable install in the interpreter's venv, a third clone nobody
# listed in EXTRA_RUNTIME_ROOTS. Measured on the 284 real WA/urblink/gastown plists
# (gate review 2, 11/10): 0 instances; painel-visibilidade is correctly unpinned.
# The consumer also assumes the checkout only moves FORWARD: a reset or checkout to
# an older commit after a daemon started would leave lazily imported code older than
# the HEAD the reflog names. One python3 call for all labels (no per-label fork).
lstart_pin_classify() {  # lstart_pin_classify <label>...
  python3 - "${RUNTIME_DIR:-}" "${EXTRA_RUNTIME_ROOTS:-}" "$LAUNCH_AGENTS_DIR" "$@" <<'PY' 2>/dev/null
import sys, os, re, plistlib, pwd

runtime, extras_s, agents_dir = sys.argv[1], sys.argv[2], sys.argv[3]
labels = sys.argv[4:]
extras = [e for e in extras_s.split() if e]
NEVER = object()   # stmt_assign: the name is never assigned (a different answer from "cannot tell")


def real(p):
    return os.path.realpath(p)


def inside(p, root):
    rp, rr = real(p), real(root).rstrip('/')
    return rp == rr or rp.startswith(rr + '/')


def cls(p):
    """'extra' / 'rt' / 'other' by where the path REALLY lives (symlinks followed)."""
    for e in extras:
        if inside(p, e):
            return 'extra'
    if inside(p, runtime):
        return 'rt'
    return 'other'


def lit_inside(p, root):
    n, r = os.path.normpath(p), os.path.normpath(root).rstrip('/')
    return n == r or n.startswith(r + '/')


def literal_under_a_checkout(p):
    return lit_inside(p, runtime) or any(lit_inside(p, e) for e in extras)


def stmt_assign(text, name):
    """The right-hand side of the ONE statement-level assignment of <name>; NEVER when it
    is not assigned at all; None for anything a literal read cannot vouch for (assigned
    more than once, inline `NAME=x cmd`, ${NAME:=...}, read/for/printf -v, eval)."""
    body = '\n'.join(l for l in text.split('\n') if not l.lstrip().startswith('#'))
    if re.search(r'(^|[^\w])eval\s', body):
        return None
    n = re.escape(name)
    hits = re.findall(r'(?<![\w$])' + n + r'\+?=', body)
    hits += re.findall(r'\$\{' + n + r':?=', body)
    hits += re.findall(r'\b(?:for|select)\s+' + n + r'\s+in\b', body)
    hits += re.findall(r'\bread\b[^\n;|&]*\b' + n + r'\b', body)
    hits += re.findall(r'\bprintf\s+-v\s+' + n + r'\b', body)
    hits += re.findall(r'\bgetopts\s+\S+\s+' + n + r'\b', body)
    hits += re.findall(r'\bunset\s+[^\n;]*\b' + n + r'\b', body)
    if not hits:
        return NEVER
    if len(hits) != 1:
        return None
    m = re.findall(r'^[ \t]*(?:export[ \t]+|readonly[ \t]+)?' + n + r'=(.*)$', body, re.M)
    return m[0] if len(m) == 1 else None


def literal_value(rhs):
    """RHS -> [('lit', text) | ('var', name)], or None unless it is a plain quoted or bare
    string (command substitution, backticks, ${x:-default}, tilde, escapes -> None)."""
    rhs = rhs.strip()
    m = re.match(r'^"([^"\\`]*)"\s*(#.*)?$', rhs)
    if m:
        body = m.group(1)
    else:
        m = re.match(r"^'([^']*)'\s*(#.*)?$", rhs)
        if m:
            return [('lit', m.group(1))]
        m = re.match(r'^([^\s;&|<>()`"\'\\~$]+)\s*(#.*)?$', rhs)
        if not m:
            return None
        body = m.group(1)
    if '$(' in body:
        return None
    parts, pos = [], 0
    for r in re.finditer(r'\$\{([A-Za-z_]\w*)\}|\$([A-Za-z_]\w*)|\$', body):
        if r.group(1) is None and r.group(2) is None:
            return None
        if r.start() > pos:
            parts.append(('lit', body[pos:r.start()]))
        parts.append(('var', r.group(1) or r.group(2)))
        pos = r.end()
    if pos < len(body):
        parts.append(('lit', body[pos:]))
    if any('${' in t for k, t in parts if k == 'lit'):
        return None
    return parts


def eval_var(text, name, known, depth=0, seen=()):
    """The literal absolute path <name> holds in the script, or None (= cannot tell)."""
    if depth > 6 or name in seen:
        return None
    rhs = stmt_assign(text, name)
    if rhs is NEVER:
        return known.get(name)   # never assigned: only what launchd itself defines is known
    if rhs is None:
        return None
    parts = literal_value(rhs)
    if parts is None:
        return None
    out = ''
    for k, t in parts:
        if k == 'lit':
            out += t
        else:
            v = eval_var(text, t, known, depth + 1, seen + (name,))
            if v is None:
                return None
            out += v
    return out if out.startswith('/') else None


def classify(label):
    try:
        with open(os.path.join(agents_dir, label + '.plist'), 'rb') as fh:
            d = plistlib.load(fh)
    except Exception:
        return False, 'plist missing or unparseable'
    if not runtime:
        return False, 'no runtime checkout configured'
    args = [a for a in (d.get('ProgramArguments') or []) if isinstance(a, str)]
    env = d.get('EnvironmentVariables')
    env = env if isinstance(env, dict) else {}
    wd = d.get('WorkingDirectory') or ''
    wd = wd if isinstance(wd, str) else ''
    bad, ok = [], 0
    known = {}   # HOME is the one variable launchd itself defines for a user agent
    if isinstance(env.get('HOME'), str) and env['HOME'].startswith('/'):
        known['HOME'] = env['HOME']
    elif 'HOME' not in env:
        try:
            pw = pwd.getpwuid(os.getuid())
            if d.get('UserName') in (None, '', pw.pw_name):
                known['HOME'] = pw.pw_dir
        except Exception:
            pass
    if args and cls(args[0]) == 'extra':
        bad.append('the interpreter lives in another checkout')
    wdc = cls(wd) if wd else None
    if wdc == 'extra':
        bad.append('WorkingDirectory is another checkout')
    pp = env.get('PYTHONPATH')
    if isinstance(pp, str) and any(c and cls(c) == 'extra' for c in pp.split(':')):
        bad.append('PYTHONPATH names another checkout')
    wrappers = []
    for a in args:
        if not a.endswith(('.py', '.sh')):
            continue
        if os.path.isabs(a):
            p = a
        elif '$' in a:   # launchd never expands it: no checkout can be read from it
            rel = re.sub(r'^.*\$\{?[A-Za-z_][A-Za-z0-9_]*\}?/', '', a)
            if rel != a and os.path.isfile(os.path.join(runtime, rel)):
                bad.append('%s: a variable path in a plist cannot be tied to a checkout' % a)
            continue
        elif wd:
            p = os.path.join(wd, a)
        else:
            if os.path.isfile(os.path.join(runtime, a)):
                bad.append('%s: relative path with no WorkingDirectory' % a)
            continue
        c = cls(p)
        if c == 'rt':
            if literal_under_a_checkout(p) and not lit_inside(p, runtime):
                bad.append('%s: reaches the runtime checkout only through a symlink' % a)
            else:
                ok += 1
                if a.endswith('.sh'):
                    wrappers.append(real(p))
        elif c == 'extra':
            bad.append('%s: lives in another checkout' % a)
        elif literal_under_a_checkout(p):
            bad.append('%s: a symlink that leaves the checkout' % a)
        # 'other' and not under any checkout by name: not rig code (discovery ignores it too)
    for w in wrappers:
        try:
            with open(w, 'r', errors='replace') as fh:
                text = fh.read()
        except Exception:
            bad.append('%s: wrapper unreadable' % w)
            continue
        for tok in sorted(set(re.findall(r'[^"\s]+\.py', text))):
            m = re.match(r'^.*\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?/(.*)$', tok)
            if m:
                base = eval_var(text, m.group(1), known)
                in_checkout = os.path.isfile(os.path.join(runtime, m.group(2)))
                if base is None:
                    if in_checkout:
                        bad.append('%s: base directory $%s is not one literal absolute path' % (tok, m.group(1)))
                    continue
                full = os.path.join(base, m.group(2))
            elif os.path.isabs(tok):
                full, in_checkout = tok, False
            else:
                continue
            c = cls(full)
            if c == 'rt':
                if literal_under_a_checkout(full) and not lit_inside(full, runtime):
                    bad.append('%s: reaches the runtime checkout only through a symlink' % tok)
                else:
                    ok += 1
            elif c == 'extra' or literal_under_a_checkout(full):
                bad.append('%s: lives in another checkout' % tok)
            elif in_checkout:
                bad.append('%s: resolves outside the checkout although the checkout has that file' % tok)
    if '-m' in args:   # the module comes from cwd/sys.path
        if wdc == 'rt':
            ok += 1
        else:
            bad.append('a -m module launch whose WorkingDirectory is not the checkout')
    if not bad and ok == 0:
        if wdc == 'rt':
            ok += 1
        else:
            bad.append('nothing ties this launch to the checkout')
    return (not bad), '; '.join(bad)


for l in labels:
    try:
        good, why = classify(l)
    except Exception as ex:
        good, why = False, 'classifier error: %s' % ex
    print('%s\t%s\t%s' % (l, 'pinned' if good else 'unpinned', why))
PY
}

# lstart_epochs_line (ga-8hfols, header point 24): sets LSTART_EPOCHS_OUT to
# "<label>=<epoch> ..." for every daemon whose baseline is in question AND that is
# positively pinned to $RUNTIME_DIR, and LSTART_UNPINNED_OUT to the questioned labels
# that are not (lstart_pin_classify). Reads only — no restart, no state. Three states:
# a number (pinned, readable), "unpinned" (a start time says nothing about the checkout
# the consumer reads), or neither list (pinned but the OS cannot answer — never a
# guessed 0 that a consumer could mistake for "started long ago" or "fresh"). An
# unpinned label gets no epoch at all, so no consumer can use one by mistake.
lstart_epochs_line() {
  local qlabels="" seen=" " l pid ep pins=" " kind why cls_out unp_why=""
  LSTART_EPOCHS_OUT=""
  LSTART_UNPINNED_OUT=""
  for l in ${GUARDED:-} ${FRESH_FAIL:-} $(printf '%s\n' "${DAEMON_BASELINE_OVERRIDES:-}" | awk '$3=="stuck"{print $1}'); do
    case "$seen" in *" $l "*) continue ;; esac
    seen="${seen}${l} "
    qlabels="${qlabels}${l} "
  done
  [ -n "$qlabels" ] || return 0
  # a classifier that cannot run leaves pins empty: every label is then unpinned
  cls_out="$(lstart_pin_classify $qlabels)" || cls_out=""
  while IFS=$'\t' read -r l kind why; do
    [ "$kind" = "pinned" ] && pins="${pins}${l} "
    [ "$kind" = "unpinned" ] && unp_why="${unp_why}${l}${why:+ ($why)}; "
  done <<< "$cls_out"
  for l in $qlabels; do
    case "$pins" in
      *" $l "*) ;;
      *) LSTART_UNPINNED_OUT="${LSTART_UNPINNED_OUT}${LSTART_UNPINNED_OUT:+ }${l}"; continue ;;
    esac
    pid="$(daemon_pid "$l")"
    [ -n "$pid" ] || continue
    ep="$(pid_start_epoch "$pid")" || continue
    case "$ep" in ''|*[!0-9]*) continue ;; esac
    LSTART_EPOCHS_OUT="${LSTART_EPOCHS_OUT}${LSTART_EPOCHS_OUT:+ }${l}=${ep}"
  done
  if [ -n "$LSTART_UNPINNED_OUT" ]; then
    log "start time is not proof for [$LSTART_UNPINNED_OUT]: not positively pinned to the runtime checkout $RUNTIME_DIR (LSTART_UNPINNED): ${unp_why%; }"
  fi
}

# ── emit result + exit ────────────────────────────────────────────────────────
emit() {  # emit <verdict> <reason> [<proof>]  (proof defaults to not_verified — fail closed)
  local verdict="$1" reason="$2" proof="${3:-not_verified}" tbn="" tbn_l otbn="" otbn_l
  # ga-0bw1ic (header point 22): AFFECTED_TEMPLATE_BY_NAME is reported as a
  # subset of the AFFECTED this run FINAL decided — a later downgrade (cosmetic,
  # narrowing window) takes a label out of AFFECTED, and it must leave here too.
  for tbn_l in ${AFFECTED_TEMPLATE_BY_NAME:-}; do
    case " ${AFFECTED:-} " in *" $tbn_l "*) tbn="$tbn $tbn_l" ;; esac
  done
  tbn="${tbn# }"
  # Same for OWN_TEMPLATE_BY_NAME, against the GUARDED_OWN this run FINAL
  # decided: the class is only shown to the operator for a guarded label.
  for otbn_l in ${OWN_TEMPLATE_BY_NAME:-}; do
    case " ${GUARDED_OWN:-} " in *" $otbn_l "*) otbn="$otbn $otbn_l" ;; esac
  done
  otbn="${otbn# }"
  # gate ga-ax0t9: Step 1b USED TO call emit directly, and emit exits (see the
  # bottom of this function). That foreclosed Step 2 entirely: a deploy that both
  # shipped an uninstalled scheduled-job plist AND changed a SENSITIVE daemon
  # running stale code reported ONLY the plist, with GUARDED empty — which reads
  # exactly like "there was no other problem". Proven by the reviewer against this
  # very SHA: combining fixtures T4 + T37 in one deploy produced
  # VERDICT=JOB_NOT_INSTALLED, GUARDED= (empty), and the mock launchctl kicks.log
  # was never even created — the staleness check had not run at all.
  #
  # Now Step 1b only RECORDS its finding and lets Step 2 run. Whichever emit
  # finally fires carries both: the verdict stays JOB_NOT_INSTALLED (an
  # uninstalled job is at least as actionable as anything Step 2 finds, and
  # consumers already branch on it), while AFFECTED/GUARDED/RESTARTED — filled in
  # by Step 2 by the time we get here — stop being silently empty. The two are
  # not alternatives; they can both be true, and the report has to say so.
  if [ -n "${SJ_PENDING_REASON:-}" ] && [ "$verdict" != "JOB_NOT_INSTALLED" ]; then
    reason="$SJ_PENDING_REASON — AND ALSO ($verdict): $reason"
    verdict="JOB_NOT_INSTALLED"
    # O proof tem de vir junto. Step 1b nunca verificou o job (ele nem esta
    # instalado pra rodar), entao herdar o proof do Step 2 — que pode ser
    # "not_applicable" — afirmaria algo que ninguem checou. Fail closed, igual
    # ao default do proprio emit.
    proof="not_verified"
  fi
  echo "VERDICT=$verdict"
  # ga-0fawwr: every label THIS run's discovery actually examined (empty on
  # every early-precondition emit above, before discovery ever ran — nothing
  # to report). Lets the caller (story-delivery.sh) advance a per-daemon
  # baseline marker for whichever labels are NOT in GUARDED/FRESH_FAIL below,
  # independently of every other daemon on the same rig — see
  # DAEMON_BASELINE_OVERRIDES above for the full mechanism this feeds.
  echo "ALL_LABELS=${DAEMON_LABELS:-}"
  echo "AFFECTED=${AFFECTED:-}"
  # wa-xokje: always present (even empty), same convention as
  # PARSE_ERROR_LOADED/UNLOADED below — a caller can check it unconditionally
  # without reparsing log text.
  echo "AFFECTED_NOT_RUNNING=${AFFECTED_NOT_RUNNING:-}"
  echo "RESTARTED=${RESTARTED:-}"
  echo "FRESH_FAIL=${FRESH_FAIL:-}"
  # ga-n3czl1 (header point 23): always present, even empty. IMPORT_SMOKE_FAIL and
  # RESTART_UNSTABLE are subsets of FRESH_FAIL saying WHY a label is in it;
  # IMPORT_SMOKE_UNKNOWN is the labels restarted with no smoke verdict.
  echo "IMPORT_SMOKE_FAIL=${SMOKE_FAIL:-}"
  echo "IMPORT_SMOKE_UNKNOWN=${SMOKE_UNKNOWN:-}"
  echo "RESTART_UNSTABLE=${RESTART_UNSTABLE:-}"
  echo "GUARDED=${GUARDED:-}"
  # wa-flysp (header point 16): always present, even empty — same convention
  # as AFFECTED_NOT_RUNNING/PARSE_ERROR_LOADED above. A partition of GUARDED:
  # every label in GUARDED is in exactly one of these two, never both.
  echo "GUARDED_OWN=${GUARDED_OWN:-}"
  echo "GUARDED_CLOSURE_ONLY=${GUARDED_CLOSURE_ONLY:-}"
  # ga-8q1ulq (header point 17): a THIRD, independent split of GUARDED —
  # always present, even empty, same convention as GUARDED_OWN/
  # GUARDED_CLOSURE_ONLY above. All three stay empty when the rig has no
  # compute_symbol_reachability.py.
  echo "GUARDED_SYMBOL_CONFIRMED=${GUARDED_SYMBOL_CONFIRMED:-}"
  echo "GUARDED_SYMBOL_NO_EVIDENCE=${GUARDED_SYMBOL_NO_EVIDENCE:-}"
  echo "GUARDED_SYMBOL_NOT_COMPUTED=${GUARDED_SYMBOL_NOT_COMPUTED:-}"
  # ga-j3lh6p (header point 19): always present, even empty — a subset of
  # GUARDED (locked against automation AND cleanly no-evidence). A consumer
  # reads it unconditionally; an absent line means an older helper and is never
  # the same as an empty one.
  echo "GUARDED_LOCKED_COSMETIC=${GUARDED_LOCKED_COSMETIC:-}"
  # ga-8hfols (header point 24): always present, even empty — the raw start epochs
  # of the daemons whose baseline is in question. An absent line is an older
  # helper; a consumer treats absent and empty the same: no proof, not "fresh".
  lstart_epochs_line
  echo "LSTART_EPOCHS=$LSTART_EPOCHS_OUT"
  # ga-8hfols gate fix 1 (header point 24): always present, even empty, and ALWAYS
  # emitted together with LSTART_EPOCHS — the labels in question whose start time is
  # no proof because they are not positively pinned to the runtime checkout. A
  # consumer that sees LSTART_EPOCHS but no LSTART_UNPINNED cannot tell which clone
  # each daemon runs and takes no process proof at all.
  echo "LSTART_UNPINNED=$LSTART_UNPINNED_OUT"
  # ga-abofl6 (header point 20): always present, even empty — same convention
  # as every other field above. RIG_DETECTOR_USED distinguishes "consulted,
  # confirmed nothing" (AFFECTED_RIG_DETECTOR/GUARDED_RIG_DETECTOR empty, USED=1)
  # from "never asked" (empty, USED=0) — the one thing this run's fallback to
  # today's closure/ad-hoc behavior must never let look the same as a positive
  # rig confirmation.
  echo "RIG_DETECTOR_USED=${RIG_DETECTOR_USED:-0}"
  echo "AFFECTED_RIG_DETECTOR=${AFFECTED_RIG_DETECTOR:-}"
  echo "GUARDED_RIG_DETECTOR=${GUARDED_RIG_DETECTOR:-}"
  # ga-0bw1ic (header point 22): always present, even empty. The labels whose
  # AFFECTED status rests ONLY on a template matched by file NAME, because the
  # folder/file the daemon loads it from could not be resolved. A reader who
  # sees such a label flagged can tell "a file this daemon loads changed" (not
  # listed here) from "a same-named file changed and we could not rule it out".
  echo "AFFECTED_TEMPLATE_BY_NAME=$tbn"
  # ga-0bw1ic (gate FAIL 2): always present, even empty. The labels in
  # GUARDED_OWN whose OWN-FILE-CHANGED class rests ONLY on a template matched by
  # file NAME — see the field doc in the header.
  echo "OWN_TEMPLATE_BY_NAME=$otbn"
  echo "ALREADY_FRESH=${ALREADY_FRESH:-}"
  echo "WOULD_RESTART=${WOULD_RESTART:-}"
  # ga-tdzsh: always present (even on the early-precondition emits above,
  # before plist discovery ever ran, where these are simply empty) so a
  # consumer can diff this field across runs without reparsing log text —
  # see daemon_is_loaded()/the discovery-loop split above for what feeds it.
  echo "PARSE_ERROR_LOADED=${PARSE_ERROR_LOADED:-}"
  echo "PARSE_ERROR_UNLOADED=${PARSE_ERROR_UNLOADED:-}"
  # ga-lksmar: always present, even empty (and empty on every early-precondition
  # emit, before discovery ran — nothing to report). Labels whose launch named a
  # `-m` module / entrypoint this run could not tie to a file under the runtime.
  # Annotation only: VERDICT and the other lists never change because of it.
  echo "UNRESOLVED_ENTRYPOINTS=${UNRESOLVED_ENTRYPOINTS:-}"
  echo "REASON=$reason"
  echo "PROOF=$proof"
  # ga-agracx: a Step 1b plist gap this bead's own merge did NOT introduce —
  # deliberately never folded into $reason or forced into $verdict (that
  # would just reintroduce the misattribution this field exists to avoid).
  # Always present (even empty) so a caller can check it unconditionally,
  # same convention as PARSE_ERROR_LOADED/UNLOADED above.
  echo "UNATTRIBUTED_JOB_GAP=${SJ_UNATTRIBUTED_REASON:-}"
  # Trailing JSON for the caller's bead comment / jsonl log.
  python3 - "$verdict" "$reason" "${AFFECTED:-}" "${RESTARTED:-}" "${FRESH_FAIL:-}" "${GUARDED:-}" "$proof" "${ALREADY_FRESH:-}" "${WOULD_RESTART:-}" "${PARSE_ERROR_LOADED:-}" "${PARSE_ERROR_UNLOADED:-}" "${SJ_UNATTRIBUTED_REASON:-}" "${AFFECTED_NOT_RUNNING:-}" "${GUARDED_OWN:-}" "${GUARDED_CLOSURE_ONLY:-}" "${GUARDED_SYMBOL_CONFIRMED:-}" "${GUARDED_SYMBOL_NO_EVIDENCE:-}" "${GUARDED_SYMBOL_NOT_COMPUTED:-}" "${GUARDED_LOCKED_COSMETIC:-}" "${AFFECTED_RIG_DETECTOR:-}" "${GUARDED_RIG_DETECTOR:-}" "${RIG_DETECTOR_USED:-0}" "$tbn" "$otbn" "${SMOKE_FAIL:-}" "${SMOKE_UNKNOWN:-}" "${RESTART_UNSTABLE:-}" <<'PY' 2>/dev/null || true
import json, sys
v, reason, aff, res, ff, gd, proof, afr, wr, pel, peu, ujg, anr, gd_own, gd_co, gd_sc, gd_sne, gd_snc, gd_lc, afr_rig, gd_rig, rdu, tbn, otbn, smf, smu, rus = sys.argv[1:28]
sp = lambda s: [x for x in s.split() if x]
print("JSON=" + json.dumps({
    "verdict": v, "reason": reason,
    "affected": sp(aff), "affected_not_running": sp(anr), "restarted": sp(res),
    "fresh_fail": sp(ff), "guarded": sp(gd), "proof": proof,
    "import_smoke_fail": sp(smf), "import_smoke_unknown": sp(smu), "restart_unstable": sp(rus),
    "guarded_own": sp(gd_own), "guarded_closure_only": sp(gd_co),
    "guarded_symbol_confirmed": sp(gd_sc), "guarded_symbol_no_evidence": sp(gd_sne),
    "guarded_symbol_not_computed": sp(gd_snc),
    "guarded_locked_cosmetic": sp(gd_lc),
    "affected_rig_detector": sp(afr_rig), "guarded_rig_detector": sp(gd_rig),
    "rig_detector_used": rdu == "1",
    "affected_template_by_name": sp(tbn),
    "own_template_by_name": sp(otbn),
    "already_fresh": sp(afr), "would_restart": sp(wr),
    "parse_error_loaded": sp(pel), "parse_error_unloaded": sp(peu),
    "unattributed_job_gap": ujg,
}))
PY
  if [ "$DRY_RUN" = "1" ]; then exit 0; fi
  case "$verdict" in OK|SKIPPED) exit 0 ;; *) exit 1 ;; esac
}

AFFECTED=""; RESTARTED=""; FRESH_FAIL=""; GUARDED=""; ALREADY_FRESH=""; WOULD_RESTART=""
# ga-n3czl1 (header point 23): SMOKE_FAIL / RESTART_UNSTABLE are SUBSETS of
# FRESH_FAIL (the field every consumer already holds on); SMOKE_UNKNOWN is the
# restarted-without-a-smoke set; SMOKE_FAIL_NOTES is "label [reason]" for REASON;
# STABLE_LABELS are the labels that passed verify_fresh and owe the stability check.
SMOKE_FAIL=""; SMOKE_FAIL_NOTES=""; SMOKE_UNKNOWN=""; RESTART_UNSTABLE=""; STABLE_LABELS=""
# wa-flysp (header point 16): AFFECTED_OWN is a subset of AFFECTED (which
# labels' own file/template changed); GUARDED_OWN/GUARDED_CLOSURE_ONLY
# partition GUARDED the same way, built from it at Step 4 below.
AFFECTED_OWN=""; GUARDED_OWN=""; GUARDED_CLOSURE_ONLY=""
# ga-8q1ulq (header point 17): a THIRD, independent split of GUARDED, built
# lazily in Step 5 (not here at Step 3/4, unlike GUARDED_OWN/
# GUARDED_CLOSURE_ONLY) — see symbol_reachability_for()'s call site.
GUARDED_SYMBOL_CONFIRMED=""; GUARDED_SYMBOL_NO_EVIDENCE=""; GUARDED_SYMBOL_NOT_COMPUTED=""
# ga-j3lh6p (header point 19): the subset of GUARDED that is locked against
# automation AND cleanly classified no-evidence. Built in Step 5, right after
# the three lists above are final; empty on every path that never reaches it.
GUARDED_LOCKED_COSMETIC=""
# ga-abofl6 (header point 20): AFFECTED_RIG_DETECTOR is a subset of AFFECTED
# (built at Step 3, same boundary as AFFECTED_OWN above); GUARDED_RIG_DETECTOR
# is built from it at Step 4 via classify_guarded(), same shape as GUARDED_OWN/
# GUARDED_CLOSURE_ONLY. RIG_DETECTOR_USED is rig-level, set once at Step 3.
AFFECTED_RIG_DETECTOR=""; GUARDED_RIG_DETECTOR=""; RIG_DETECTOR_USED=0
# ga-0bw1ic (header point 22): labels whose AFFECTED status rests only on a
# template matched by file name (set at Step 3, trimmed to the final AFFECTED
# in emit()). OWN_TEMPLATE_BY_NAME: labels whose own_hit (OWN-FILE-CHANGED)
# rests only on such a by-name template (set at Step 3, trimmed to the final
# GUARDED_OWN in emit()).
AFFECTED_TEMPLATE_BY_NAME=""; OWN_TEMPLATE_BY_NAME=""
# wa-xokje: subset of AFFECTED that Step 4 below finds has no live PID at all
# (a scheduled/one-shot job or an already-down daemon) — never kickstarted,
# never a restart candidate, and — unlike a live daemon — cannot be made
# fresh by ANY amount of retrying: it will pick up the new code on its own,
# automatically, the next time launchd fires it. A caller comparing THIS
# story's own delta against AFFECTED alone cannot tell "only reaches a
# self-healing scheduled job" from "reaches a live daemon that genuinely
# needs a human's guarded restart" — this field lets it.
AFFECTED_NOT_RUNNING=""
# ga-ax0t9: achado do Step 1b que espera o Step 2 rodar antes de virar veredito.
SJ_PENDING_REASON=""
# ga-agracx: a real Step 1b gap that was NOT attributed to this bead's own
# merge — never forces the verdict (contrast SJ_PENDING_REASON above), only
# surfaced via emit()'s own UNATTRIBUTED_JOB_GAP field so it is never lost.
SJ_UNATTRIBUTED_REASON=""
# gate-fix-2 (ga-puq8z, gate_run=ga-9a45d): weakest confidence tier across all
# ALREADY_FRESH daemons this run — starts optimistic, downgraded to
# not_verified the moment any already-fresh match is only a COMMIT_EPOCH
# correlation rather than a genuine past-DEPLOY_EPOCH confirmation (see
# already_fresh()/AFR_TIER below). A batch summary can only be as trustworthy
# as its weakest member.
ALREADY_FRESH_PROOF="verified"

# ── probe mode (ga-kqdrpdz, header point 26) ────────────────────────────────────────────
# probe_is_scheduled <label>: rc 0 iff the label's plist runs on a schedule (StartInterval or
# StartCalendarInterval) and is not kept alive. Anything it cannot read (missing/unparseable
# plist, no python3) is rc 1 — "não sei", the caller then reports nothing for the label.
probe_is_scheduled() {
  python3 - "$LAUNCH_AGENTS_DIR/$1.plist" <<'PY' 2>/dev/null
import sys, plistlib
try:
    with open(sys.argv[1], 'rb') as f:
        d = plistlib.load(f)
except Exception:
    sys.exit(1)
ka = d.get('KeepAlive')
kept = bool(ka) if not isinstance(ka, dict) else True   # a KeepAlive dict means "keep alive under conditions"
timed = ('StartInterval' in d) or ('StartCalendarInterval' in d)
sys.exit(0 if (timed and not kept) else 1)
PY
}

# probe_list_names_pid <launchctl list output>: rc 0 iff the output has a PID key at all, whatever
# its value looks like ("PID" = 12;  PID = 12;  "PID" = (null);). daemon_pid reads only a quoted
# "PID" key whose value has digits, so any other PID line leaves it empty — and "there is a PID I
# could not read" is not "there is no PID" (ga-qmplpyp).
probe_list_names_pid() {
  grep -Eiq '^[[:space:]]*"?pid"?[[:space:]]*[=:]' <<< "$1"
}

probe_lstart_main() {
  local l pins=" " kind why cls_out out="" pid ep launchd_answers=0 lout lrc
  cls_out="$(lstart_pin_classify $PROBE_LSTART_LABELS)" || cls_out=""
  while IFS=$'\t' read -r l kind why; do
    [ "$kind" = "pinned" ] && pins="${pins}${l} "
  done <<< "$cls_out"
  # a "not loaded" answer is only believable while launchd itself is answering
  $LAUNCHCTL_BIN list >/dev/null 2>&1 && launchd_answers=1
  for l in $PROBE_LSTART_LABELS; do
    # vazio (rc 0, sem PID) → carregado e parado; falhou → só rc 113 é "launchd não tem o rótulo"
    lrc=0
    lout="$($LAUNCHCTL_BIN list "$l" 2>&1)" || lrc=$?
    if [ "$lrc" != "0" ]; then
      # NOTLOADED is a positive claim ("nothing runs the old code"): it needs launchd's own "no such
      # service" answer (rc 113, "Could not find service"). Any other failure — a transient error, a
      # label in another domain — says nothing about whether the label is loaded: absent (ga-qmplpyp).
      [ "$launchd_answers" = "1" ] && [ "$lrc" = "113" ] && out="${out} ${l}=NOTLOADED"
      continue
    fi
    pid="$(daemon_pid "$l")"
    if [ -z "$pid" ]; then
      # a PID key daemon_pid could not read = a running job we cannot see: absent, not "scheduled"
      probe_list_names_pid "$lout" && continue
      probe_is_scheduled "$l" || continue
      # SCHEDULED promises "the next run loads whatever is on disk"; that only answers the consumer
      # (which compares against $RUNTIME_DIR's HEAD) when the plist is positively pinned there.
      # A scheduled job from an EXTRA_RUNTIME_ROOT clone / an unclassifiable launch gets the word a
      # live process of the same clone gets: UNPINNED (ga-qmplpyp).
      case "$pins" in
        *" $l "*) out="${out} ${l}=SCHEDULED" ;;
        *)        out="${out} ${l}=UNPINNED" ;;
      esac
      continue
    fi
    case "$pins" in
      *" $l "*) ;;
      *) out="${out} ${l}=UNPINNED"; continue ;;
    esac
    ep="$(pid_start_epoch "$pid")" || continue
    case "$ep" in ''|*[!0-9]*) continue ;; esac
    out="${out} ${l}=${ep}"
  done
  echo "PROBE_LSTART=${out# }"
  exit 0
}
if [ -n "${PROBE_LSTART_LABELS:-}" ]; then
  probe_lstart_main
fi

# ── preconditions ─────────────────────────────────────────────────────────────
if [ -z "$RUNTIME_DIR" ] || ! git -C "$RUNTIME_DIR" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  log "runtime '$RUNTIME_DIR' is not a git work tree — skip (static daemon_restarts still apply)."
  emit SKIPPED "runtime not a git work tree" not_verified
fi
if [ -z "$PRE_DEPLOY_SHA" ] || [ -z "$POST_DEPLOY_SHA" ]; then
  log "no SHA delta ($PRE_DEPLOY_SHA .. $POST_DEPLOY_SHA) — deploy changed nothing — skip."
  emit SKIPPED "no source change in deploy" not_applicable
fi
if [ "$PRE_DEPLOY_SHA" = "$POST_DEPLOY_SHA" ]; then
  # ga-1ivcn4 (header point 15): a true no-op pull only proves THIS
  # invocation's own git-pull found nothing — not that the bead being
  # checked changed nothing (some OTHER path may have already pulled it).
  # Fall back to the bead's own merge range before giving up on it: same
  # guard chain Step 1b already uses below for BEAD_MERGE_PRE_SHA/
  # BEAD_MERGE_SHA (ga-agracx) — only when both are non-empty, distinct, and
  # BEAD_MERGE_PRE_SHA is a confirmed ancestor of BEAD_MERGE_SHA in THIS
  # runtime checkout. A caller that doesn't pass them (e.g. story-
  # delivery.sh's own primary call) or passes an untrustworthy pair falls
  # straight through to the exact same SKIPPED this precondition has always
  # emitted here — zero regression.
  if [ -n "$BEAD_MERGE_PRE_SHA" ] && [ -n "$BEAD_MERGE_SHA" ] \
     && [ "$BEAD_MERGE_PRE_SHA" != "$BEAD_MERGE_SHA" ] \
     && git -C "$RUNTIME_DIR" rev-parse --verify -q "$BEAD_MERGE_PRE_SHA" >/dev/null 2>&1 \
     && git -C "$RUNTIME_DIR" rev-parse --verify -q "$BEAD_MERGE_SHA" >/dev/null 2>&1 \
     && git -C "$RUNTIME_DIR" merge-base --is-ancestor "$BEAD_MERGE_PRE_SHA" "$BEAD_MERGE_SHA" 2>/dev/null; then
    log "this invocation's own pull was a true no-op (PRE_DEPLOY_SHA==POST_DEPLOY_SHA=$POST_DEPLOY_SHA) — falling back to the bead's own merge range ($BEAD_MERGE_PRE_SHA..$BEAD_MERGE_SHA) instead of declaring SKIPPED, so a race with some other path that already pulled this merge cannot hide it from verification (ga-1ivcn4, wa-ycyf8)."
    PRE_DEPLOY_SHA="$BEAD_MERGE_PRE_SHA"
    POST_DEPLOY_SHA="$BEAD_MERGE_SHA"
  else
    log "no SHA delta ($PRE_DEPLOY_SHA .. $POST_DEPLOY_SHA) — deploy changed nothing — skip."
    emit SKIPPED "no source change in deploy" not_applicable
  fi
fi

# ── commit-epoch (ga-puq8z) ─────────────────────────────────────────────────────
# The committer date of POST_DEPLOY_SHA — used below by already_fresh() as the
# freshness reference INSTEAD OF DEPLOY_EPOCH alone. DEPLOY_EPOCH is captured
# by the CALLER right before ITS OWN deploy step for THIS specific bead/story's
# check — which can be minutes-to-hours after the commit itself (gate-queue
# wait, deploy retry/backoff — ga-d5rrr, or simply a slow sweep cycle). A
# daemon already refreshed by some OTHER path in that gap has a pid-start
# strictly AFTER the commit but strictly BEFORE DEPLOY_EPOCH: genuinely
# fresh, but the DEPLOY_EPOCH-only comparison called that stale and flagged an
# unnecessary hot-path restart (measured 2026-09-01:
# com.whatsapp.demand-dashboard flagged twice within 15 minutes, both times
# already running code newer than the commit under review — ga-puq8z).
# COMMIT_EPOCH <= DEPLOY_EPOCH always holds (code cannot deploy before it is
# committed), so using it as the already_fresh() threshold only ever ADDS
# true-fresh detections relative to the old DEPLOY_EPOCH-only check (see T27
# in the test suite for the regression guard: a process predating the commit
# itself is still correctly flagged).
# gate-fix-2 (gate_run=ga-9a45d): it does NOT follow that this "never masks a
# real stale daemon" outright — a SENSITIVE daemon under launchd
# KeepAlive=true can crash and respawn from whatever is still on disk at any
# point in the (COMMIT_EPOCH, DEPLOY_EPOCH) gap, before THIS deploy's own
# checkout update has happened, producing a pid-start > COMMIT_EPOCH (but NOT
# > DEPLOY_EPOCH) while still running pre-commit code. So a match in that gap
# is a correlation that avoids the common false-positive, not a proof of live
# freshness — already_fresh() (below) reports that tier as PROOF=not_verified,
# never verified; a pid-start that ALSO clears DEPLOY_EPOCH is the identical
# bar verify_fresh() uses and stays a genuine verified confirmation.
# Falls back to DEPLOY_EPOCH (the old, more conservative reference) if `git
# show` cannot produce a value — fail toward existing behavior, not toward a
# wider window, when the commit date is unverifiable.
COMMIT_EPOCH="$(git -C "$RUNTIME_DIR" show -s --format=%ct "$POST_DEPLOY_SHA" 2>/dev/null || true)"
case "$COMMIT_EPOCH" in ''|*[!0-9]*) COMMIT_EPOCH="$DEPLOY_EPOCH" ;; esac

# ── cosmetic-python classifier (ga-jjgcaw, header point 21) ───────────────────
# cosmetic_py_classify <from-sha> <to-sha> <changed-multiline>
# Prints one line per input path: "D:<path>" when it is a *.py whose blob at
# <from-sha> and at <to-sha> parse to the SAME AST (comment/blank-line/format-
# only edit), "K:<path>" for everything else. Returns non-zero, printing
# nothing, when it could not answer for the WHOLE list (python failed, timed
# out, or the line count does not add up) — callers must then keep the raw
# list. Three states, not two: "identical AST" (D), "changed or cannot tell"
# (K), "classifier itself failed" (rc!=0, all K). Anything short of a positive
# AST match keeps the file.
COSMETIC_FILTER_TIMEOUT="${COSMETIC_FILTER_TIMEOUT:-20}"
cosmetic_py_classify() {
  local out n_in n_out
  out="$(COSMETIC_RUNTIME="$RUNTIME_DIR" COSMETIC_CHANGED="$3" \
    timeout "$COSMETIC_FILTER_TIMEOUT" python3 - "$1" "$2" <<'PY' 2>/dev/null
import ast, os, subprocess, sys
runtime = os.environ["COSMETIC_RUNTIME"]
pre, post = sys.argv[1], sys.argv[2]
MAX_BYTES = 2 * 1024 * 1024

def blob(sha, path):
    r = subprocess.run(["git", "-C", runtime, "cat-file", "blob", sha + ":" + path],
                       capture_output=True, timeout=10)
    return r.stdout if r.returncode == 0 else None

def cosmetic(path):
    old, new = blob(pre, path), blob(post, path)
    if old is None or new is None or old == new:
        return False
    if len(old) > MAX_BYTES or len(new) > MAX_BYTES:
        return False
    first_old, first_new = old.split(b"\n", 1)[0], new.split(b"\n", 1)[0]
    if first_old != first_new and (first_old.startswith(b"#!") or first_new.startswith(b"#!")):
        return False
    try:
        return ast.dump(ast.parse(old)) == ast.dump(ast.parse(new))
    except Exception:
        return False

for path in os.environ.get("COSMETIC_CHANGED", "").splitlines():
    if not path:
        continue
    try:
        drop = path.endswith(".py") and cosmetic(path)
    except Exception:
        drop = False
    print(("D:" if drop else "K:") + path)
PY
  )" || return 1
  n_in="$(printf '%s\n' "$3" | grep -c .)"
  n_out="$(printf '%s\n' "$out" | grep -c .)"
  [ "$n_in" -eq "$n_out" ] || return 1
  printf '%s\n' "$out"
}

# ── Step 1: changed files in this deploy ──────────────────────────────────────
CHANGED="$(git -C "$RUNTIME_DIR" diff --name-only "$PRE_DEPLOY_SHA" "$POST_DEPLOY_SHA" 2>/dev/null || true)"

# ── Step 1b: scheduled-job plist delivery (wa-jts45, header point 12) ─────────
# Runs BEFORE every early-exit below (including Step 1's own "no .py/template
# changed" short-circuit further down) — see header point 12 for the full
# rationale. Only asks: did this deploy touch a *.plist, and if so, is the
# job it declares actually installed+loaded on this machine? NOT "has it run
# yet" — see point 12 for why that bar would false-positive on an ordinary
# nightly job checked hours before its next scheduled window.
#
# Inlines the launchctl-list check rather than calling daemon_is_loaded()
# (defined later, in Step 2's helper block) — that function is not yet
# defined at this point in the script's top-to-bottom execution, and moving
# it earlier would touch code this bead has no other reason to move.
SJ_CHANGED_PLISTS="$(echo "$CHANGED" | grep -E '\.plist$' || true)"
if [ -n "${SJ_CHANGED_PLISTS// /}" ]; then
  SJ_MISSING=""
  SJ_UNLOADED=""
  SJ_MISSING_UNATTRIB=""
  SJ_UNLOADED_UNATTRIB=""
  SJ_CHECKED=""
  # ga-agracx: this bead's OWN plist-touching set, computed once up front —
  # only when BOTH attribution inputs are usable (non-empty, both resolve in
  # THIS runtime checkout, and BEAD_MERGE_PRE_SHA is an actual ancestor of
  # BEAD_MERGE_SHA — same guard chain ga-6zkhci established for story-
  # delivery.sh's own MERGE_PRE_MAIN fallback; never trust the inputs blindly).
  # Any guard failure (unset, unresolvable, not-an-ancestor) leaves attribution
  # UNKNOWN, which below defaults to "attributable" — i.e. today's exact
  # behavior — never silently exempting on a bad signal.
  SJ_ATTRIBUTION_KNOWN=0
  SJ_BEAD_OWN_PLISTS=""
  if [ -n "$BEAD_MERGE_PRE_SHA" ] && [ -n "$BEAD_MERGE_SHA" ] \
     && [ "$BEAD_MERGE_PRE_SHA" != "$BEAD_MERGE_SHA" ] \
     && git -C "$RUNTIME_DIR" rev-parse --verify -q "$BEAD_MERGE_PRE_SHA" >/dev/null 2>&1 \
     && git -C "$RUNTIME_DIR" rev-parse --verify -q "$BEAD_MERGE_SHA" >/dev/null 2>&1 \
     && git -C "$RUNTIME_DIR" merge-base --is-ancestor "$BEAD_MERGE_PRE_SHA" "$BEAD_MERGE_SHA" 2>/dev/null; then
    # ga-agracx gate-fix: do NOT set SJ_ATTRIBUTION_KNOWN=1 until the diff
    # ITSELF has actually succeeded — an empty result from a FAILED diff
    # (git internal error, however unlikely after the three checks just
    # above already succeeded) must not read the same as "ran fine, this
    # bead's own range genuinely touches no plists": the former is
    # third-state UNKNOWN (falls back to blame, the safe direction — a
    # transient failure here must never silently exempt a truly-guilty
    # bead), the latter is a real, confirmed negative.
    sj_own_diff_rc=0
    sj_own_diff_out="$(git -C "$RUNTIME_DIR" diff --name-only "$BEAD_MERGE_PRE_SHA" "$BEAD_MERGE_SHA" 2>/dev/null)" || sj_own_diff_rc=$?
    if [ "$sj_own_diff_rc" -eq 0 ]; then
      SJ_ATTRIBUTION_KNOWN=1
      SJ_BEAD_OWN_PLISTS="$(printf '%s\n' "$sj_own_diff_out" | grep -E '\.plist$' || true)"
    fi
  fi
  while IFS= read -r sj_rel; do
    [ -n "$sj_rel" ] || continue
    sj_path="$RUNTIME_DIR/$sj_rel"
    [ -f "$sj_path" ] || continue   # deleted by this deploy — nothing to verify installed
    sj_parsed="$(python3 - "$sj_path" <<'PY' 2>/dev/null
import sys, plistlib
try:
    d = plistlib.load(open(sys.argv[1], 'rb'))
except Exception:
    sys.exit(1)
label = d.get('Label')
if not label:
    sys.exit(1)
print(label)
print('1' if d.get('Disabled') else '0')
PY
)"
    if [ -z "$sj_parsed" ]; then
      log "Step 1b: could not parse $sj_rel (or no Label key) — scheduled-job delivery could not be checked for this file (not counted as missing, not counted as installed)."
      continue
    fi
    sj_label="$(echo "$sj_parsed" | sed -n '1p')"
    sj_disabled="$(echo "$sj_parsed" | sed -n '2p')"
    if [ "$sj_disabled" = "1" ]; then
      log "Step 1b: $sj_label ($sj_rel) is Disabled=true (intentionally manual) — skipping."
      continue
    fi
    # ga-gjum0y: a label the rig owner recorded as deliberately not
    # installed/not loaded (restart_policy.yaml's scheduled_job_opt_out) is
    # the SAME kind of decision as Disabled=true above — it just can't be
    # expressed that way when the job was never installed at all (no plist
    # on disk to carry a Disabled key) or was disabled via `launchctl
    # disable` (a separate launchd-side database, never written back into
    # the plist's own content). Incident: com.whatsapp.pbh-edificacao-scrape
    # (never installed) and com.whatsapp.ficha360-search-index-refresh
    # (installed, `launchctl disable`d) forced VERDICT=JOB_NOT_INSTALLED on
    # every deploy that merely touched their committed plists, which in turn
    # never let this rig's daemon-refresh-baseline advance (wa-waxw8 recorded
    # both as OPT-IN; see restart_policy.yaml for the per-label reason).
    # Checked as a whitespace-bounded substring match (same idiom as every
    # other space-separated accumulator in this file, e.g. GUARDED/AFFECTED
    # below) — never a plain case glob, so "com.foo.bar" cannot false-match
    # "com.foo.barbaz".
    case " $POLICY_SCHEDULED_JOB_OPT_OUT " in
      *" $sj_label "*)
        log "Step 1b: $sj_label ($sj_rel) is in restart_policy.yaml's scheduled_job_opt_out (recorded decision, not a gap) — skipping."
        continue
        ;;
    esac
    SJ_CHECKED="$SJ_CHECKED $sj_label"
    sj_broken=""
    if [ ! -f "$LAUNCH_AGENTS_DIR/$sj_label.plist" ]; then
      sj_broken="missing"
    elif ! $LAUNCHCTL_BIN list "$sj_label" >/dev/null 2>&1; then
      sj_broken="unloaded"
    fi
    if [ -n "$sj_broken" ]; then
      # ga-agracx: the gap itself is established above (unconditionally, same
      # as before) — this only decides which BUCKET it lands in. Unknown
      # attribution (SJ_ATTRIBUTION_KNOWN=0) defaults to attributable, i.e.
      # identical to pre-ga-agracx behavior.
      sj_attributable=1
      if [ "$SJ_ATTRIBUTION_KNOWN" = "1" ] && ! printf '%s\n' "$SJ_BEAD_OWN_PLISTS" | grep -Fx "$sj_rel" >/dev/null; then
        sj_attributable=0
      fi
      if [ "$sj_broken" = "missing" ]; then
        if [ "$sj_attributable" = "1" ]; then SJ_MISSING="$SJ_MISSING $sj_label"; else SJ_MISSING_UNATTRIB="$SJ_MISSING_UNATTRIB $sj_label"; fi
      else
        if [ "$sj_attributable" = "1" ]; then SJ_UNLOADED="$SJ_UNLOADED $sj_label"; else SJ_UNLOADED_UNATTRIB="$SJ_UNLOADED_UNATTRIB $sj_label"; fi
      fi
    fi
  done <<< "$SJ_CHANGED_PLISTS"
  SJ_MISSING="$(echo "$SJ_MISSING" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
  SJ_UNLOADED="$(echo "$SJ_UNLOADED" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
  SJ_MISSING_UNATTRIB="$(echo "$SJ_MISSING_UNATTRIB" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
  SJ_UNLOADED_UNATTRIB="$(echo "$SJ_UNLOADED_UNATTRIB" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
  if [ -n "${SJ_MISSING// /}" ] || [ -n "${SJ_UNLOADED// /}" ]; then
    # gate_run=ga-3khhu (Reviewer-1 FAIL): this used to be AFFECTED="$SJ_CHECKED"
    # — the FULL set of plists this deploy touched, fine ones included, not
    # just the broken ones. Step 4's kickstart loop below walks every AFFECTED
    # label, so a deploy that ALSO made a cosmetic edit to an already-
    # installed+loaded+live SAFE daemon's plist swept that fine daemon in too
    # and it got kickstarted for zero reason — a live process with no code
    # change and no installation problem, reproduced by combining a T4-shaped
    # fine-but-touched plist with a T37-shaped never-installed one in one
    # deploy (see T42). AFFECTED must carry only the labels that are actually
    # missing/unloaded. SJ_MISSING and SJ_UNLOADED are disjoint by construction
    # (the if/elif above sets exactly one or neither per label), so no extra
    # dedup is needed here — line ~1105's existing normalize pass covers it.
    # ga-agracx: unattributed findings are STILL real gaps (Step 4 below just
    # logs "not currently running — skipping" for any AFFECTED label with no
    # live PID, the same as it always has for a never-installed job — no
    # remedial action was ever gated on attribution), so they stay in AFFECTED
    # for full visibility. Only SJ_PENDING_REASON below — the BLOCKING verdict
    # — is scoped to what this bead's own merge actually introduced.
    AFFECTED="$SJ_MISSING $SJ_UNLOADED $SJ_MISSING_UNATTRIB $SJ_UNLOADED_UNATTRIB"
    SJ_REASON="scheduled-job plist(s) changed by this deploy are not actually installed for launchd to run them"
    [ -n "${SJ_MISSING// /}" ] && SJ_REASON="$SJ_REASON — missing from $LAUNCH_AGENTS_DIR: $SJ_MISSING"
    [ -n "${SJ_UNLOADED// /}" ] && SJ_REASON="$SJ_REASON — present but not loaded (launchctl list): $SJ_UNLOADED"
    log "Step 1b: JOB_NOT_INSTALLED — $SJ_REASON (recorded; Step 2 still runs)"
    # NAO chamar emit aqui: emit encerra o script (ver o case no fim dele) e o
    # Step 2 nunca rodaria. Registra e segue; emit combina no fim.
    SJ_PENDING_REASON="$SJ_REASON"
  fi
  if [ -n "${SJ_MISSING_UNATTRIB// /}" ] || [ -n "${SJ_UNLOADED_UNATTRIB// /}" ]; then
    # ga-agracx: a real gap, but NOT introduced by this bead's own merge
    # (BEAD_MERGE_PRE_SHA..BEAD_MERGE_SHA does not contain this plist) — an
    # earlier, unrelated commit somewhere in the wider PRE_DEPLOY_SHA..
    # POST_DEPLOY_SHA runtime-checkout window introduced it, and this deploy
    # is simply the one whose pull finally advanced the runtime past it.
    # Never silenced (Mayor's ACEITE 2 on ga-agracx: the alert must keep
    # firing) — recorded here and surfaced via emit()'s own
    # UNATTRIBUTED_JOB_GAP field so the caller can still act on it (e.g.
    # nudge Mayor) without holding an innocent bead responsible for it.
    AFFECTED="$SJ_MISSING $SJ_UNLOADED $SJ_MISSING_UNATTRIB $SJ_UNLOADED_UNATTRIB"
    SJ_UNATTRIB_REASON="scheduled-job plist(s) somewhere in the wider deploy window are not actually installed for launchd to run them, but this bead's own merge did not introduce them"
    [ -n "${SJ_MISSING_UNATTRIB// /}" ] && SJ_UNATTRIB_REASON="$SJ_UNATTRIB_REASON — missing from $LAUNCH_AGENTS_DIR: $SJ_MISSING_UNATTRIB"
    [ -n "${SJ_UNLOADED_UNATTRIB// /}" ] && SJ_UNATTRIB_REASON="$SJ_UNATTRIB_REASON — present but not loaded (launchctl list): $SJ_UNLOADED_UNATTRIB"
    log "Step 1b: unattributed JOB_NOT_INSTALLED gap (not caused by this bead's own merge) — $SJ_UNATTRIB_REASON"
    SJ_UNATTRIBUTED_REASON="$SJ_UNATTRIB_REASON"
  fi
  # gate_run=ga-3khhu: the log line below used to name the FULL $SJ_CHECKED,
  # which could (and did, in the reviewer's repro) name a label the block
  # above had just reported MISSING one line earlier — self-contradictory.
  # Exclude anything already counted as missing/unloaded (ga-agracx: in
  # EITHER attribution bucket — an unattributed gap is still not fine).
  SJ_FINE="$(comm -23 \
    <(echo "$SJ_CHECKED" | tr ' ' '\n' | grep -v '^$' | sort -u) \
    <(printf '%s\n%s\n%s\n%s\n' "$SJ_MISSING" "$SJ_UNLOADED" "$SJ_MISSING_UNATTRIB" "$SJ_UNLOADED_UNATTRIB" | tr ' ' '\n' | grep -v '^$' | sort -u) \
    | tr '\n' ' ' | sed 's/ $//')"
  if [ -n "${SJ_FINE// /}" ]; then
    log "Step 1b: scheduled-job plist(s) changed by this deploy are installed+loaded:$SJ_FINE (not proof they have run successfully — see JOB_NOT_INSTALLED's own ACTION text at the caller for that follow-up check)."
  fi
fi

# (ga-dk7fw, header point 9) framework-default "structurally inert" path
# classes — checked against the FULL raw changed set, unconditionally, with
# NO restart_policy.yaml opt-in required (contrast with POLICY_NO_RESTART_PATHS
# below, which IS rig-declared). tests/**, docs/**, and *.md are never part of
# ANY daemon's runtime import graph on ANY rig — this is a universal claim,
# not a rig-specific one, so it belongs here rather than in a config file every
# rig would otherwise have to repeat. Deliberately NOT extended to static/** or
# templates/**: those stay rig-declared-only (point 8) because they are NOT
# universally safe — a *.py "helper" can live under a rig's static/ dir (point
# 8's own docstring), and Jinja templates are compiled+cached at import (point
# 3/ga-jkj0), so a blanket templates/** exemption here would silently
# reintroduce that exact regression. Checked BEFORE the *.py/template split
# below so a *.py file under tests/ is caught too, matching the path shape
# ga-dk7fw's bug report cites (wa-zmmyd: a tests/*.py file present in a
# NEEDS_GUARDED_RESTART deploy). CAVEAT verified while fixing this (see
# daemon-refresh.test.sh T28's comment for the full trace): an ISOLATED
# tests/*.py change already resolved to VERDICT=OK pre-fix too (Step 3's
# "touches no live daemon" fallback) — the wa-zmmyd alert itself was driven
# by 4 real production .py files in the SAME deploy (confirmed against the
# daemon-refresh log actually posted on that bead), not by its 2 co-changed
# test files. What this point concretely fixes is PROOF/REASON precision
# (not_applicable vs. the weaker not_verified) on a tests/docs/md-only
# change — which matters downstream: story-delivery.sh labels
# delivery:daemon-unverified and warns "may still be dormant" for any PROOF
# other than verified/not_applicable/asset_served_per_request, so a
# tests-only story used to get that live, misleading label for zero reason.
# Same all-or-nothing short-circuit shape as point 8 just below (a partially-
# covered changed set falls straight through to full evaluation unchanged) —
# this is what lets a mixed lib/+tests/ commit still evaluate its lib/ file
# normally instead of becoming an escape hatch (ga-dk7fw ACEITE item 2; T30
# reproduces the actual wa-zmmyd mixed shape and confirms it still flags).
DEFAULT_NO_RESTART_PATTERNS="tests/** docs/** *.md"
if [ -n "${CHANGED// /}" ]; then
  changed_uncovered_default=""
  set -f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    covered=0
    for pat in $DEFAULT_NO_RESTART_PATTERNS; do
      # shellcheck disable=SC2254  # deliberate glob match, not literal
      case "$f" in $pat) covered=1; break ;; esac
    done
    [ "$covered" -eq 1 ] || changed_uncovered_default="$changed_uncovered_default $f"
  done <<< "$CHANGED"
  set +f
  if [ -z "${changed_uncovered_default// /}" ]; then
    log "every changed file matches a default structurally-inert path (tests/**, docs/**, *.md) — OK (no daemon anywhere imports a test or doc file)."
    emit OK "all changed files are tests/docs/md-only (structurally inert — no daemon could load them)" not_applicable
  fi
fi

# (ga-y108i, header point 8) no_restart_paths short-circuit — checked against
# the FULL raw changed set, before the *.py/template split below, so it also
# covers a *.py (or any other extension) file living under a declared path.
# Only engages when the rig's restart_policy.yaml declares the key AND
# parsed successfully (POLICY_NO_RESTART_PATHS stays "" on no file, an
# unparseable file, or an undeclared key — identical no-op in all three
# cases, matching "path not listed -> current behavior, no change").
if [ -n "${CHANGED// /}" ] && [ -n "${POLICY_NO_RESTART_PATHS// /}" ]; then
  changed_uncovered=""
  # POLICY_NO_RESTART_PATHS holds glob-pattern TEXT (e.g. "daemons/static/**")
  # meant to be split on spaces below — but left unquoted, bash also runs
  # pathname expansion on each split word against the process's ambient CWD
  # (never RUNTIME_DIR), so a CWD that happens to contain a matching subtree
  # silently swaps a real filename in for the pattern string and this
  # short-circuit fails to fire (gate-review finding on ga-y108i, T25).
  # `set -f` disables that expansion for the split only; the `case` pattern
  # match just below is unaffected either way — it is shell pattern matching
  # against a string, never filesystem globbing.
  set -f
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    covered=0
    for pat in $POLICY_NO_RESTART_PATHS; do
      # shellcheck disable=SC2254  # deliberate glob match, not literal
      case "$f" in $pat) covered=1; break ;; esac
    done
    [ "$covered" -eq 1 ] || changed_uncovered="$changed_uncovered $f"
  done <<< "$CHANGED"
  set +f
  if [ -z "${changed_uncovered// /}" ]; then
    log "every changed file matches restart_policy.yaml's no_restart_paths — OK (content re-read from disk per request; no live process needs a restart)."
    emit OK "all changed files match declared no_restart_paths" asset_served_per_request
  fi
fi

# ── Step 1c: drop comment/format-only *.py changes (ga-jjgcaw, header point 21) ─
# Placed AFTER the plist/no_restart_paths/tests-docs gates above on purpose —
# those judge the raw changed set exactly as before — and BEFORE anything is
# derived from $CHANGED (CHANGED_PY, the stems, the deploy_deps.json closure
# match), so every $CHANGED-based matcher below sees one consistent, filtered
# set. The rig-owned detector (Step 3) does NOT read $CHANGED — it is a
# timestamp rule — so this filter never reaches a daemon it covers; Step 3b
# (rig_detector_cosmetic_only) handles those against each process's own loaded
# code. A classifier failure leaves $CHANGED untouched (fail toward flagging,
# never toward hiding).
COSMETIC_DROPPED=""
if [ -n "$CHANGED" ]; then
  if COSMETIC_CLS="$(cosmetic_py_classify "$PRE_DEPLOY_SHA" "$POST_DEPLOY_SHA" "$CHANGED")"; then
    COSMETIC_DROPPED="$(printf '%s\n' "$COSMETIC_CLS" | sed -n 's/^D://p')"
    if [ -n "$COSMETIC_DROPPED" ]; then
      CHANGED="$(printf '%s\n' "$COSMETIC_CLS" | sed -n 's/^K://p')"
      log "ignoring $(printf '%s\n' "$COSMETIC_DROPPED" | grep -c .) python file(s) whose old and new versions parse to the SAME AST (comment/format-only change — a process running the pre-deploy code executes identical code; a daemon the rig detector flags is judged separately in Step 3b): $(printf '%s\n' "$COSMETIC_DROPPED" | tr '\n' ' ')"
    fi
  else
    log "WARN: could not classify comment/format-only python changes (classifier failed or timed out) — every changed file is matched as-is, this run."
  fi
fi

CHANGED_PY="$(echo "$CHANGED" | grep -E '\.py$' || true)"
CHANGED_TEMPLATES="$(echo "$CHANGED" | grep -E '\.(html|htm|jinja2?|j2)$' || true)"

# (ga-9ps272) CHANGED_PY_FOR_STEMS — CHANGED_PY with every tests/**, docs/**,
# *.md-covered entry removed (the SAME universal claim DEFAULT_NO_RESTART_PATTERNS
# already established above: no daemon anywhere imports a test or doc file).
# Hoisted here, BEFORE this gate's own emptiness check, from its previous
# position further below (where it fed CHANGED_STEMS only) — moving it earlier
# changes nothing about that later use (it has no dependency on anything Step
# 2 discovers in between; same input $CHANGED_PY, same $DEFAULT_NO_RESTART_PATTERNS,
# same output), but it now ALSO lets this gate see the right thing.
#
# Pre-fix, this gate checked the RAW $CHANGED_PY: a deploy whose ONLY changed
# .py file is a tests/*.py, but which ALSO touches some non-.py/non-template
# file this gate's sibling above (DEFAULT_NO_RESTART_PATTERNS) does not list —
# e.g. a brand-new standalone scripts/*.sh, which cannot be part of ANY
# daemon's Python import graph either, but was never added to that pattern
# list — fell through both early gates with zero daemon-relevant code changed,
# landing on the weaker not_verified PROOF via Step 3's own "changed code
# touches no live daemon" fallback further below, instead of this gate's own
# not_applicable. VERDICT was already OK either way (Step 3 finds no daemon
# actually importing a filtered-out tests/*.py stem) — the delta is
# PROOF/REASON precision, identical in kind to header point 9/ga-dk7fw's own
# fix for the ISOLATED tests/docs/md-only case (T28/T29): downstream,
# story-delivery.sh/quality-gate-dispatcher.sh add a delivery:daemon-unverified
# label and rewrite the done-notification to "DAEMON LIVENESS NOT VERIFIED"
# for any PROOF other than verified/not_applicable/asset_served_per_request —
# so this exact shape (measured live, wa-p7g7g: CLAUDE.md + docs + a new
# scripts/*.sh + a new tests/*.py, zero real lib/daemons code) got that
# scary, actionable-looking label for a delivery with zero daemon relevance.
# Deliberately does NOT also extend DEFAULT_NO_RESTART_PATTERNS itself (e.g.
# with scripts/**/*.sh): that would only help changesets containing NO .py
# file at all, which this same gate already resolves correctly today (CHANGED_PY
# is already empty in that case, filtered or not) — enumerating every
# non-importable extension there is unbounded and unnecessary. Filtering the
# .py side once, here, covers any companion file of any extension.
CHANGED_PY_FOR_STEMS=""
set -f
while IFS= read -r pyf; do
  [ -n "$pyf" ] || continue
  py_covered=0
  for pat in $DEFAULT_NO_RESTART_PATTERNS; do
    # shellcheck disable=SC2254  # deliberate glob match, not literal
    case "$pyf" in $pat) py_covered=1; break ;; esac
  done
  if [ "$py_covered" -eq 0 ]; then
    CHANGED_PY_FOR_STEMS="$CHANGED_PY_FOR_STEMS
$pyf"
  fi
done <<< "$CHANGED_PY"
set +f

if [ -z "$CHANGED_PY_FOR_STEMS" ] && [ -z "$CHANGED_TEMPLATES" ]; then
  if [ -n "$COSMETIC_DROPPED" ]; then
    log "the only python this deploy changed is comment/format-only (identical AST) or tests/docs/md-covered — no daemon code affected — OK."
    emit OK "no daemon-relevant python changed (comment/format-only edits ignored, identical AST: $(printf '%s\n' "$COSMETIC_DROPPED" | tr '\n' ' ' | sed 's/ $//'); tests/docs/md excluded)" not_applicable
  fi
  log "deploy changed no daemon-relevant *.py (tests/**, docs/**, *.md-covered python excluded — see CHANGED_PY_FOR_STEMS above) and no template files — no daemon code affected — OK."
  emit OK "no python source (excluding tests/docs/md) or template changed" not_applicable
fi
log "changed python files:"; echo "$CHANGED_PY" | sed 's/^/[daemon-refresh]   /' >&2
log "changed template files:"; echo "$CHANGED_TEMPLATES" | sed 's/^/[daemon-refresh]   /' >&2

# (pid_start_epoch / daemon_pid live above emit(), ga-8hfols: emit() reads them
# and runs on paths that exit before this point.)

# helper: is a launchd label currently LOADED (registered with launchd)? (ga-tdzsh)
# Deliberately NOT daemon_pid()-based: a job can be loaded but between runs
# (e.g. KeepAlive=false, or simply idle) and still report an empty PID —
# indistinguishable, by PID alone, from a label launchd has never heard of.
# `launchctl list <label>` itself is the discriminator: it exits 0 the moment
# the label is registered (live PID or not), non-zero ("Could not find
# service ... in domain") when nothing is loaded under it at all. This is the
# exact ambiguity ga-tdzsh is about: a plist that fails to parse could belong
# to a LIVE, loaded daemon (real coverage gap — its code can go stale with
# nobody warned, e.g. com.gastown.dolt-server) or to nothing loaded at all
# (dead symlink, stale file — harmless noise that buried the real case).
daemon_is_loaded() {  # daemon_is_loaded <label>
  $LAUNCHCTL_BIN list "$1" >/dev/null 2>&1
}

# ── Step 2: discover the rig's daemons + their entrypoint files ───────────────
# For each plist, read ProgramArguments. An arg under RUNTIME_DIR that is a .py
# file is an entrypoint; a wrapper .sh under RUNTIME_DIR is followed to the .py
# it execs. A plist with no entrypoint under RUNTIME_DIR is not a rig daemon.
# ga-j9y2mt6.1: every plist is read by ONE python3 for the whole run (plist_cache_prime,
# called once before the discovery loop), not by one python3 per plist per question. The
# old shape cost a spawn for plist_args AND another for plist_working_directory on every
# one of the ~340 plists (633 + 340 spawns, ~57 s measured on the mini, 17/12) although
# nothing about a plist changes during a run. plist_args / plist_working_directory answer
# from the cache; only a plist the batch did not finish (no `.state` marker) is read the
# old way, one python3 for it, so "the batch could not read it" is never turned into
# "the plist says nothing".
PLIST_CACHE_DIR=""

# plist_cache_cat <file>: print <file> line by line with builtins only (no spawn).
# vazio → prints nothing; falhou/ilegível → the caller has tested -r just before, and a
# read that still fails prints nothing and returns 1 (the caller then reads the plist itself)
plist_cache_cat() {  # plist_cache_cat <file>
  local l
  while IFS= read -r l || [ -n "$l" ]; do printf '%s\n' "$l"; done < "$1"
}

# plist_cache_prime <plist>...: one python3 parses every plist and writes, per plist
# (keyed by its file name), <key>.args (ProgramArguments, one per line), <key>.wd
# (WorkingDirectory or empty) and, LAST, <key>.state = ok | bad (bad = plistlib could not
# parse it, or its ProgramArguments could not be read: exactly when the per-plist reader
# below exits 1).
# vazio → no plist given: nothing cached; falhou/ilegível (python3 missing, crashed or out
# of disk part-way) → the plists it did not finish have no .state marker and are read
# one by one by plist_args / plist_working_directory, never taken for empty
plist_cache_prime() {  # plist_cache_prime <plist>...
  [ "$#" -gt 0 ] || return 0
  [ -n "${PLIST_CACHE_DIR:-}" ] || return 0
  python3 - "$PLIST_CACHE_DIR" "$@" <<'PY' 2>/dev/null || true
import os, sys, plistlib
cdir = sys.argv[1]
def put(path, text):
    with open(path, 'w', encoding='utf-8', errors='surrogateescape') as f:
        f.write(text)
for p in sys.argv[2:]:
    try:
        k = os.path.join(cdir, os.path.basename(p))
        loaded = False
        d = None
        try:
            with open(p, 'rb') as fh:
                d = plistlib.load(fh)
            loaded = True
        except Exception:
            pass
        state, args, wd = 'bad', '', ''
        if loaded:
            try:
                args = ''.join(str(a) + '\n' for a in (d.get('ProgramArguments') or []))
                state = 'ok'
            except Exception:
                args, state = '', 'bad'
            try:
                w = d.get('WorkingDirectory')
                if w:
                    wd = str(w) + '\n'
            except Exception:
                wd = ''
        put(k + '.args', args)
        put(k + '.wd', wd)
        put(k + '.state', state + '\n')
    except Exception:
        continue
PY
}

plist_args() {  # plist_args <plist>; exit 0 (possibly empty output) when the
                 # plist parses but has no usable ProgramArguments, exit 1 when
                 # plistlib could not parse the file at all. The caller must be
                 # able to tell "not a rig daemon" apart from "could not tell"
                 # (ga-otn7u) — collapsing both into exit 0 is what made 5
                 # daemons permanently invisible to discovery.
  local k="${PLIST_CACHE_DIR:-}/${1##*/}" st=""
  # vazio → the cached ProgramArguments is empty: exit 0 with no output, as before;
  # falhou/ilegível → no .state marker (or an unreadable .args) means the batch did not
  # read this plist: fall through to the per-plist python3 below, never "empty"
  if [ -n "${PLIST_CACHE_DIR:-}" ] && [ -r "$k.state" ]; then
    IFS= read -r st < "$k.state" || true
    case "$st" in
      ok)  if [ -r "$k.args" ]; then plist_cache_cat "$k.args"; return 0; fi ;;
      bad) return 1 ;;
    esac
  fi
  python3 - "$1" <<'PY' 2>/dev/null
import sys, plistlib
try:
    d = plistlib.load(open(sys.argv[1], 'rb'))
except Exception:
    sys.exit(1)
for a in (d.get('ProgramArguments') or []):
    print(a)
PY
}

# Resolve a (possibly $VAR-prefixed or absolute) .py token to a relpath that
# exists under RUNTIME_DIR; echoes nothing if it cannot be resolved.
resolve_relpath() {  # resolve_relpath <token>
  local t="$1" c root
  # absolute under runtime
  case "$t" in
    "$RUNTIME_DIR"/*) c="${t#"$RUNTIME_DIR"/}"; [ -f "$RUNTIME_DIR/$c" ] && { echo "$c"; return; } ;;
  esac
  # absolute under a configured EXTRA_RUNTIME_ROOTS entry (ga-00ptz): a second,
  # independently-deployed clone of this SAME rig's repo (e.g. painel-prod).
  # The relpath it shares with RUNTIME_DIR must also actually exist there —
  # this only grants visibility into a file genuinely present in both trees,
  # never invents an entrypoint out of thin air.
  for root in $EXTRA_RUNTIME_ROOTS; do
    case "$t" in
      "$root"/*) c="${t#"$root"/}"; [ -f "$RUNTIME_DIR/$c" ] && { echo "$c"; return; } ;;
    esac
  done
  # strip a leading shell-var segment: $BASEDIR/ ${WA_ROOT}/ etc.
  # ga-j9y2mt6.1: the same strip as `sed -E 's#^.*\$\{?VAR\}?/##'` (greedy: everything up to
  # the LAST `$VAR/` goes), done with a builtin match instead of a sed per token.
  # vazio → no `$VAR/` in the token, or nothing after it: c stays empty and the test below
  # returns 1 (before, sed left c == t, or empty, and the same test returned 1);
  # falhou/ilegível → cannot fail (no file is read here; the only file test is -f below)
  c=""
  if [[ "$t" =~ ^.*\$\{?[A-Za-z_][A-Za-z0-9_]*\}?/(.*)$ ]]; then c="${BASH_REMATCH[1]}"; fi
  [ -n "$c" ] && [ "$c" != "$t" ] && [ -f "$RUNTIME_DIR/$c" ] && { echo "$c"; return; }
  return 1
}

# WorkingDirectory of a plist, or empty if absent/unparseable. (ga-fzfqsu)
plist_working_directory() {  # plist_working_directory <plist>
  local k="${PLIST_CACHE_DIR:-}/${1##*/}"
  # vazio → the plist has no WorkingDirectory (or could not be parsed: the same empty it
  # always answered): nothing printed; falhou/ilegível → no .state marker (or an
  # unreadable .wd) means the batch did not read this plist: the per-plist python3 below
  # answers instead, never "empty"
  if [ -n "${PLIST_CACHE_DIR:-}" ] && [ -r "$k.state" ] && [ -r "$k.wd" ]; then
    plist_cache_cat "$k.wd"
    return 0
  fi
  python3 - "$1" <<'PY' 2>/dev/null
import sys, plistlib
try:
    d = plistlib.load(open(sys.argv[1], 'rb'))
except Exception:
    sys.exit(0)
wd = d.get('WorkingDirectory')
if wd:
    print(wd)
PY
}

# Is <dir> RUNTIME_DIR itself, or under RUNTIME_DIR or an EXTRA_RUNTIME_ROOTS
# entry? (ga-fzfqsu) Same roots resolve_relpath() already trusts for a file
# token, applied instead to a plist's WorkingDirectory — the signal a
# `python -m <module>` launch (e.g. lexbh's `python -m flask run`, which names
# no .py file anywhere in argv; the real app module lives behind FLASK_APP or
# an equivalent env var this script deliberately does not special-case)
# leaves behind when no entrypoint file can be resolved at all.
working_directory_under_runtime() {  # working_directory_under_runtime <dir>
  local wd="$1" root
  [ -n "$wd" ] || return 1
  case "$wd" in
    "$RUNTIME_DIR"|"$RUNTIME_DIR"/*) return 0 ;;
  esac
  for root in $EXTRA_RUNTIME_ROOTS; do
    case "$wd" in
      "$root"|"$root"/*) return 0 ;;
    esac
  done
  return 1
}

# ── `python -m <module>` entrypoints (ga-lksmar) ──────────────────────────────
# A daemon started as `python -m pkg.mod` names no .py anywhere in argv. The
# plist may carry the -m itself, or (the WA cockpit's case) hand off to a
# wrapper .sh that does `cd "$BASEDIR/lib"` and then `exec python3 -m
# predictive_dialer.screen_pop_web`. Before this, the wrapper-follow only grepped
# `*.py` tokens, so the cockpit resolved to NO entrypoint, was registered with an
# empty entry set and could never be AFFECTED: a merge that changed the code it
# serves was neither restarted nor listed (wa-8uld04.5.1, 23/10).
#
# Everything below answers "which file under RUNTIME_DIR does this module name?"
# and nothing more — it never evaluates the wrapper (no `source`, no `eval`): the
# wrapper's text is only read for `cd <dir>` and `python... -m <module>` tokens.

# resolve_reldir <token>: a directory token (absolute under a runtime root, or
# $VAR/-prefixed like resolve_relpath, or a bare $VAR) → the directory relative to
# RUNTIME_DIR ("." for the root). A leading $VAR (bare or followed by /sub) is ASSUMED
# to be the wrapper's base directory — which variable it is cannot be told without
# evaluating the wrapper, and resolve_relpath() makes the same assumption for file
# tokens. The assumption can only add a base that is then tried for the module file;
# it never makes a module resolve unless that file exists there. Nothing printed + rc 1
# when it cannot be tied to an existing directory under the runtime (a `..`
# component never counts — it would leave the checkout).
resolve_reldir() {  # resolve_reldir <token>
  local t="$1" c root
  case "$t" in
    "$RUNTIME_DIR") echo "."; return 0 ;;
    "$RUNTIME_DIR"/*) c="${t#"$RUNTIME_DIR"/}" ;;
    *)
      c=""
      for root in $EXTRA_RUNTIME_ROOTS; do
        case "$t" in
          "$root") c="."; break ;;
          "$root"/*) c="${t#"$root"/}"; break ;;
        esac
      done
      if [ -z "$c" ]; then
        if printf '%s' "$t" | grep -qE '^\$\{?[A-Za-z_][A-Za-z0-9_]*\}?/?$'; then
          c="."
        else
          c="$(printf '%s' "$t" | sed -E 's#^.*\$\{?[A-Za-z_][A-Za-z0-9_]*\}?/##')"
          [ "$c" != "$t" ] || c=""
        fi
      fi
      ;;
  esac
  c="${c%/}"
  [ -n "$c" ] || return 1
  case "/$c/" in */../*) return 1 ;; esac
  [ -d "$RUNTIME_DIR/$c" ] || return 1
  echo "$c"
}

# wrapper_cd_dirs <wrapper file>: the runtime-relative directories the wrapper
# `cd`s into, in file order, one per line. A `cd` whose target is not a plain
# token under the runtime (`cd "$(dirname "$0")"`, `cd -`, a computed path) is
# skipped — the caller then falls back to the plist's WorkingDirectory and the
# runtime root, and a module none of those explain is reported NÃO RESOLVIDO.
# Comment text is stripped first so `# cd somewhere` documentation never counts.
wrapper_cd_dirs() {  # wrapper_cd_dirs <file>
  local tok
  sed -E 's/^[[:space:]]*#.*$//; s/[[:space:]]#.*$//' "$1" 2>/dev/null \
    | grep -oE '(^|[;&|[:space:]])cd[[:space:]]+"?[^"[:space:];&|]+' \
    | sed -E 's/^.*cd[[:space:]]+"?//' \
    | while IFS= read -r tok; do resolve_reldir "$tok" || true; done
}

# wrapper_dash_m_modules <wrapper file>: the dotted module names of every
# `python… -m <module>` in the wrapper, one per line. Only a line that names a
# python interpreter counts, so a `-m` on a line with no python in it (grep -m 1,
# ssh -m hmac-…) is not taken for a module. A launch the shape does not cover
# (`"$PY" -m mod`, -m and the module on different lines) yields nothing: if nothing
# else in the launch resolves either, the daemon is reported NÃO RESOLVIDO; if
# something else does (a .py token), the missed `-m` is NOT seen, so no report.
wrapper_dash_m_modules() {  # wrapper_dash_m_modules <file>
  sed -E 's/^[[:space:]]*#.*$//; s/[[:space:]]#.*$//' "$1" 2>/dev/null \
    | grep -E 'python[0-9.]*([^A-Za-z0-9_]|$)' \
    | grep -oE '(^|[[:space:]])-m[[:space:]]+[A-Za-z_][A-Za-z0-9_]*(\.[A-Za-z_][A-Za-z0-9_]*)*' \
    | sed -E 's/^.*-m[[:space:]]+//'
}

# resolve_dash_m <module> <plist> [<wrapper relpath>]: the runtime-relative file a
# `-m <module>` runs, or nothing + rc 1. Python puts the process's cwd on
# sys.path, so the bases are tried in the order a running shell would see them:
# the directories the wrapper `cd`s into (the LAST cd first), then the plist's
# WorkingDirectory, then the runtime root. For each base, <mod>.py and then the
# package form <mod>/__main__.py. First hit wins; no hit is "unresolved", never
# a guess (a third-party module such as `flask` is correctly unresolved).
resolve_dash_m() {  # resolve_dash_m <module> <plist> [<wrapper relpath>]
  local mod="$1" plist="$2" wrel="${3:-}" mpath bases="" wd wdrel base pfx cand
  mpath="$(printf '%s' "$mod" | tr '.' '/')"
  if [ -n "$wrel" ]; then
    # reverse file order (awk: `tail -r` is BSD-only) so the last cd wins
    bases="$(wrapper_cd_dirs "$RUNTIME_DIR/$wrel" | awk '{ a[NR] = $0 } END { for (i = NR; i >= 1; i--) print a[i] }')"
  fi
  wd="$(plist_working_directory "$plist")"
  wdrel=""
  [ -n "$wd" ] && wdrel="$(resolve_reldir "$wd" || true)"
  [ -n "$wdrel" ] && bases="$bases
$wdrel"
  bases="$bases
."
  while IFS= read -r base; do
    [ -n "$base" ] || continue
    if [ "$base" = "." ]; then pfx=""; else pfx="$base/"; fi
    for cand in "${pfx}${mpath}.py" "${pfx}${mpath}/__main__.py"; do
      [ -f "$RUNTIME_DIR/$cand" ] && { echo "$cand"; return 0; }
    done
  done <<< "$bases"
  return 1
}

# ── `$VAR/file.py` where the wrapper itself assigns VAR (ga-5ul9r0) ───────────
# launchd/anuncios-dashboard-wrapper.sh does DIR="$BASEDIR/daemons/anuncios" and then
# `exec python3 "$DIR/anuncios_dashboard.py"` (leiloes-dashboard is the same shape). The
# `.py` pass of the wrapper-follow hands that token to resolve_relpath(), which drops the
# `$DIR/` prefix and looks for the bare file name at the runtime ROOT — the file is under
# daemons/anuncios/ — so two LIVE dashboards stayed NÃO RESOLVIDO (found by ga-lksmar,
# 23/10). The three helpers below read what the wrapper says DIR is, and only that: the same
# text-only rule as resolve_dash_m (no `source`, no `eval`, the wrapper is never run),
# comments stripped.

# wrapper_var_py_tokens <wrapper file>: one "VAR rest.py" line for every `$VAR/rest.py`,
# `${VAR}/rest.py` or `"$VAR"/rest.py` in the wrapper's non-comment text.
wrapper_var_py_tokens() {  # wrapper_var_py_tokens <file>
  # vazio → nothing printed, the caller adds nothing; falhou/ilegível (sed cannot open the
  # wrapper) → the same nothing, and a label left with no entrypoint at all is then said
  # NÃO RESOLVIDO by the branch below (T141), never read as "checked clean"
  sed -E 's/^[[:space:]]*#.*$//; s/[[:space:]]#.*$//' "$1" 2>/dev/null \
    | grep -oE '\$\{?[A-Za-z_][A-Za-z0-9_]*\}?"?/[^"[:space:]]+\.py' \
    | sed -E 's/^\$\{?([A-Za-z_][A-Za-z0-9_]*)\}?"?\/(.*)$/\1 \2/'
}

# wrapper_var_dirs <wrapper file> <VAR>: the runtime-relative directory of every plain
# assignment to VAR in the wrapper (`VAR=…`, `export VAR=…`, `readonly VAR=…` at the start
# of a line, so a commented-out assignment never matches), the LAST assignment first, one
# per line ("." for the runtime root). The value is the first word after the `=`, so a
# trailing `; cmd` or `# comment` is cut off. An assignment whose value cannot be placed
# prints nothing: a computed one (`$(…)` or backticks), a single-quoted one (its `$` is
# literal), and whatever resolve_reldir() refuses (outside the runtime, a `..` component,
# no such directory — that directory test is also what stops a malformed value from ever
# resolving). A leading `$X/` in the value is ASSUMED to be the
# wrapper's base directory, exactly as resolve_reldir() assumes it for a `cd` target; a
# chain (`A="$B/x"` after `B="$BASEDIR/y"`) is not followed: B counts as the root like any
# other `$X`, so the chain falls short (NÃO RESOLVIDO) unless a directory of that name
# happens to hold the file at the root. Every directory is only a place to LOOK:
# resolve_var_py() registers a file only if it exists there.
wrapper_var_dirs() {  # wrapper_var_dirs <file> <VAR>
  local line val
  # vazio → nothing printed (VAR is not assigned in the wrapper); falhou/ilegível (grep
  # cannot open it) → the same nothing, an unplaced directory is never a guessed one
  while IFS= read -r line; do
    val="${line#*=}"
    case "$val" in
      \'*) continue ;;
    esac
    val="${val%%[[:space:];&|)]*}"
    val="${val//\"/}"
    case "$val" in
      *'$('*|*'`'*) continue ;;
    esac
    resolve_reldir "$val" || true
  done < <(grep -E "^[[:space:]]*((export|readonly)[[:space:]]+)?$2=" "$1" 2>/dev/null \
             | awk '{ a[NR] = $0 } END { for (i = NR; i >= 1; i--) print a[i] }')
}

# resolve_var_py <wrapper file> <VAR> <rest.py>: the runtime-relative file `$VAR/rest.py`
# names, or nothing + rc 1. VAR's directories come from wrapper_var_dirs (the last assignment
# first) and the first one that holds the file wins; a file that is not there is
# "unresolved", never a guess. A `rest` with a `..` component never counts — it would leave
# the checkout.
resolve_var_py() {  # resolve_var_py <wrapper file> <VAR> <rest.py>
  local file="$1" var="$2" rest="$3" dir cand
  case "/$rest/" in */../*) return 1 ;; esac
  while IFS= read -r dir; do
    [ -n "$dir" ] || continue
    if [ "$dir" = "." ]; then cand="$rest"; else cand="$dir/$rest"; fi
    [ -f "$RUNTIME_DIR/$cand" ] && { echo "$cand"; return 0; }
  done < <(wrapper_var_dirs "$file" "$var")
  return 1
}

# note_unresolved <label> <why>: say "NÃO RESOLVIDO" for a label whose launch this run
# could not tie to a file, and list it in UNRESOLVED_ENTRYPOINTS — but ONLY when the
# label has a live process. Only a running process can be serving stale code that
# nobody can check; a scheduled job between runs loads current code at its next
# start, so listing it would bury the cockpit-type signal (measured on the WA rig,
# 23/10: 59 unresolved labels, nearly all of them calendar jobs). rc 0 = reported,
# rc 1 = not running, nothing said (the caller keeps whatever it logged before this
# bead). `launchctl list` printing no PID, or failing, is "not running" here — the
# same reading daemon_pid() has everywhere else in this script.
note_unresolved() {  # note_unresolved <label> <why>
  [ -n "$(daemon_pid "$1")" ] || return 1
  log "$1: NÃO RESOLVIDO — $2"
  UNRESOLVED_ENTRYPOINTS="$UNRESOLVED_ENTRYPOINTS $1"
  return 0
}

# label -> space-separated entrypoint relpaths (parallel arrays via temp files)
DISCO_DIR="$(mktemp -d "${TMPDIR:-/tmp}/daemon-disco.XXXXXX")"
trap 'rm -rf "$DISCO_DIR"' EXIT
DAEMON_LABELS=""
PARSE_ERROR_LABELS=""
# ga-tdzsh: the two buckets a parse-error label actually splits into — see
# daemon_is_loaded() above. Kept alongside (not instead of) PARSE_ERROR_LABELS,
# which still drives the pre-existing "was the whole scan even complete?"
# not_verified/not_applicable choice below (line ~636) unchanged — that
# question ("did discovery see everything?") is orthogonal to this one
# ("of what it couldn't read, was any of it actually live?").
PARSE_ERROR_LOADED=""
PARSE_ERROR_UNLOADED=""
# ga-lksmar: labels whose launch named a `-m <module>` we could not tie to a file
# under the runtime, or that ended with no entrypoint at all. Reported (stderr
# "NÃO RESOLVIDO" line + UNRESOLVED_ENTRYPOINTS=), never silently dropped.
UNRESOLVED_ENTRYPOINTS=""

shopt -s nullglob
# ga-j9y2mt6.1: read every plist ONCE (see plist_cache_prime above) before the loop asks
# about them one by one. vazio → no plist, nothing cached, the loop below does not run;
# falhou/ilegível → mkdir or the batch failing leaves plist_args/plist_working_directory
# reading each plist itself, as before this bead (slow, never wrong)
PLIST_CACHE_DIR="$DISCO_DIR/.plist-cache"
mkdir -p "$PLIST_CACHE_DIR" 2>/dev/null || PLIST_CACHE_DIR=""
PLIST_FILES=("$LAUNCH_AGENTS_DIR"/*.plist)
if [ "${#PLIST_FILES[@]}" -gt 0 ]; then plist_cache_prime "${PLIST_FILES[@]}"; fi
for plist in "$LAUNCH_AGENTS_DIR"/*.plist; do
  label="${plist##*/}"; label="${label%.plist}"
  entry=""
  prev_arg=""
  unres_mods=""      # ga-lksmar: `-m` modules named by this launch that resolved to no file
  wrapper_rel=""     # ga-lksmar: the wrapper .sh (runtime-relative) this plist hands off to
  seen_script=""     # ga-lksmar: set once a .py/.sh arg is seen — a later `-m` belongs to that script, not to python
  args_out="$(plist_args "$plist")"; rc=$?
  if [ "$rc" -ne 0 ]; then
    PARSE_ERROR_LABELS="$PARSE_ERROR_LABELS $label"
    # ga-tdzsh: this WARN used to read identically regardless of whether
    # $label is a live, loaded daemon (real coverage gap) or nothing loaded
    # at all (dead symlink, stale file) — the harmless case's noise is what
    # buried com.gastown.dolt-server's real one (ga-dgrzf). Split by load
    # status: only a LOADED label is worth an escalatable ERROR line; an
    # unloaded one gets a low-priority note, still naming the plist for
    # anyone who wants to clean it up, but never confused for a live gap.
    if daemon_is_loaded "$label"; then
      PARSE_ERROR_LOADED="$PARSE_ERROR_LOADED $label"
      log "ERROR: $plist could not be parsed by plistlib, and launchd HAS $label loaded — this daemon is invisible to auto-refresh discovery until the XML is fixed (common cause: a literal '--' inside an <!-- --> comment, which Apple's launchd parser tolerates but plistlib does not). Verify with: python3 -c \"import plistlib; plistlib.load(open('$plist','rb'))\""
    else
      PARSE_ERROR_UNLOADED="$PARSE_ERROR_UNLOADED $label"
      log "note: $plist could not be parsed by plistlib, but launchd does not have $label loaded — nothing live is invisible here (likely a dead symlink or stale file). Verify with: python3 -c \"import plistlib; plistlib.load(open('$plist','rb'))\""
    fi
  fi
  while IFS= read -r arg; do
    [ -n "$arg" ] || continue
    case "$arg" in
      *.py)
        seen_script=1
        rel="$(resolve_relpath "$arg" || true)"
        [ -n "$rel" ] && entry="$entry $rel"
        ;;
      *.sh)
        seen_script=1
        # wrapper under runtime → follow to the .py it execs
        wrel="$(resolve_relpath "$arg" || true)"
        if [ -n "$wrel" ]; then
          wrapper_rel="$wrel"
          while IFS= read -r tok; do
            prel="$(resolve_relpath "$tok" || true)"
            [ -n "$prel" ] && entry="$entry $prel"
          done < <(grep -oE '[^"[:space:]]+\.py' "$RUNTIME_DIR/$wrel" 2>/dev/null || true)
          # ga-5ul9r0: `$DIR/x.py` where the wrapper itself says DIR="$BASEDIR/sub". The
          # pass above looks for x.py at the runtime root; this one looks in sub/ (the
          # directory the wrapper assigns to DIR).
          # vazio → no entry added; falhou/ilegível → the same, and a label left with no
          # entrypoint at all is said NÃO RESOLVIDO below (never "checked clean")
          while read -r wvar wrest; do
            [ -n "$wvar" ] || continue
            vrel="$(resolve_var_py "$RUNTIME_DIR/$wrel" "$wvar" "$wrest" || true)"
            [ -n "$vrel" ] || continue
            case " $entry " in
              *" $vrel "*) ;;   # the pass above already had it: nothing new to say
              *) entry="$entry $vrel"
                 log "$label: \$$wvar/$wrest (wrapper $wrel) resolved to $vrel" ;;
            esac
          done < <(wrapper_var_py_tokens "$RUNTIME_DIR/$wrel")
          # ga-lksmar: the wrapper may exec `python -m pkg.mod` instead of a .py
          # path (the WA cockpit does). Resolve the module against the dirs the
          # wrapper cd's into, then the plist's WorkingDirectory, then the root.
          while IFS= read -r mod; do
            [ -n "$mod" ] || continue
            mrel="$(resolve_dash_m "$mod" "$plist" "$wrel" || true)"
            if [ -n "$mrel" ]; then
              entry="$entry $mrel"
              log "$label: python -m $mod (wrapper $wrel) resolved to $mrel"
            else
              unres_mods="$unres_mods $mod"
            fi
          done < <(wrapper_dash_m_modules "$RUNTIME_DIR/$wrel")
        fi
        ;;
    esac
    # ga-fzfqsu: `-m <dotted.module>` (python's own module-execution flag) may
    # name a real in-repo module with no .py suffix anywhere in argv — resolve
    # it the same way an import statement would (dots -> path separators, a
    # trailing .py) via the same roots resolve_relpath() already trusts. A
    # module that isn't actually under RUNTIME_DIR (e.g. `-m flask`, `-m
    # gunicorn` — a globally-installed package, lexbh's real case) fails to
    # resolve here exactly like any other unmatched token, falling through to
    # the WorkingDirectory fallback below.
    # ga-lksmar: this used to hand resolve_relpath() a BARE relative path
    # (pkg/mod.py), which that function only accepts when absolute-under-runtime
    # or $VAR-prefixed — so a real in-repo `-m` module never resolved here. It now
    # goes through resolve_dash_m (plist WorkingDirectory, then the runtime root),
    # and one that still does not resolve is remembered for the NÃO RESOLVIDO line.
    if [ "$prev_arg" = "-m" ] && [ -z "$seen_script" ]; then
      mrel="$(resolve_dash_m "$arg" "$plist" || true)"
      if [ -n "$mrel" ]; then
        entry="$entry $mrel"
        log "$label: python -m $arg resolved to $mrel"
      else
        unres_mods="$unres_mods $arg"
      fi
    fi
    prev_arg="$arg"
  done <<< "$args_out"
  # ga-j9y2mt6.1: sorted, de-duplicated, one trailing space per token. A plist with no
  # entrypoint (most of the ~340) or exactly one needs no sort, so it costs no process;
  # two or more tokens take the original pipeline.
  # vazio → entry stays empty (the "no entrypoint" branch below decides); falhou/ilegível
  # → cannot fail: pure string handling, and the pipeline for 2+ tokens is the old one
  read -r -a _entry_toks <<< "$entry"
  case "${#_entry_toks[@]}" in
    0) entry="" ;;
    1) entry="${_entry_toks[0]} " ;;
    *) entry="$(echo "$entry" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')" ;;
  esac
  if [ -z "${entry// /}" ]; then
    # ga-fzfqsu: no .py/.sh/-m entrypoint resolved. Before dropping this plist
    # entirely (the pre-fix behavior — invisible to discovery, and if it's the
    # rig's ONLY daemon, the whole scan short-circuits to "no rig daemons
    # discovered" before Step 3/4 ever run), check whether its WorkingDirectory
    # itself is under a runtime root. If so, still register it as a rig daemon
    # with an empty entry set: Step 3's ad-hoc/import/template matching can
    # never mark an empty-entry daemon AFFECTED on its own (nothing to match
    # against), but it becomes visible to is_sensitive/policy_says_sensitive/
    # guard_allows_restart and reachable by FORCE_RESTART_LABELS below —
    # instead of vanishing from discovery entirely.
    wd="$(plist_working_directory "$plist")"
    if working_directory_under_runtime "$wd"; then
      # ga-lksmar: with no entrypoint, a diff can never mark this label AFFECTED (only
      # FORCE_RESTART_LABELS can), so a reader must be able to tell "checked, nothing
      # changed" from "could not be checked". For a RUNNING label that is said as
      # NÃO RESOLVIDO and listed in UNRESOLVED_ENTRYPOINTS (see note_unresolved);
      # any other label keeps the log line this branch always had, unchanged.
      note_unresolved "$label" "no .py/.sh/-m entrypoint resolved${unres_mods:+ (python -m$unres_mods named by the launch matches no file under the runtime)}, but WorkingDirectory ($wd) is under this rig's runtime — registering as a rig daemon with no known entrypoint (reachable via FORCE_RESTART_LABELS / daemon_restarts, not ad-hoc scanning)." \
        || log "$label: no .py/.sh/-m entrypoint resolved, but WorkingDirectory ($wd) is under this rig's runtime — registering as a rig daemon with no known entrypoint (reachable via FORCE_RESTART_LABELS / daemon_restarts, not ad-hoc scanning)."
    elif [ -n "$wrapper_rel" ]; then
      # ga-lksmar: the plist hands off to a wrapper that lives in this rig's runtime
      # but nothing it launches resolved, and the plist's own WorkingDirectory is
      # elsewhere. It is still not registered (unchanged behaviour: an unresolvable
      # plist is not a rig daemon), but while its process is running it is no longer
      # dropped without a word.
      note_unresolved "$label" "wrapper $wrapper_rel is under this rig's runtime but names no entrypoint that resolves to a file${unres_mods:+ (python -m$unres_mods matches no file under the runtime)}; WorkingDirectory ${wd:-<none>} is outside the runtime, so the label is NOT registered as a rig daemon and no diff can mark it AFFECTED." || true
      continue
    else
      continue
    fi
  elif [ -n "$unres_mods" ]; then
    # ga-lksmar: part of the launch resolved but a `-m` module did not — the diff
    # check below only sees the part that did.
    note_unresolved "$label" "python -m$unres_mods named by the launch matches no file under the runtime (entrypoint(s) that did resolve:$entry)." || true
  fi
  echo "$entry" > "$DISCO_DIR/$label"
  DAEMON_LABELS="$DAEMON_LABELS $label"
done
shopt -u nullglob

# ga-tdzsh: normalize like every other accumulator in this file (AFFECTED,
# RESTARTED, ... — see Step 4/5 below) before either the log lines or emit()
# read them, so the leading space `"$X $label"` accumulation leaves behind
# never reaches a caller doing an exact-match comparison on a single label.
PARSE_ERROR_LOADED="$(echo "$PARSE_ERROR_LOADED" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
PARSE_ERROR_UNLOADED="$(echo "$PARSE_ERROR_UNLOADED" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
UNRESOLVED_ENTRYPOINTS="$(echo "$UNRESOLVED_ENTRYPOINTS" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"

if [ -n "${UNRESOLVED_ENTRYPOINTS// /}" ]; then
  log "NÃO RESOLVIDO: $(echo "$UNRESOLVED_ENTRYPOINTS" | wc -w | tr -d ' ') daemon launch(es) whose entrypoint could not be (fully) tied to a file under the runtime — for these, \"not affected\" means \"could not check\", not \"checked clean\":$UNRESOLVED_ENTRYPOINTS"
fi

if [ -n "${PARSE_ERROR_LOADED// /}" ]; then
  log "ERROR: $(echo "$PARSE_ERROR_LOADED" | wc -w | tr -d ' ') LOADED daemon plist(s) could not be parsed — real discovery coverage gap:$PARSE_ERROR_LOADED"
fi
if [ -n "${PARSE_ERROR_UNLOADED// /}" ]; then
  log "note: $(echo "$PARSE_ERROR_UNLOADED" | wc -w | tr -d ' ') unloaded plist(s) could not be parsed and were skipped during discovery (harmless — nothing loaded under them):$PARSE_ERROR_UNLOADED"
fi

if [ -z "${DAEMON_LABELS// /}" ]; then
  if [ -n "${PARSE_ERROR_LABELS// /}" ]; then
    log "no rig daemons discovered under $LAUNCH_AGENTS_DIR for runtime $RUNTIME_DIR, but discovery could not read every plist — this is incomplete, not a confirmed-empty scan (see WARNs above)."
    emit OK "no rig daemons discovered but discovery incomplete (unparseable plists — see WARNs)" not_verified
  fi
  log "no rig daemons discovered under $LAUNCH_AGENTS_DIR for runtime $RUNTIME_DIR — OK (nothing to refresh)."
  emit OK "no rig daemons discovered" not_applicable
fi

# precompute changed basenames + stems for matching
CHANGED_BASENAMES="$(echo "$CHANGED_PY" | while read -r f; do [ -n "$f" ] && basename "$f"; done)"
# (ga-pntex) CHANGED_STEMS feeds the import-level/routes-hop checks in Step 3
# below — a tests/**/docs/** file must never contribute its own basename as a
# candidate "stem" there, same universal claim DEFAULT_NO_RESTART_PATTERNS
# already established above for the whole-changeset short-circuit (point
# 9/ga-dk7fw: "no daemon on any rig imports a test or doc file"), applied
# per-file instead of all-or-nothing. A real lib/*.py file changed in the
# SAME deploy is unaffected by this (its own basename still flows through
# normally) — only individual tests/**/docs/** entries are dropped from the
# candidate pool. Does NOT touch CHANGED_BASENAMES just above (used only for
# the direct entrypoint-basename match in Step 3) — a daemon's own entrypoint
# is never itself a tests/**/docs/** file. Pre-fix, a changed test file whose
# basename happened to COLLIDE with a real module name some daemon genuinely
# imports (e.g. tests/shared_helper.py vs. a daemon's own `from lib import
# shared_helper`) produced a false-positive AFFECTED — flagging (and for a
# SENSITIVE daemon, HOLDING THE GATE on) a daemon nothing about this deploy
# actually touched.
#
# (ga-9ps272) CHANGED_PY_FOR_STEMS itself now computed earlier, right after
# CHANGED_PY/CHANGED_TEMPLATES above — this gate's own no-python/template-
# changed early-exit needed the SAME filtered set, so the computation was
# hoisted rather than duplicated. Nothing here depends on anything Step 2
# discovers, so the earlier computation is identical to what this line used
# to produce itself.
CHANGED_STEMS="$(echo "$CHANGED_PY_FOR_STEMS" | while read -r f; do [ -n "$f" ] && basename "$f"; done | sed 's/\.py$//' | grep -v '^$' || true)"

# is_sensitive <label>
is_sensitive() {
  local label="$1" sub
  for sub in $SENSITIVE_DAEMONS; do
    [ -n "$sub" ] || continue
    case "$label" in *"$sub"*) return 0 ;; esac
  done
  return 1
}

# policy_says_sensitive <label> (ga-ylr2m) -> 0 if restart_policy.yaml (when
# present) does NOT explicitly clear ALL of this daemon's entrypoints for
# auto-restart. Mirrors that file's own documented default ("unlisted =
# manual, notify-only") instead of this script's historical default
# ("unlisted = safe") — the registry-drift gap ga-ylr2m closes. No policy
# file, or a daemon whose entrypoint didn't resolve to a relpath (see
# resolve_relpath), means no opinion — returns 1 (not sensitive BY THIS
# SOURCE; SENSITIVE_DAEMONS is still checked independently by the caller via
# `||` — this only ever ADDS scrutiny, never removes it). A policy file that
# EXISTS but failed to parse (POLICY_PARSE_OK unset — see the loader comment
# above) is the third state: unconditionally sensitive, since "couldn't read
# it" must never collapse into the same value as "read it, nothing applies".
# Reads $DISCO_DIR/$label, populated for every label by Step 2 above.
policy_says_sensitive() {
  local label="$1" entries entry base locked_hit
  [ -f "$RESTART_POLICY_YAML" ] || return 1
  if [ -z "$POLICY_PARSE_OK" ]; then
    log "$label: restart_policy.yaml exists but did not parse — treating as sensitive (fail closed, unverifiable != cleared)."
    return 0
  fi
  entries="$(cat "$DISCO_DIR/$label" 2>/dev/null || true)"
  [ -n "${entries// /}" ] || return 1
  for entry in $entries; do
    base="$(basename "$entry")"
    case " $POLICY_AUTO $POLICY_DEPLOY_RESTART " in
      *" $base "*) continue ;;   # this entrypoint is explicitly allow-listed safe
    esac
    locked_hit=0
    case " $POLICY_NOTIFY_ONLY_LOCKED " in *" $base "*) locked_hit=1 ;; esac
    if [ "$locked_hit" -eq 1 ]; then
      log "$label ($base): restart_policy.yaml notify_only_locked — human trava, never auto."
    else
      log "$label ($base): not in restart_policy.yaml's 'auto'/'deploy_restart' — unlisted defaults to manual there."
    fi
    return 0   # at least one entrypoint is NOT explicitly safe -> sensitive
  done
  return 1   # every entrypoint explicitly allow-listed safe
}

# label_notify_only_locked <label> (ga-j3lh6p, header point 19) -> 0 iff at
# least one of this daemon's entrypoints is listed notify_only_locked in
# restart_policy.yaml AND is NOT explicitly allow-listed for automatic restart
# (auto/deploy_restart) — the SAME "explicitly safe first" precedence
# policy_says_sensitive() applies just above, so a daemon that automation CAN
# restart is never called locked (it is not stuck forever).
# Three-state honesty, and the uncertain direction is ALWAYS 1: no policy file,
# a policy that EXISTS but did not parse (POLICY_PARSE_OK unset — the sibling
# treats that as "sensitive", which is the fail-closed answer THERE; here the
# fail-closed answer is the opposite, "cannot prove locked"), or a label with no
# resolved entrypoint all return 1. This only feeds GUARDED_LOCKED_COSMETIC,
# where a wrong 0 would let a delivery through, so "don't know" must not read as
# "locked". Reads $DISCO_DIR/$label, populated for every label by Step 2.
label_notify_only_locked() {
  local label="$1" entries entry base
  [ -f "$RESTART_POLICY_YAML" ] || return 1
  [ -n "$POLICY_PARSE_OK" ] || return 1
  entries="$(cat "$DISCO_DIR/$label" 2>/dev/null || true)"
  [ -n "${entries// /}" ] || return 1
  for entry in $entries; do
    base="$(basename "$entry")"
    case " $POLICY_AUTO $POLICY_DEPLOY_RESTART " in
      *" $base "*) continue ;;   # explicitly allow-listed safe: not locked (precedes locked)
    esac
    case " $POLICY_NOTIFY_ONLY_LOCKED " in *" $base "*) return 0 ;; esac
  done
  return 1
}

# guard_allows_restart <label> (ga-ylr2m) -> 0 if no configured guard objects.
# Consults restart_policy.yaml's restart_guard_scripts: for ANY of this
# daemon's entrypoints, mirroring whatsapp_automation/scripts/
# auto_restart_daemons.py's guard_allows_restart(): guard script exit 0 =
# proceed; any non-zero (1=in-flight, 2=don't know, a crash, a timeout) = do
# NOT restart — the third state ("don't know") collapses to the safe one,
# never to "proceed" (ga-mlsc0's own discipline, reused verbatim here). No
# entry for this daemon -> always allowed, IDENTICAL to before this change —
# the guard only ever SUBTRACTS a restart that would otherwise have happened,
# never adds one. Closes the "consult restart_guard_scripts before an
# auto-kickstart" half of ga-ylr2m: this script was a 4th, previously-
# unguarded restart trigger alongside WA's own three. A policy file that
# EXISTS but failed to parse (POLICY_PARSE_OK unset) refuses unconditionally
# — we cannot rule out a real guard entry we simply failed to read, and
# "couldn't verify" must fail the same way an active guard refusal does, not
# the same way "verified, no guard configured" does.
guard_allows_restart() {
  local label="$1" entries entry base pair d s script rc
  if [ -f "$RESTART_POLICY_YAML" ] && [ -z "$POLICY_PARSE_OK" ]; then
    log "$label: restart_policy.yaml exists but did not parse — cannot verify whether a guard applies; refusing restart (fail closed)."
    return 1
  fi
  [ -n "$POLICY_GUARDS" ] || return 0
  entries="$(cat "$DISCO_DIR/$label" 2>/dev/null || true)"
  for entry in $entries; do
    base="$(basename "$entry")"
    for pair in $POLICY_GUARDS; do
      d="${pair%%=*}"; s="${pair#*=}"
      [ "$d" = "$base" ] || continue
      script="$RUNTIME_DIR/$s"
      if [ ! -f "$script" ]; then
        log "$label ($base) guard script declared but missing on disk: $script — treating as refused (fail closed)."
        return 1
      fi
      timeout 15 python3 "$script" --quiet
      rc=$?
      if [ "$rc" -ne 0 ]; then
        log "$label ($base) guard $s refused (exit $rc) — not restarting."
        return 1
      fi
      log "$label ($base) guard $s: OK."
    done
  done
  return 0
}

# does <entry-relpath> render a template that is in <changed-templates> (a
# newline-separated list of paths AS GIT PRINTS THEM, i.e. relative to the git
# TOPLEVEL — not to RUNTIME_DIR, which is a subdirectory of it for rig "gascity";
# the matcher roots them at RUNTIME_DIR first, see template_git_prefix)? 0 = yes,
# 1 = no. (ga-0bw1ic, header point 22.) Reads the literal render_template("...") / ('...') first-arg
# names of the daemon's own entrypoint — same single-hop precision as the
# import-level .py match below (not its full transitive closure) — and matches
# each one against the changed files by the PATH the daemon loads it from:
#   Flask(__name__)                  -> <entrypoint dir>/templates/<name>
#   Flask(__name__, template_folder="<literal>")
#                                    -> <entrypoint dir>/<literal>/<name>
# Matching by file NAME alone (the pre-ga-0bw1ic rule) let any changed
# index.html — the most common template name in the rig — flag every daemon
# that renders "index.html", and a SENSITIVE one held the gate.
# Three outcomes per rendered name, never collapsed into two:
#   path  the file the daemon loads is itself changed -> hit, TEMPLATE_HIT_MODE=path.
#         "Is itself changed" is decided on the file, not the spelling of its
#         path: device+inode when both exist, else real path, else literal path
#         (a file this deploy deleted has no inode). So a tracked symlink
#         (templates -> ../shared/templates) or a case-insensitive filesystem
#         ("Templates/" vs "templates/") cannot hide an edit.
#   clear the resolved file exists, sits at its own real path (no symlink in the
#         way), is NOT changed, and the entrypoint configures no template loader
#         of its own -> no hit. Only with ALL of that proven is a same-named file
#         elsewhere irrelevant: Flask's default loader consults the app's own
#         template folder before any blueprint's. A "clear" that actually
#         dismissed a same-named changed file is reported in
#         TEMPLATE_CLEAR_DETAIL; the sites where a clear can take a label out of
#         AFFECTED (Step 3, rig_detector_cosmetic_only, ga0fawwr_label_hits)
#         each log it.
#   name  anything else -> keep the old name match, TEMPLATE_HIT_MODE=name: the
#         folder cannot be read statically (no/many Flask(...) calls, a computed
#         template_folder, root_path=, **kwargs, a syntax error), a loader is
#         overridden (app.jinja_loader / template_folder / jinja_env assigned,
#         jinja_env.loader or .searchpath touched, jinja_options=, or one of the
#         jinja2 loader classes in LOADER_CLASSES used), the resolved file is
#         not on disk (a blueprint's loader may serve it), only reachable
#         through a symlink that matched no changed file, or git could not say
#         where RUNTIME_DIR sits in its repo (template_git_prefix: unknown), so
#         the changed paths cannot be rooted and no path comparison means anything.
#         "Could not tell" must stay flagged: a stale cached template is the
#         failure this guards. A by-name hit is a GUESS: a caller must say so
#         (TEMPLATE_HIT_DETAIL does), never present it as fact.
# A python3 failure, or an entrypoint that exists but cannot be read, is the same
# third state (fail toward flagging), not a miss.
# On a hit TEMPLATE_HIT_MODE is path|name and TEMPLATE_HIT_DETAIL says which
# file; both are "" on a miss. Every template call site below goes through
# here — Step 3's affected/own_hit, rig_detector_cosmetic_only and
# ga0fawwr_label_hits must never disagree about what "renders it" means.
#
# The python source lives in a VARIABLE loaded by a top-level `read -d ''`, not in
# a heredoc inside $( ): macOS /bin/bash 3.2 pairs quotes and parens inside a
# command substitution BEFORE it honours the heredoc, so the odd quotes in this
# source ("unexpected EOF while looking for matching `)'") broke parsing there
# (gate review, ga-0bw1ic attempt 2). `bash -n` under /bin/bash is the check.
IFS= read -r -d '' TEMPLATE_MATCHER_PY <<'PY'
import ast, os, re, sys

runtime, entry = sys.argv[1], sys.argv[2]
# git prints changed paths relative to the git TOPLEVEL; every comparison below is
# relative to the runtime dir. The shell passes where the runtime dir sits in its
# repo ("" at the toplevel, "sub/" below it) so both share one root. A changed
# file OUTSIDE the runtime dir becomes a ../-path: it still resolves to its real
# file (a symlink into the rig is seen) and can never equal a path inside the rig.
prefix = os.environ.get("TPL_GIT_PREFIX", "")
prefix_unknown = os.environ.get("TPL_GIT_PREFIX_UNKNOWN") == "1"


def rooted(p):
    if not prefix or p.startswith(prefix):
        return p[len(prefix):]
    return "../" * prefix.count("/") + p


changed = [rooted(ln) for ln in os.environ.get("CHANGED_TPL_FOR_MATCH", "").splitlines() if ln]
if not changed:
    sys.exit(0)
changed_set = set(changed)
by_base = {}
for p in changed:
    by_base.setdefault(os.path.basename(p), []).append(p)


def real(rel):
    return os.path.realpath(os.path.join(runtime, rel))


# A changed file is identified three ways, strongest first: its device+inode when
# it still exists (immune to symlinks AND to a case-insensitive filesystem that
# resolves "Templates/" and "templates/" to the same directory), its real path,
# and its literal path (a file this deploy deleted has no inode to stat).
changed_real = {}
changed_inode = {}
for p in changed:
    changed_real.setdefault(real(p), p)
    try:
        st = os.stat(os.path.join(runtime, p))
        changed_inode.setdefault((st.st_dev, st.st_ino), p)
    except OSError:
        pass
runtime_real = os.path.realpath(runtime)
try:
    src = open(os.path.join(runtime, entry), encoding="utf-8", errors="replace").read()
except Exception:
    sys.exit(3)  # could not read it: not "renders nothing" — the shell keeps it flagged
names = list(dict.fromkeys(re.findall(r'render_template\(\s*[\'"]([^\'"]+)[\'"]', src)))
if not names:
    sys.exit(0)

LOADER_CLASSES = {"BaseLoader", "FileSystemLoader", "PackageLoader", "DictLoader", "FunctionLoader",
                  "PrefixLoader", "ChoiceLoader", "ModuleLoader"}
LOADER_ATTRS = {"jinja_loader", "jinja_options", "searchpath"}
LOADER_STRINGS = {"jinja_loader", "jinja_env", "jinja_options", "template_folder"}  # e.g. setattr(app, "jinja_loader", ...)


def configures_own_loader(tree):
    """True when the entrypoint touches the Jinja loader / template folder
    other than through Flask(..., template_folder="<literal>")."""
    for n in ast.walk(tree):
        if isinstance(n, ast.Name) and n.id in LOADER_CLASSES:
            return True
        if isinstance(n, ast.Attribute) and (
                n.attr in LOADER_CLASSES or n.attr in LOADER_ATTRS
                or (n.attr == "loader" and isinstance(n.value, ast.Attribute) and n.value.attr == "jinja_env")):
            return True
        if isinstance(n, ast.Constant) and isinstance(n.value, str) and n.value in LOADER_STRINGS:
            return True
        if isinstance(n, ast.keyword) and n.arg in LOADER_ATTRS:
            return True
        targets = n.targets if isinstance(n, ast.Assign) else [n.target] if isinstance(n, (ast.AugAssign, ast.AnnAssign)) else []
        for t in targets:
            if isinstance(t, ast.Attribute) and t.attr in ("jinja_env", "template_folder"):
                return True
    return False


def template_folder():
    """Folder (relative to the entrypoint's dir) its Flask app loads templates
    from, or None when that cannot be pinned down statically."""
    try:
        tree = ast.parse(src)
    except Exception:
        return None
    if configures_own_loader(tree):
        return None
    apps = [n for n in ast.walk(tree) if isinstance(n, ast.Call) and (
        (isinstance(n.func, ast.Name) and n.func.id == "Flask")
        or (isinstance(n.func, ast.Attribute) and n.func.attr == "Flask"))]
    if len(apps) != 1:
        return None
    call = apps[0]
    if len(call.args) > 1 or any(k.arg is None or k.arg == "root_path" for k in call.keywords):
        return None
    imp = call.args[0] if call.args else next((k.value for k in call.keywords if k.arg == "import_name"), None)
    if not (isinstance(imp, ast.Name) and imp.id == "__name__"):
        return None
    folder = "templates"
    for k in call.keywords:
        if k.arg == "template_folder":
            v = k.value
            if isinstance(v, ast.Constant) and isinstance(v.value, str) and v.value and not os.path.isabs(v.value):
                folder = v.value
            else:
                return None
    return folder


# Could not root the changed paths (git could not say where the runtime dir sits):
# no path comparison below means anything, so none is made - not a hit, and above
# all not a "clear". Every name falls through to the by-name match, which flags.
folder = None if prefix_unknown else template_folder()
entry_dir = os.path.dirname(entry)
hits = []
clears = []
for name in names:
    if folder is not None:
        p = os.path.normpath(os.path.join(entry_dir, folder, name))
        if p != ".." and not p.startswith("../"):
            rp = real(p)
            hit = p if p in changed_set else changed_real.get(rp)
            if hit is None:
                try:
                    st = os.stat(rp)
                    hit = changed_inode.get((st.st_dev, st.st_ino))
                except OSError:
                    pass
            if hit is not None:
                hits.append(("path", name, hit))
                continue
            if os.path.isfile(rp) and rp == os.path.join(runtime_real, p):
                # positively resolved: exists at its own real path (no symlink
                # in the way), unchanged, default loader. Report what it dismissed.
                dismissed = by_base.get(os.path.basename(name), [])
                if dismissed:
                    clears.append(("clear", name, p, ",".join(dismissed)))
                continue
    for p in by_base.get(os.path.basename(name), []):
        hits.append(("name", name, p))
for mode in ("path", "name"):
    for h in hits:
        if h[0] == mode:
            print("\t".join(h))
for c in clears:
    print("\t".join(c))
PY
# Where RUNTIME_DIR sits inside its git repo, asked once per RUNTIME_DIR. THREE
# states, never two (gate review of ga-0bw1ic, class error-vs-empty):
#   ok, ""      RUNTIME_DIR is the git toplevel (git printed an empty prefix)
#   ok, "sub/"  RUNTIME_DIR is a directory below it. Rig "gascity" is: runtime_dir
#               .gascity-gastown-hq inside git_repo /Users/athos/gt
#   unknown     git could not say (not a repo, the command failed, or it printed
#               something that is not a "dir/" prefix). The changed paths cannot be
#               rooted, so the matcher makes no path comparison and clears nothing.
# An empty prefix and a failed lookup both leave TEMPLATE_GIT_PREFIX empty — only
# TEMPLATE_GIT_PREFIX_STATE tells them apart, which is the point of having it.
TEMPLATE_GIT_PREFIX=""; TEMPLATE_GIT_PREFIX_STATE=""; TEMPLATE_GIT_PREFIX_FOR=""
template_git_prefix() {
  [ -n "$TEMPLATE_GIT_PREFIX_STATE" ] && [ "$TEMPLATE_GIT_PREFIX_FOR" = "$RUNTIME_DIR" ] && return 0
  local pfx
  TEMPLATE_GIT_PREFIX_FOR="$RUNTIME_DIR"; TEMPLATE_GIT_PREFIX=""; TEMPLATE_GIT_PREFIX_STATE="unknown"
  if pfx="$(git -C "$RUNTIME_DIR" rev-parse --show-prefix 2>/dev/null)"; then
    if [ -z "$pfx" ]; then
      TEMPLATE_GIT_PREFIX_STATE="ok"
    elif [ "${pfx%/}" != "$pfx" ] && [ "${pfx#/}" = "$pfx" ]; then
      TEMPLATE_GIT_PREFIX="$pfx"; TEMPLATE_GIT_PREFIX_STATE="ok"
    fi
  fi
  return 0
}

TEMPLATE_HIT_MODE=""; TEMPLATE_HIT_DETAIL=""; TEMPLATE_CLEAR_DETAIL=""
daemon_renders_changed_template() {  # daemon_renders_changed_template <entry-relpath> <changed-templates>
  local entry="$1" tpls="$2" out rc line mode name path unk=0 why
  TEMPLATE_HIT_MODE=""; TEMPLATE_HIT_DETAIL=""; TEMPLATE_CLEAR_DETAIL=""
  [ -n "${tpls//[[:space:]]/}" ] || return 1
  [ -f "$RUNTIME_DIR/$entry" ] || return 1
  template_git_prefix
  [ "$TEMPLATE_GIT_PREFIX_STATE" = "ok" ] || unk=1
  out="$(CHANGED_TPL_FOR_MATCH="$tpls" TPL_GIT_PREFIX="$TEMPLATE_GIT_PREFIX" TPL_GIT_PREFIX_UNKNOWN="$unk" \
         python3 -c "$TEMPLATE_MATCHER_PY" "$RUNTIME_DIR" "$entry" 2>/dev/null)"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    TEMPLATE_HIT_MODE="name"
    TEMPLATE_HIT_DETAIL="the template matcher failed on $entry (exit $rc), so it is kept as affected"
    return 0
  fi
  TEMPLATE_CLEAR_DETAIL="$(printf '%s\n' "$out" | awk -F'\t' '$1=="clear"{ printf "%s\"%s\" is loaded from %s, so the same-named changed file(s) %s do not apply", (n++ ? "; " : ""), $2, $3, $4 }')"
  line="$(printf '%s\n' "$out" | awk -F'\t' '$1=="path"||$1=="name"{ print; exit }')"
  [ -n "$line" ] || return 1
  IFS=$'\t' read -r mode name path <<< "$line"
  TEMPLATE_HIT_MODE="$mode"
  if [ "$mode" = "path" ]; then
    TEMPLATE_HIT_DETAIL="$entry renders \"$name\" from $path, which changed"
  else
    why="the file this daemon loads could not be pinned down"
    [ "$unk" -eq 0 ] || why="git could not say where $RUNTIME_DIR sits in its repo (git rev-parse --show-prefix failed), so the changed paths cannot be compared with the files this daemon loads"
    TEMPLATE_HIT_DETAIL="$entry renders \"$name\" and $path changed, but $why"
  fi
  return 0
}

# log_template_clear <label> <where> <detail> — say, at most once per (label,
# detail), that a template "clear" set a same-named changed file aside at a site
# where that can take <label> out of AFFECTED. Step 3, rig_detector_cosmetic_only
# and ga0fawwr_label_hits all go through here, so the dismissal reads the same
# everywhere and is never silent at the place it matters (ga-0bw1ic gate review,
# attempt 2: it used to be logged at Step 3 only).
TEMPLATE_CLEAR_LOGGED=""
log_template_clear() {  # log_template_clear <label> <where> <detail>
  local key="$1|$3"
  if printf '%s\n' "$TEMPLATE_CLEAR_LOGGED" | grep -qxF -- "$key"; then return 0; fi
  TEMPLATE_CLEAR_LOGGED="$TEMPLATE_CLEAR_LOGGED
$key"
  log "NOTE: $1 — a changed template was set aside ($2): $3 (ga-0bw1ic)."
}

# does <file> genuinely IMPORT <stem> — via the file's own AST, not a text
# grep, so a name merely MENTIONED in a comment/docstring/string literal
# never counts (ga-dn9ye: a bare `\bstem\b` grep over the whole file matched
# a filename named in a comment like "consumed by admin_dashboard.py",
# flagging daemons that never imported it). A single-line anchored regex
# (`^\s*(import|from)\s+.*\bstem\b`) fixes that but breaks on a parenthesized
# multi-line `from X import (\n    stem,\n)` — common, and exactly what the
# first gate review caught as a regression (ga-dn9ye attempt 1) — because the
# line with the stem doesn't itself start with import/from. Real AST parsing
# has neither problem: comments/docstrings/strings are never Import nodes,
# and multi-line/backslash-continued/aliased forms all parse the same as a
# single-line one. On a genuine parse failure, exits 1 (not affected) — the
# same fail-soft shape the pre-ga-0bw1ic template matcher had; every
# entrypoint here is a live, running production daemon, so in practice it
# always parses. (daemon_renders_changed_template() above deliberately does
# NOT copy that: for a template an unparsable entrypoint means "could not
# tell", which stays flagged.)
#
# ga-pntex: Step 3 below (and daemon_imports_stem_via_routes() further down,
# which also calls this) checks this per (daemon, changed-stem) pair — for N
# daemons x M changed .py files that is up to N*M calls. Pre-fix this
# re-invoked a fresh python3 ast.parse of the SAME <file> on every one of
# those calls, even though <file>'s import set does not change across the M
# different stems it gets checked against — measured live: a 33min citywide
# gate stall, ~1-2 daemons/min processed, ~1% CPU throughout (the cost was
# process-SPAWN overhead, not computation). Now backed by a cache (below):
# the AST is parsed ONCE per unique file, and every subsequent stem check
# against that SAME file is an in-memory `grep -qxF` — zero additional
# python3 spawns. Same idea as the template matcher above (one python3 per
# entrypoint, the per-name decision made inside it) instead of a fresh
# subprocess per candidate. The
# function's own signature/contract (call with <file> <stem>, get exit 0/1)
# is unchanged, so every call site benefits without modification.
IMPORTS_CACHE_DIR="$DISCO_DIR/.imports-cache"
mkdir -p "$IMPORTS_CACHE_DIR"

# extract EVERY stem <file> imports (one python3 ast.parse, all matches) —
# same single-hop precision as daemon_imports_stem() below, computed once per
# file instead of once per (file, candidate-stem) pair.
daemon_all_import_stems() {  # daemon_all_import_stems <file> -> one stem/line
  local f="$1"
  [ -f "$f" ] || return 0
  python3 - "$f" <<'PY' 2>/dev/null
import ast, sys
path = sys.argv[1]
try:
    tree = ast.parse(open(path, encoding="utf-8", errors="replace").read())
except Exception:
    sys.exit(0)
stems = set()
for node in ast.walk(tree):
    if isinstance(node, ast.Import):
        for alias in node.names:
            stems.update(alias.name.split('.'))
    elif isinstance(node, ast.ImportFrom):
        if node.module:
            stems.update(node.module.split('.'))
        for alias in node.names:
            stems.add(alias.name)
for s in sorted(stems):
    print(s)
PY
}

# daemon_imports_prime <list-file>: fill the per-file import cache for EVERY file named in
# <list-file> (one absolute path per line) with ONE python3, instead of one python3 per file
# the first time daemon_import_set asks for it. The cache files are exactly what
# daemon_all_import_stems writes (same extraction — keep the two in step; the parity is
# tested in tests/daemon-refresh-batch-readers.test.sh), under the same key.
# vazio → an empty list or a file that is not a regular file: nothing cached for it;
# falhou/ilegível (python3 missing/crashed part-way) → the files it did not write have no
# cache file and daemon_import_set parses them itself, one by one; a file python3 cannot
# parse is cached EMPTY, the fail-soft daemon_all_import_stems has always had
daemon_imports_prime() {  # daemon_imports_prime <list-file>
  [ -s "$1" ] || return 0
  python3 - "$IMPORTS_CACHE_DIR" "$1" <<'PY' 2>/dev/null || true
import ast, os, sys
cdir, listing = sys.argv[1], sys.argv[2]
try:
    with open(listing, encoding='utf-8', errors='surrogateescape') as fh:
        paths = [l.rstrip('\n') for l in fh if l.strip()]
except Exception:
    sys.exit(0)
seen = set()
for path in paths:
    if path in seen or not os.path.isfile(path):
        continue
    seen.add(path)
    out = os.path.join(cdir, path.replace('/', '#'))
    if os.path.exists(out):
        continue
    stems = set()
    try:
        tree = ast.parse(open(path, encoding="utf-8", errors="replace").read())
        for node in ast.walk(tree):
            if isinstance(node, ast.Import):
                for alias in node.names:
                    stems.update(alias.name.split('.'))
            elif isinstance(node, ast.ImportFrom):
                if node.module:
                    stems.update(node.module.split('.'))
                for alias in node.names:
                    stems.add(alias.name)
    except Exception:
        stems = set()
    try:
        with open(out + '.tmp', 'w', encoding='utf-8', errors='surrogateescape') as f:
            for st in sorted(stems):
                f.write(st + '\n')
        os.replace(out + '.tmp', out)
    except Exception:
        continue
PY
}

# daemon_import_set <file>: set IMPORT_SET to the newline-wrapped list of every stem <file>
# imports ("\nstem1\nstem2\n"), reading the per-file cache (one python3 ast.parse the first
# time a file is asked for, none afterwards). rc 1 when <file> does not exist.
# ga-j9y2mt6.1: this used to be `echo|tr` for the cache key + `grep -qxF` for EVERY
# (file, stem) question, ~3 processes per call and ~3.900 calls per run (~170 s measured on
# the mini, 17/12). It is now a builtin read, and the callers below ask once per FILE and
# test every stem against the set in memory.
# vazio → the file imports nothing: the set is just "\n" and no stem is in it; falhou/ilegível
# → a file python3 cannot parse (or python3 itself failing) keeps the fail-soft the header
# above describes since ga-pntex — an empty set, "not imported" — and a cache file that cannot
# be written or read is not trusted: the stems are then taken from python3 for this call
daemon_import_set() {  # daemon_import_set <file>
  local f="$1" cache_file raw=""
  IMPORT_SET=$'\n'
  [ -f "$f" ] || return 1
  cache_file="$IMPORTS_CACHE_DIR/${f//\//#}"
  if [ ! -f "$cache_file" ]; then
    daemon_all_import_stems "$f" > "$cache_file.tmp" 2>/dev/null
    mv "$cache_file.tmp" "$cache_file" 2>/dev/null || true
  fi
  if [ -r "$cache_file" ]; then
    IFS= read -r -d '' raw < "$cache_file" || true
  else
    raw="$(daemon_all_import_stems "$f" 2>/dev/null)" || raw=""
  fi
  [ -z "$raw" ] || IMPORT_SET=$'\n'"${raw%$'\n'}"$'\n'
  return 0
}

# does <file> import <stem>? (call with <file> <stem>, get exit 0/1)
daemon_imports_stem() {  # daemon_imports_stem <file> <stem>
  daemon_import_set "$1" || return 1
  case "$IMPORT_SET" in *$'\n'"$2"$'\n'*) return 0 ;; esac
  return 1
}

# does <file> import ANY of the (space-separated) <stems>? One set load per file,
# every stem checked in memory. Same answer as asking daemon_imports_stem per stem.
daemon_imports_any_stem() {  # daemon_imports_any_stem <file> <stems>
  local stem
  [ -n "${2// /}" ] || return 1
  daemon_import_set "$1" || return 1
  for stem in $2; do
    case "$IMPORT_SET" in *$'\n'"$stem"$'\n'*) return 0 ;; esac
  done
  return 1
}

# does <entrypoint-relpath> reach ANY of <stems> through a daemons/routes/*.py
# blueprint it mounts? (ga-q617u — header point 11.) One extra, TARGETED hop
# beyond daemon_imports_stem()'s own single-hop scan: real Flask dashboards in
# this codebase wire blueprints as `from routes import ..., pregao, ...` in
# the entrypoint, with the blueprint module doing its own separate imports
# (e.g. pregao.py's `from lib import assertiva_cache as _ac`) that the
# entrypoint's own AST never mentions. Gated on BOTH hops so this can only
# ever ADD a true finding, never cascade across unrelated dashboards: a
# routes/*.py file counts only when (a) the entrypoint itself imports that
# file's own stem (i.e. actually mounts it — not just shares the directory)
# AND (b) that routes file imports the changed stem. Deliberately scoped to
# <entrypoint-dir>/routes/*.py (non-recursive), not a full transitive
# closure — matches this codebase's actual blueprint layout and keeps the
# scan bounded to a handful of files instead of walking the whole tree.
# ga-j9y2mt6.1: the entrypoint's own import set is loaded ONCE and each routes file's set
# only when the entrypoint mounts it, instead of re-asking per (stem, routes file) with a
# dirname + basename + 2 x (echo|tr + grep) each time.
# vazio → no routes dir, no routes file or no stem asked: not reached (rc 1);
# falhou/ilegível → a routes file that cannot be read has an empty set (not reached), the
# same fail-soft daemon_imports_stem() has always had for an unparseable file
daemon_imports_any_stem_via_routes() {  # daemon_imports_any_stem_via_routes <entrypoint-relpath> <stems>
  local entry="$1" stems="$2" edir routes_dir rfile rstem entry_set
  [ -n "${stems// /}" ] || return 1
  case "$entry" in */*) edir="${entry%/*}" ;; *) edir="." ;; esac   # what dirname gave
  routes_dir="$RUNTIME_DIR/$edir/routes"
  [ -d "$routes_dir" ] || return 1
  daemon_import_set "$RUNTIME_DIR/$entry" || return 1
  entry_set="$IMPORT_SET"
  for rfile in "$routes_dir"/*.py; do
    [ -f "$rfile" ] || continue
    rstem="${rfile##*/}"; rstem="${rstem%.py}"
    case "$entry_set" in *$'\n'"$rstem"$'\n'*) ;; *) continue ;; esac
    daemon_imports_any_stem "$rfile" "$stems" && return 0
  done
  return 1
}

daemon_imports_stem_via_routes() {  # daemon_imports_stem_via_routes <entrypoint-relpath> <stem>
  daemon_imports_any_stem_via_routes "$1" "$2"
}

# ── deploy_deps.json consultation (ga-9lsuq0, header point 14) ───────────────
# See header point 14 for the full rationale. Computed ONCE here (not inside
# Step 3's per-daemon loop below) — same "compute once, reuse via bash
# membership checks" shape as ga-pntex's daemon_all_import_stems() cache
# above, so this adds exactly one python3 spawn total for the whole run, not
# one per daemon. Two space-separated relpath sets result:
#   JSON_KNOWN_ENTRYPOINTS    every entrypoint this file has a "closure" for
#   JSON_AFFECTED_ENTRYPOINTS the subset whose closure intersects $CHANGED
# Matched against the FULL raw $CHANGED (not the tests/docs/md-filtered
# CHANGED_PY_FOR_STEMS) — gen_daemon_deps.py's closure() only ever walks REAL
# import edges starting from a real entrypoint, so a tests/**/docs/**/*.md
# path can never be a member of any closure regardless of this choice;
# filtering here would be a no-op at best, and one more place for the two
# filters to silently drift apart at worst.
DEPLOY_DEPS_JSON="$RUNTIME_DIR/daemons/deploy_deps.json"
# ga-8q1ulq (header point 17): rig-owned symbol-reachability CLI (wa-th4b1) —
# generic, never vendored/reimplemented here. Its mere presence gates the
# whole ranking layer in Step 5 below (point 17's own item 3: absent =
# today's exact behavior, no error).
SYMBOL_SCRIPT="$RUNTIME_DIR/scripts/compute_symbol_reachability.py"
JSON_KNOWN_ENTRYPOINTS=""
JSON_AFFECTED_ENTRYPOINTS=""
if [ -f "$DEPLOY_DEPS_JSON" ]; then
  DDJ_LINES="$(CHANGED_FOR_DDJ="$CHANGED" python3 - "$DEPLOY_DEPS_JSON" <<'PY' 2>/dev/null
import json, os, sys
try:
    daemons = json.load(open(sys.argv[1], encoding="utf-8"))["daemons"]
    if not isinstance(daemons, dict):
        raise ValueError("'daemons' is not an object")
except Exception:
    sys.exit(1)
changed = {ln for ln in os.environ.get("CHANGED_FOR_DDJ", "").splitlines() if ln}
for path, info in sorted(daemons.items()):
    if not isinstance(path, str) or not isinstance(info, dict):
        continue
    print("K:" + path)
    closure = {x for x in (info.get("closure") or []) if isinstance(x, str)}
    if changed & closure:
        print("A:" + path)
PY
)"
  if [ $? -eq 0 ]; then
    JSON_KNOWN_ENTRYPOINTS="$(echo "$DDJ_LINES" | sed -n 's/^K://p' | tr '\n' ' ')"
    JSON_AFFECTED_ENTRYPOINTS="$(echo "$DDJ_LINES" | sed -n 's/^A://p' | tr '\n' ' ')"
  else
    log "WARN: $DEPLOY_DEPS_JSON exists but could not be read as the expected {\"daemons\": {\"<relpath>\": {\"closure\": [...]}}} shape — every entrypoint falls back to this script's own import-stem matching for this run (fail-soft, not fail-closed: unlike restart_policy.yaml's sensitivity default above, discovery/matching already has a working — if less precise — path to fall back to, so there is no reason to treat every daemon as maximally suspect over an unparseable companion file)."
  fi
fi

# ga-9lug2k: aggregate, per-run coverage accounting — how many of THIS run's
# discovered entrypoints (Step 3 below, all of $DAEMON_LABELS) had their
# import-reachability decided by deploy_deps.json's real recursive closure vs
# fell back to the bounded ad-hoc heuristic (entrypoint-direct + one
# routes/*.py hop). Incremented by Step 3's existing per-daemon loop (one
# bump per entry already being iterated there — no new loop, no new python3
# spawn). Consulted by Step 5 (verdict) below to decide whether the
# NEEDS_GUARDED_RESTART caveat can honestly say "closure is complete for
# every entrypoint this run considered" instead of the generic "verify by
# hand" — never guessed, only asserted when the count proves it.
TOTAL_ENTRY_COUNT=0
JSON_COVERED_ENTRY_COUNT=0

# Regen date for that same caveat — prefer the commit that last touched the
# file in RUNTIME_DIR's own history (the real "when was this rig's closure
# last regenerated" answer for a checked-out deploy), falling back to the
# file's own mtime when the path isn't git-tracked (non-git runtime, or a
# freshly-copied file never committed). Never fatal either way: cosmetic
# context in a message, not a correctness input.
DEPLOY_DEPS_REGEN=""
if [ -f "$DEPLOY_DEPS_JSON" ]; then
  DEPLOY_DEPS_REGEN="$(git -C "$RUNTIME_DIR" log -1 --format=%ad --date=short -- daemons/deploy_deps.json 2>/dev/null || true)"
  if [ -z "$DEPLOY_DEPS_REGEN" ]; then
    DEPLOY_DEPS_REGEN="$(stat -f '%Sm' -t '%Y-%m-%d' "$DEPLOY_DEPS_JSON" 2>/dev/null || true)"
  fi
  [ -n "$DEPLOY_DEPS_REGEN" ] || DEPLOY_DEPS_REGEN="unknown date"
fi

# does deploy_deps.json have a closure entry for <entrypoint-relpath> at all?
json_covers_entry() {  # json_covers_entry <entrypoint-relpath>
  case " $JSON_KNOWN_ENTRYPOINTS " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}
# is <entrypoint-relpath>'s (deploy_deps.json) closure known to intersect
# this deploy's changed files?
json_entry_affected() {  # json_entry_affected <entrypoint-relpath>
  case " $JSON_AFFECTED_ENTRYPOINTS " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}
# closure paths (one per line) deploy_deps.json has for <entrypoint-relpath>,
# or nothing if it doesn't cover that entry or the file can't be read.
# (ga-8q1ulq, header point 17) Re-reads the file rather than reusing
# DDJ_LINES above: DDJ_LINES only ever kept path MEMBERSHIP (K:/A:), never
# the closure LISTS themselves, and only entries that end up GUARDED (a
# small subset of JSON_KNOWN_ENTRYPOINTS) ever need their closure — reading
# those few here, lazily, is cheaper than carrying every entry's full
# closure through the whole run whether or not it is ever used.
json_closure_for_entry() {  # json_closure_for_entry <entrypoint-relpath>
  [ -f "$DEPLOY_DEPS_JSON" ] || return 1
  python3 - "$DEPLOY_DEPS_JSON" "$1" <<'PY' 2>/dev/null
import json, sys
try:
    daemons = json.load(open(sys.argv[1], encoding="utf-8"))["daemons"]
    entry = daemons.get(sys.argv[2])
except Exception:
    sys.exit(1)
if not isinstance(entry, dict):
    sys.exit(1)
for p in entry.get("closure") or []:
    if isinstance(p, str):
        print(p)
PY
}

# ── rig-owned own-mode stale detector consultation (ga-abofl6, header point 20) ─
# See header point 20 for the full rationale. Computed ONCE here, same "one
# python3 spawn total for the whole run" shape as the deploy_deps.json block
# above — RIG_STALE_SCRIPT's --json output already IS the two K:/A|"known"/
# "affected" sets, no per-daemon re-derivation needed. Bounded by `timeout`:
# an external rig script is not this file's to trust with an unbounded wait
# (same reasoning SYMBOL_REACHABILITY_TOTAL_TIMEOUT already applies to
# compute_symbol_reachability.py above).
RIG_STALE_SCRIPT="$RUNTIME_DIR/scripts/detect_stale_daemons.py"
RIG_KNOWN_ENTRYPOINTS=""
RIG_AFFECTED_ENTRYPOINTS=""
if [ -f "$RIG_STALE_SCRIPT" ]; then
  RSD_JSON="$(timeout "$RIG_STALE_DETECTOR_TIMEOUT" python3 "$RIG_STALE_SCRIPT" --mode own --no-fetch --json 2>/dev/null)"
  RSD_RC=$?
  if [ "$RSD_RC" -eq 0 ] && [ -n "$RSD_JSON" ]; then
    # ga-abofl6: argv, not a piped stdin -- `python3 -` already consumes the
    # heredoc below AS its own program source, so stdin is spent before the
    # program body ever runs; a second redirect/pipe into the same fd0 cannot
    # also deliver data (the deploy_deps.json/json_closure_for_entry blocks
    # above never hit this because they pass a FILE PATH via argv and let the
    # script open it itself -- same shape, applied to a string instead).
    RSD_LINES="$(python3 - "$RSD_JSON" <<'PY' 2>/dev/null
import json, sys
try:
    d = json.loads(sys.argv[1])
    known = d.get("known") or []
    affected = d.get("affected") or []
    if not isinstance(known, list) or not isinstance(affected, list):
        raise ValueError("known/affected not lists")
except Exception:
    sys.exit(1)
for p in known:
    if isinstance(p, str):
        print("K:" + p)
for p in affected:
    if isinstance(p, str):
        print("A:" + p)
PY
)"
    if [ $? -eq 0 ]; then
      RIG_KNOWN_ENTRYPOINTS="$(echo "$RSD_LINES" | sed -n 's/^K://p' | tr '\n' ' ')"
      RIG_AFFECTED_ENTRYPOINTS="$(echo "$RSD_LINES" | sed -n 's/^A://p' | tr '\n' ' ')"
      RIG_DETECTOR_USED=1
    else
      log "WARN: $RIG_STALE_SCRIPT --json produced output that wasn't the expected {\"known\":[...],\"affected\":[...]} shape — every entrypoint falls back to deploy_deps.json/ad-hoc matching for this run (fail-soft, same as an unparseable deploy_deps.json above)."
    fi
  else
    log "WARN: $RIG_STALE_SCRIPT --mode own --no-fetch --json failed or timed out (rc=$RSD_RC, timeout=${RIG_STALE_DETECTOR_TIMEOUT}s) — every entrypoint falls back to deploy_deps.json/ad-hoc matching for this run. RIG_DETECTOR_USED stays 0: 'the rig detector failed to answer' must never look like 'it positively confirmed nothing is stale'."
  fi
fi
# does the rig's own detector's own-mode examine <entrypoint-relpath> at all?
rig_detector_covers_entry() {  # rig_detector_covers_entry <entrypoint-relpath>
  case " $RIG_KNOWN_ENTRYPOINTS " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}
# did the rig's own detector's own-mode find <entrypoint-relpath> stale?
rig_detector_entry_affected() {  # rig_detector_entry_affected <entrypoint-relpath>
  case " $RIG_AFFECTED_ENTRYPOINTS " in *" $1 "*) return 0 ;; *) return 1 ;; esac
}

# ── Step 3: resolve affected daemons ──────────────────────────────────────────
# ga-j9y2mt6.1: the import sets of every ad-hoc entrypoint (the ones neither the rig detector
# nor deploy_deps.json covers — exactly the ones the loop below parses) and of the
# routes/*.py files beside them are read by ONE python3 here, not one per file on first use.
# Only when a changed stem exists: with none, the loop below parses nothing.
# vazio → no candidate stem or no ad-hoc entrypoint: nothing is primed and nothing parsed;
# falhou/ilegível → the files left unprimed are parsed on first use by daemon_import_set
if [ -n "${CHANGED_STEMS//[[:space:]]/}" ]; then
  _prime_list="$IMPORTS_CACHE_DIR/.prime-list"
  : > "$_prime_list" 2>/dev/null || _prime_list=""
  if [ -n "$_prime_list" ]; then
    for _pl in $DAEMON_LABELS; do
      read -r _pents < "$DISCO_DIR/$_pl" || _pents=""
      for _pe in $_pents; do
        if rig_detector_covers_entry "$_pe" || json_covers_entry "$_pe"; then continue; fi
        printf '%s\n' "$RUNTIME_DIR/$_pe" >> "$_prime_list"
        case "$_pe" in */*) _ped="${_pe%/*}" ;; *) _ped="." ;; esac
        for _prf in "$RUNTIME_DIR/$_ped"/routes/*.py; do
          [ -f "$_prf" ] && printf '%s\n' "$_prf" >> "$_prime_list"
        done
      done
    done
    daemon_imports_prime "$_prime_list"
  fi
fi

for label in $DAEMON_LABELS; do
  entries="$(cat "$DISCO_DIR/$label")"
  affected=0
  own_stems=""
  for e in $entries; do own_stems="$own_stems $(basename "$e" .py)"; done

  # (ga-9lsuq0, header point 14) split entries into ones deploy_deps.json
  # already has a real closure for — trust it EXCLUSIVELY for those, since
  # supplementing (union) would still let a bare-name false positive leak
  # through from the ad-hoc side below — and ones it doesn't, which still get
  # the full ad-hoc scan, unchanged. An entrypoint's own file is trivially a
  # member of its own closure (gen_daemon_deps.py's closure() seeds the walk
  # with the start file itself), so json_entry_affected already subsumes the
  # "direct" self-changed case below for a covered entry — no separate check
  # needed for it.
  ad_hoc_entries=""
  rig_hit=0
  for e in $entries; do
    TOTAL_ENTRY_COUNT=$((TOTAL_ENTRY_COUNT + 1))
    # (ga-abofl6, header point 20) rig detector takes precedence OVER
    # deploy_deps.json's closure — trust it EXCLUSIVELY when it covers this
    # entry, same "supplementing would let a false positive leak through"
    # reasoning as the JSON split below, one tier up: own mode already folds
    # in registered assets + one-hop imports, so a covered entry's verdict
    # already subsumes what the JSON/ad-hoc checks would otherwise ask.
    if rig_detector_covers_entry "$e"; then
      if rig_detector_entry_affected "$e"; then affected=1; rig_hit=1; fi
    elif json_covers_entry "$e"; then
      JSON_COVERED_ENTRY_COUNT=$((JSON_COVERED_ENTRY_COUNT + 1))
      json_entry_affected "$e" && affected=1
    else
      ad_hoc_entries="$ad_hoc_entries $e"
    fi
  done

  # direct: an entrypoint relpath or basename is in the changed set
  # (ad_hoc_entries only, ga-9lsuq0 — a deploy_deps.json-covered entry's own
  # file is already handled via its own closure above)
  if [ "$affected" -eq 0 ]; then
    for e in $ad_hoc_entries; do
      if echo "$CHANGED_PY" | grep -xF "$e" >/dev/null; then affected=1; break; fi
      eb="$(basename "$e")"
      if echo "$CHANGED_BASENAMES" | grep -xF "$eb" >/dev/null; then affected=1; break; fi
    done
  fi

  # import-level: a changed shared module (not this daemon's own entrypoint)
  # is actually imported by one of the entrypoint files — see
  # daemon_imports_stem() above for why this is real AST parsing, not a
  # grep/regex (ga-dn9ye: a bare text match flagged a comment MENTION as an
  # import; the first, regex-anchored fix then missed a multi-line
  # parenthesized import — both classes need real parsing, not text
  # matching). ad_hoc_entries only (ga-9lsuq0) — see the split above.
  # ga-j9y2mt6.1: the candidate stems are worked out ONCE per label and each entrypoint is
  # asked once for all of them (its import set is read once and every stem is matched in
  # memory), not once per (stem, entrypoint) with 2-3 processes each. Same answer: the label
  # is affected when ANY candidate stem is imported by ANY ad-hoc entrypoint.
  # vazio → no candidate stem (or no ad-hoc entrypoint): nothing is asked, not affected here;
  # falhou/ilegível → an entrypoint that cannot be parsed has an empty import set, the
  # fail-soft this scan has always had (see daemon_import_set above)
  cand_stems=""
  if [ "$affected" -eq 0 ] && [ -n "${ad_hoc_entries// /}" ]; then
    for stem in $CHANGED_STEMS; do
      case " $own_stems " in *" $stem "*) continue ;; esac   # own entrypoint → handled above
      cand_stems="$cand_stems $stem"
    done
  fi
  if [ "$affected" -eq 0 ]; then
    for e in $ad_hoc_entries; do
      if daemon_imports_any_stem "$RUNTIME_DIR/$e" "$cand_stems"; then
        affected=1; break
      fi
    done
  fi

  # route-blueprint hop (ga-q617u, header point 11): the changed module is
  # not imported by the entrypoint directly, but IS imported by a
  # daemons/routes/*.py blueprint file the entrypoint mounts — see
  # daemon_imports_stem_via_routes() above. ad_hoc_entries only (ga-9lsuq0).
  if [ "$affected" -eq 0 ]; then
    for e in $ad_hoc_entries; do
      if daemon_imports_any_stem_via_routes "$e" "$cand_stems"; then
        affected=1; break
      fi
    done
  fi

  # template: a changed template this daemon's own entrypoint renders via
  # render_template(...) (ga-jkj0 — Jinja templates are cached in-process and
  # a disk-only change is otherwise invisible to this script). Uses the FULL
  # $entries, not $ad_hoc_entries: deploy_deps.json's "closure" key is
  # import-only (ga-9lsuq0) — template coverage stays on this mechanism
  # regardless of closure coverage (see the header point 14 "assets" note).
  # Matched by the PATH the daemon loads the template from, not by file name
  # (ga-0bw1ic, header point 22) — see daemon_renders_changed_template(). When
  # only a by-NAME match could be made, tpl_by_name records that this label's
  # whole AFFECTED verdict rests on it, so the report can say so.
  # Every entry is consulted until one matches by PATH: a by-name match on an
  # earlier entry must not label the whole verdict "by name" when a later entry
  # of the same label is a genuine path hit. A "clear" that dismissed a
  # same-named changed file is logged (below), so it is never a silent verdict.
  tpl_by_name=0; tpl_by_name_why=""; tpl_clear_why=""
  if [ "$affected" -eq 0 ] && [ -n "${CHANGED_TEMPLATES//[[:space:]]/}" ]; then
    for e in $entries; do
      if daemon_renders_changed_template "$e" "$CHANGED_TEMPLATES"; then
        affected=1
        if [ "$TEMPLATE_HIT_MODE" = "path" ]; then tpl_by_name=0; tpl_by_name_why=""; break; fi
        tpl_by_name=1; [ -n "$tpl_by_name_why" ] || tpl_by_name_why="$TEMPLATE_HIT_DETAIL"
      elif [ -n "$TEMPLATE_CLEAR_DETAIL" ]; then
        tpl_clear_why="${tpl_clear_why:+$tpl_clear_why; }$e: $TEMPLATE_CLEAR_DETAIL"
      fi
    done
  fi
  if [ "$affected" -eq 0 ] && [ -n "$tpl_clear_why" ]; then
    log "NOTE: $label is NOT affected by the changed template(s): $tpl_clear_why (ga-0bw1ic)."
  fi

  [ "$affected" -eq 1 ] || continue
  AFFECTED="$AFFECTED $label"
  log "AFFECTED: $label (entrypoints:$entries)"
  if [ "$tpl_by_name" -eq 1 ]; then
    AFFECTED_TEMPLATE_BY_NAME="$AFFECTED_TEMPLATE_BY_NAME $label"
    log "NOTE: $label is affected ONLY through a template matched BY NAME ($tpl_by_name_why) — kept conservatively; it may be a same-named file this daemon never loads (ga-0bw1ic)."
  fi
  # (ga-abofl6, header point 20) did the rig's own detector decide THIS
  # label's affected=1, for at least one of its entries? Independent of
  # own_hit below (own_hit asks "is the entrypoint's OWN file in the diff",
  # this asks "which mechanism made the call") — a rig-detector hit can be
  # own_hit=1 (its own .py changed) or 0 (a one-hop import changed instead).
  [ "$rig_hit" -eq 1 ] && AFFECTED_RIG_DETECTOR="$AFFECTED_RIG_DETECTOR $label"

  # wa-flysp (header point 16): independently of WHICH check above set
  # affected=1 (direct, import-level, route-hop, JSON-closure, or template),
  # also record whether THIS label's OWN entrypoint file/template
  # specifically — not a transitively-imported sibling module — is itself in
  # the changed set. A SECOND, fully independent pass over $entries (not
  # $ad_hoc_entries — a JSON-covered entry's own file counts too) against
  # $CHANGED_PY/$CHANGED_BASENAMES/$CHANGED_TEMPLATES directly,
  # deliberately NOT threaded through the five short-circuited affected=1
  # branches above — those are exactly-tuned and heavily bug-fixed on their
  # CURRENT shape (ga-dn9ye, ga-q617u, ga-9lsuq0); a fully separate read-only
  # pass here can never perturb them.
  own_hit=0; own_tpl_by_name=0; own_tpl_by_name_why=""
  for e in $entries; do
    if echo "$CHANGED_PY" | grep -xF "$e" >/dev/null; then own_hit=1; break; fi
    eb="$(basename "$e")"
    if echo "$CHANGED_BASENAMES" | grep -xF "$eb" >/dev/null; then own_hit=1; break; fi
  done
  # Template pass (ga-0bw1ic gate FAIL 2): only runs when no entrypoint .py of
  # this label is in the diff, so a by-name hit here is the ONLY thing holding
  # OWN-FILE-CHANGED up. A guess must not read as fact: it keeps own_hit=1 (a
  # name match is never moved into the CLOSURE_ONLY bucket the symbol-
  # reachability check can downgrade) but is remembered, like Step 3's
  # tpl_by_name, so it can be listed, logged and worded as a guess. Every entry
  # is consulted until one matches by PATH — a path hit on a later entry
  # outranks a by-name hit on an earlier one.
  if [ "$own_hit" -eq 0 ] && [ -n "${CHANGED_TEMPLATES//[[:space:]]/}" ]; then
    for e in $entries; do
      if daemon_renders_changed_template "$e" "$CHANGED_TEMPLATES"; then
        own_hit=1
        if [ "$TEMPLATE_HIT_MODE" = "path" ]; then own_tpl_by_name=0; own_tpl_by_name_why=""; break; fi
        own_tpl_by_name=1; [ -n "$own_tpl_by_name_why" ] || own_tpl_by_name_why="$TEMPLATE_HIT_DETAIL"
      fi
    done
  fi
  [ "$own_hit" -eq 1 ] && AFFECTED_OWN="$AFFECTED_OWN $label"
  if [ "$own_tpl_by_name" -eq 1 ]; then
    OWN_TEMPLATE_BY_NAME="$OWN_TEMPLATE_BY_NAME $label"
    log "NOTE: $label is classed OWN-FILE-CHANGED ONLY through a template matched BY NAME ($own_tpl_by_name_why) — kept conservatively; it may be a same-named file this daemon never loads (ga-0bw1ic)."
  fi
done

AFFECTED="$(echo "$AFFECTED" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
AFFECTED_OWN="$(echo "$AFFECTED_OWN" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
AFFECTED_RIG_DETECTOR="$(echo "$AFFECTED_RIG_DETECTOR" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"

# ga-fzfqsu: FORCE_RESTART_LABELS (delivery-runbooks.toml's daemon_restarts,
# threaded through by the caller) forces its labels into AFFECTED
# unconditionally — regardless of whether Step 2 discovered an entrypoint for
# them, or the ad-hoc/import-level/route-hop/template matching above would
# ever have concluded they're affected. This is the static, "ALWAYS restart"
# override delivery-runbooks.toml documents, and the only mechanism that
# reaches a daemon whose real entrypoint isn't resolvable from argv at all
# (e.g. `python -m flask` — see the WorkingDirectory fallback in Step 2). A
# label here that Step 2 never discovered still flows cleanly through Step 4
# below: daemon_pid()/is_sensitive()/policy_says_sensitive() are all launchd-
# label-keyed, not entry-keyed, and degrade safely (not sensitive, no policy
# opinion) when $DISCO_DIR/$label doesn't exist.
for fr_label in $FORCE_RESTART_LABELS; do
  [ -n "$fr_label" ] || continue
  case " $AFFECTED " in
    *" $fr_label "*) ;;
    *)
      log "FORCE_RESTART_LABELS: $fr_label forced into AFFECTED (daemon_restarts static override, not entrypoint-matched)."
      AFFECTED="$AFFECTED $fr_label"
      # wa-flysp (header point 16, pre-flight self-audit finding): a
      # force-restart label never runs through Step 3's own_hit loop above
      # (it can be added here precisely because Step 2 couldn't even
      # discover an entrypoint for it), so it would otherwise default to
      # GUARDED_CLOSURE_ONLY by omission if it later becomes GUARDED — a
      # "don't know" (own_hit was never evaluated) silently collapsing into
      # the SAME bucket as "checked and it's transitively-only", mislabeling
      # an explicit operator override as "known noise, verify by hand"
      # instead of the strongest, most-actionable signal this script has.
      # Treat it as own/actionable by construction — never closure-only.
      AFFECTED_OWN="$AFFECTED_OWN $fr_label"
      ;;
  esac
done
AFFECTED="$(echo "$AFFECTED" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"

# ── Step 3b: cosmetic downgrade for rig-detector labels (ga-jjgcaw, point 21) ─
# WHY THIS BLOCK EXISTS. Step 1c drops comment/format-only python from $CHANGED,
# but Step 3 trusts the rig detector EXCLUSIVELY for every entry it covers
# (header point 20) — in production that is every WA daemon, the three
# importers of lib/human_name_guard.py in the incident included. The detector's
# own mode is a pure timestamp rule (last commit on the daemon's own file +
# registered assets + one-hop imports is newer than the process start): it
# never reads $CHANGED, so the Step 1c filter cannot reach it, and a comment-
# only edit still flags every importer. Being stateless, it also re-flags them
# on the NEXT deploy that has any real python change, whose own window holds no
# cosmetic file at all — so this cannot be gated on this window's drops.
#
# WHAT IT ASKS, per label the detector flagged: measured against the code the
# process actually loaded (the newest commit at or before its start — the same
# reference the detector's own interface check uses), is every changed file
# that could explain the flag (the entrypoint itself, its registered assets,
# its deploy_deps.json closure, anything it imports) AST-identical to that
# version? It downgrades ONLY on that positive answer. Everything else keeps
# the label flagged, and says why: not every entry rig-covered (another matcher
# may also be flagging it), a changed template it renders, no live pid or start
# time, no commit to compare against, an entrypoint that does not parse, no
# changed file that explains the flag (unexplained != cosmetic), a classifier
# failure or timeout, any file that is not AST-identical — which includes a
# changed asset of any extension, since only *.py can be classified.
# Reference point is the process START, not the deploy window: a real change
# from an EARLIER unrestarted deploy is then still seen (its blob differs from
# what the process loaded) instead of being hidden by a window that only
# holds the cosmetic edit.
# Accepted residual: "the code the process loaded" is taken from git history at
# its start time. A process started while the runtime checkout lagged behind
# that history could have loaded something older (same assumption the rig
# detector's _mudou_interface makes).
# Only ever REMOVES a label from AFFECTED/AFFECTED_RIG_DETECTOR (nothing
# restarts here); FORCE_RESTART_LABELS is never reconsidered.
RIG_COSMETIC_WHY=""
rig_detector_cosmetic_only() {  # rig_detector_cosmetic_only <label> -> 0 ONLY on positive proof
  local label="$1" entries e pid start base raw rel cls first
  RIG_COSMETIC_WHY=""
  entries="$(cat "$DISCO_DIR/$label" 2>/dev/null || true)"
  if [ -z "${entries// /}" ]; then RIG_COSMETIC_WHY="its entrypoints could not be read"; return 1; fi
  for e in $entries; do
    if ! rig_detector_covers_entry "$e"; then
      RIG_COSMETIC_WHY="entry $e is not covered by the rig detector, so another matcher may be flagging it too"
      return 1
    fi
  done
  # Step 3's template matcher runs for EVERY entry, covered or not: a changed
  # template it renders is an independent reason the detector's verdict cannot
  # explain away.
  # A by-name match is a GUESS (the file this daemon loads could not be proven),
  # and the log must not state it as fact; a path match is.
  if [ -n "${CHANGED_TEMPLATES//[[:space:]]/}" ]; then
    for e in $entries; do
      if daemon_renders_changed_template "$e" "$CHANGED_TEMPLATES"; then
        if [ "$TEMPLATE_HIT_MODE" = "path" ]; then
          RIG_COSMETIC_WHY="a template it renders changed in this deploy ($TEMPLATE_HIT_DETAIL)"
        else
          RIG_COSMETIC_WHY="a template it renders MAY have changed in this deploy (matched by file name only: $TEMPLATE_HIT_DETAIL)"
        fi
        return 1
      elif [ -n "$TEMPLATE_CLEAR_DETAIL" ]; then
        log_template_clear "$label" "rig-detector cosmetic check" "$e: $TEMPLATE_CLEAR_DETAIL"
      fi
    done
  fi
  pid="$(daemon_pid "$label")"
  if [ -z "$pid" ]; then RIG_COSMETIC_WHY="no live pid, so the code it loaded cannot be identified"; return 1; fi
  start="$(pid_start_epoch "$pid" || true)"
  case "$start" in
    ''|*[!0-9]*) RIG_COSMETIC_WHY="the start time of pid $pid could not be read"; return 1 ;;
  esac
  base="$(git -C "$RUNTIME_DIR" rev-list -1 --before="@$start" "$POST_DEPLOY_SHA" 2>/dev/null || true)"
  if [ -z "$base" ]; then RIG_COSMETIC_WHY="no commit at or before its start ($start) to compare against"; return 1; fi
  if ! raw="$(git -C "$RUNTIME_DIR" diff --name-only --no-renames "$base" "$POST_DEPLOY_SHA" 2>/dev/null)"; then
    RIG_COSMETIC_WHY="git diff ${base:0:12}..${POST_DEPLOY_SHA:0:12} failed"
    return 1
  fi
  # Own parse, not daemon_all_import_stems(): that helper answers "imports
  # nothing" for a file it could not read or parse, and this decision must not
  # treat "could not tell" as "nothing reaches it". A non-zero exit here (bad
  # deploy_deps.json, unreadable/unparsable entrypoint) keeps the label.
  if ! rel="$(RSD_ENTRIES="$entries" RSD_RAW="$raw" python3 - "$RUNTIME_DIR" "$DEPLOY_DEPS_JSON" <<'PY' 2>/dev/null
import ast, json, os, sys
runtime, deps_path = sys.argv[1], sys.argv[2]
raw = [ln for ln in os.environ.get("RSD_RAW", "").splitlines() if ln]
rawset = set(raw)
entries = os.environ.get("RSD_ENTRIES", "").split()
if not entries:
    sys.exit(1)
deps = json.load(open(deps_path, encoding="utf-8"))["daemons"] if os.path.exists(deps_path) else {}
by_stem = {}
for p in raw:
    if p.endswith(".py"):
        by_stem.setdefault(os.path.basename(p)[:-3], []).append(p)
rel = set()
for e in entries:
    if e in rawset:
        rel.add(e)
    info = deps.get(e)
    if isinstance(info, dict):
        for key in ("closure", "assets"):
            for p in info.get(key) or []:
                if isinstance(p, str) and p in rawset:
                    rel.add(p)
    tree = ast.parse(open(os.path.join(runtime, e), encoding="utf-8", errors="replace").read())
    names = set()
    for node in ast.walk(tree):
        if isinstance(node, ast.Import):
            for a in node.names:
                names.update(a.name.split("."))
        elif isinstance(node, ast.ImportFrom):
            if node.module:
                names.update(node.module.split("."))
            for a in node.names:
                names.add(a.name)
    for n in names:
        rel.update(by_stem.get(n, ()))
for p in sorted(rel):
    print(p)
PY
)"; then
    RIG_COSMETIC_WHY="could not work out which changed files reach it (entrypoint or deploy_deps.json unreadable)"
    return 1
  fi
  if [ -z "$rel" ]; then
    RIG_COSMETIC_WHY="no file changed since its start is its own file, asset, closure member or import — the detector's flag is not explained by one"
    return 1
  fi
  if ! cls="$(cosmetic_py_classify "$base" "$POST_DEPLOY_SHA" "$rel")"; then
    RIG_COSMETIC_WHY="the comment/format-only classifier failed or timed out"
    return 1
  fi
  first="$(printf '%s\n' "$cls" | sed -n 's/^K://p' | head -1)"
  if [ -n "$first" ]; then
    RIG_COSMETIC_WHY="$first changed since its start and is not comment/format-only (identical AST)"
    return 1
  fi
  return 0
}

RIG_COSMETIC_DOWNGRADED=""
if [ "$RIG_DETECTOR_USED" -eq 1 ] && [ -n "${AFFECTED_RIG_DETECTOR// /}" ]; then
  for label in $AFFECTED_RIG_DETECTOR; do
    case " $FORCE_RESTART_LABELS " in *" $label "*) continue ;; esac
    if rig_detector_cosmetic_only "$label"; then
      RIG_COSMETIC_DOWNGRADED="$RIG_COSMETIC_DOWNGRADED $label"
      log "rig-detector cosmetic check: $label downgraded out of AFFECTED — the rig's own-mode detector flagged it, but every changed file that reaches it (own file, registered assets, closure, imports) parses to the SAME AST as the version its running process loaded."
    else
      log "rig-detector cosmetic check: $label stays AFFECTED — $RIG_COSMETIC_WHY."
    fi
  done
  if [ -n "${RIG_COSMETIC_DOWNGRADED// /}" ]; then
    AFFECTED="$(for l in $AFFECTED; do case " $RIG_COSMETIC_DOWNGRADED " in *" $l "*) ;; *) echo "$l" ;; esac; done | tr '\n' ' ' | sed 's/ $//')"
    AFFECTED_RIG_DETECTOR="$(for l in $AFFECTED_RIG_DETECTOR; do case " $RIG_COSMETIC_DOWNGRADED " in *" $l "*) ;; *) echo "$l" ;; esac; done | tr '\n' ' ' | sed 's/ $//')"
  fi
fi

# ── per-daemon baseline narrowing (ga-0fawwr) ─────────────────────────────────
# THE BUG THIS BLOCK FIXES: everything above computes ONE shared $CHANGED
# window (this call's own PRE_DEPLOY_SHA..POST_DEPLOY_SHA) and applies it to
# EVERY daemon on the rig alike. The caller (story-delivery.sh) only ever
# advances that shared PRE_DEPLOY_SHA when the WHOLE rig comes back OK|SKIPPED
# in one cycle — deliberately (ga-gokm6/ga-3bdttu): advancing it on a partial
# pass would hide a real unresolved staleness from every future sweep, not
# just this one. But the two facts compound badly: a rig with even ONE daemon
# that legitimately needs a human's guarded restart (and can stay that way for
# days — e.g. inbound_sweep.py's own restart_guard_scripts deliberately defers
# while it is "between chats") freezes that SAME shared window for every OTHER
# daemon too. A daemon with a large import closure (inbound_sweep.py: 53
# files, the largest in the WA fleet) then intersects SOME file in that
# ever-widening window on nearly every cycle, regardless of whether anything
# in ITS OWN closure specifically changed since it was last individually
# clean — measured live: 115 of 194 cycles NEEDS_GUARDED_RESTART over 5
# days/507 files of accumulated drift, with the rig-wide baseline advancing
# only twice in that window.
#
# THE FIX: the caller additionally tracks, per label, the POST_DEPLOY_SHA of
# the last cycle in which THAT SPECIFIC label was not stuck (not in GUARDED,
# not in FRESH_FAIL) — see DAEMON_BASELINE_OVERRIDES above — and we use it
# here to ask a NARROWER, label-specific question for any label the wide/
# shared computation above already flagged AFFECTED: does this label's
# closure ALSO intersect the changed set since ITS OWN last-clean point,
# specifically? This can only ever REMOVE a label from AFFECTED, never add
# one: a label with no override (every label, the first cycle this ships) or
# an unusable one (see the ancestor checks below) is left completely
# untouched — byte-for-byte identical to this script's behavior before this
# fix. A label that fails the narrow recheck too (its OWN window ALSO
# intersects its closure) stays in AFFECTED exactly as before; nothing here
# ever hides a real, unresolved restart need — it only stops re-litigating one
# that a DIFFERENT sibling daemon's own stuck state was incidentally widening.
#
# Runs AFTER FORCE_RESTART_LABELS is folded in (never reconsiders a static
# always-restart override — that list is direct operator/runbook intent, not
# closure-diff evidence) and BEFORE Step 4, so a downgraded label never
# reaches the restart/verify machinery at all this cycle — same as if it had
# never been flagged.
# ga0fawwr (per-daemon baseline narrowing) + ga-n2jnsa (per-daemon freshness
# floor + AFFECTED widening) share these two helpers. Defined
# UNCONDITIONALLY (not gated on DAEMON_BASELINE_OVERRIDES/AFFECTED as they
# used to be) because already_fresh() below needs ga0fawwr_label_hits on
# EVERY invocation, including the common case where DAEMON_BASELINE_OVERRIDES
# is empty (first cycle for a rig, or a rig that has never had a stuck
# daemon) — calling into a conditionally-defined function is silently
# "command not found" in bash, and that must never depend on which cycle
# happens to be running.
#
# git diff --name-only <sha>..POST_DEPLOY_SHA, memoized per distinct <sha> —
# several labels sharing the same last-resolved cycle (the common case) pay
# for exactly one git invocation, not one per label.
ga0fawwr_narrow_changed() {  # ga0fawwr_narrow_changed <sha> -> prints multiline changed
  # set on stdout, returns 1 if the diff itself could not be computed at
  # all. Third-state: a FAILED `git diff` and a SUCCESSFUL diff that just
  # happens to be empty must never collapse into the same "" — the first
  # means "unknown, could not check" (caller must keep the label as
  # originally affected), the second means "confirmed, genuinely nothing
  # changed" (a real, safe signal to downgrade on). Returning 1 only on the
  # former, distinct from printing empty output on the latter, is what lets
  # the caller tell them apart.
  local sha="$1" cache narrow_cls
  cache="$DISCO_DIR/.ga0fawwr-changed.$(echo "$sha" | tr -c 'A-Za-z0-9' '_')"
  if [ ! -f "$cache" ]; then
    if ! git -C "$RUNTIME_DIR" diff --name-only "$sha" "$POST_DEPLOY_SHA" > "$cache" 2>/dev/null; then
      rm -f "$cache" 2>/dev/null
      return 1
    fi
    # ga-jjgcaw (header point 21): same comment/format-only drop as Step 1c,
    # or a label whose own window holds only such an edit could never be
    # downgraded here while the wide set (already filtered) no longer flags
    # it. A classifier failure leaves the raw list in the cache (still flags)
    # and says so — a fail-toward-flagging that nobody can see is not countable.
    if narrow_cls="$(cosmetic_py_classify "$sha" "$POST_DEPLOY_SHA" "$(cat "$cache")")"; then
      if [ -n "$(printf '%s\n' "$narrow_cls" | sed -n 's/^D://p')" ]; then
        printf '%s\n' "$narrow_cls" | sed -n 's/^K://p' > "$cache.tmp" && mv "$cache.tmp" "$cache"
      fi
    else
      log "WARN: could not classify comment/format-only python changes for the narrowing window since ${sha:0:12} (classifier failed or timed out) — the raw list is kept, this run."
    fi
  fi
  cat "$cache" 2>/dev/null || true
}

# is <label> still affected once measured against its OWN narrower <changed>
# set? Same signals Step 3 above already trusts (deploy_deps.json closure
# when it covers an entry, else direct/basename + import-stem + routes-hop +
# template), replicated here rather than shared with Step 3's loop — that
# loop is optimized to run once for the WHOLE rig against the wide $CHANGED;
# this one runs rarely (only for a label already flagged AFFECTED that also
# has a usable override) against a label-specific narrow set, so a second,
# smaller implementation is the lower-risk choice over threading a second
# changed-set through the shared one.
ga0fawwr_label_hits() {  # ga0fawwr_label_hits <label> <changed-multiline> -> 0 if still affected
  local label="$1" changed="$2" e eb stem pat covered=0
  local entries json_entries="" adhoc_entries=""
  entries="$(cat "$DISCO_DIR/$label" 2>/dev/null || true)"
  # third-state: an entries file we can't read/find here is "don't know",
  # not "no entries" — Step 3 already proved this label real (it's only
  # ever called for a label already in $AFFECTED, and FORCE_RESTART_LABELS
  # members are excluded before this is ever reached), so an unreadable
  # file now is a filesystem hiccup, not evidence of a clean closure. Fail
  # toward the SAFE side of a downgrade decision: still hit (0), i.e. never
  # downgrade on a read we couldn't actually perform.
  [ -n "${entries// /}" ] || return 0
  for e in $entries; do
    if json_covers_entry "$e"; then json_entries="$json_entries $e"; else adhoc_entries="$adhoc_entries $e"; fi
  done

  if [ -n "${json_entries// /}" ] && [ -f "$DEPLOY_DEPS_JSON" ]; then
    local hit hit_rc
    hit="$(CHANGED_FOR_DDJ="$changed" ENTRIES_FOR_DDJ="$json_entries" python3 - "$DEPLOY_DEPS_JSON" <<'PY' 2>/dev/null
import json, os, sys
try:
    daemons = json.load(open(sys.argv[1], encoding="utf-8"))["daemons"]
except Exception:
    sys.exit(1)
changed = {ln for ln in os.environ.get("CHANGED_FOR_DDJ", "").splitlines() if ln}
entries = set(os.environ.get("ENTRIES_FOR_DDJ", "").split())
for path, info in daemons.items():
    if path not in entries or not isinstance(info, dict):
        continue
    closure = {x for x in (info.get("closure") or []) if isinstance(x, str)}
    if changed & closure:
        print("HIT")
        break
PY
)"
    hit_rc=$?
    if [ "$hit" = "HIT" ]; then
      return 0
    elif [ "$hit_rc" -ne 0 ]; then
      # third-state: python/deploy_deps.json failed to answer at all for
      # these exclusively-trusted entries (header point 14) — unknown, not
      # "confirmed clean". A crashed check must never look like a clean
      # one; fail toward keeping the label affected.
      return 0
    fi
    # hit_rc==0 and hit != HIT: python ran fine and positively confirmed no
    # intersection for every json-covered entry — trust that exclusively
    # (header point 14) and do NOT fall through to ad-hoc for THESE
    # entries; only adhoc_entries (below, entries json doesn't cover at
    # all) can still keep the label affected.
  fi
  [ -n "${adhoc_entries// /}" ] || return 1

  local c_py c_stems="" c_tpls py_basenames
  c_py="$(echo "$changed" | grep -E '\.py$' || true)"
  c_tpls="$(echo "$changed" | grep -E '\.(html|htm|jinja2?|j2)$' || true)"
  py_basenames="$(echo "$c_py" | while read -r f; do [ -n "$f" ] && basename "$f"; done)"
  # tests/**, docs/**, *.md never contribute a stem — same universal claim
  # DEFAULT_NO_RESTART_PATTERNS already establishes for the wide computation.
  set -f
  while IFS= read -r pyf; do
    [ -n "$pyf" ] || continue
    covered=0
    for pat in $DEFAULT_NO_RESTART_PATTERNS; do
      # shellcheck disable=SC2254  # deliberate glob match, not literal
      case "$pyf" in $pat) covered=1; break ;; esac
    done
    [ "$covered" -eq 1 ] || c_stems="$c_stems $(basename "$pyf" .py)"
  done <<< "$c_py"
  set +f

  for e in $adhoc_entries; do
    echo "$c_py" | grep -xF "$e" >/dev/null && return 0
    eb="$(basename "$e")"
    echo "$py_basenames" | grep -xF "$eb" >/dev/null && return 0
  done
  # ga-j9y2mt6.1: one set per entrypoint for all the stems (see Step 3), not one per pair
  for e in $adhoc_entries; do
    daemon_imports_any_stem "$RUNTIME_DIR/$e" "$c_stems" && return 0
    daemon_imports_any_stem_via_routes "$e" "$c_stems" && return 0
  done
  if [ -n "${c_tpls//[[:space:]]/}" ]; then
    for e in $adhoc_entries; do
      daemon_renders_changed_template "$e" "$c_tpls" && return 0
      if [ -n "$TEMPLATE_CLEAR_DETAIL" ]; then
        log_template_clear "$label" "narrowing window" "$e: $TEMPLATE_CLEAR_DETAIL"
      fi
    done
  fi
  return 1
}

# ga-n2jnsa: resolve the best AVAILABLE per-daemon starting point to walk
# from when looking for the most recent commit that touches <label>'s own
# closure — deliberately a LOOSER contract than the narrowing block's own
# override-validity check below (which requires the override to sit
# STRICTLY inside (PRE_DEPLOY_SHA, POST_DEPLOY_SHA], because narrowing only
# ever wants a NARROWER window). Here an override OLDER than PRE_DEPLOY_SHA
# is exactly the case worth walking from: it is the "stuck" signature this
# story exists to fix (rig-wide marker advanced past the label's own last-
# clean point, ga-49fwiw's unattributed-release path). Only two bars: the
# value must be a real commit, and it must be an ancestor of POST_DEPLOY_SHA
# (so base..POST is a well-formed range for `git rev-list` below). Falls
# back to PRE_DEPLOY_SHA — today's implicit walk-from point — whenever no
# override exists or it fails either bar, so a label with nothing recorded
# yet behaves exactly as before this fix.
ga0fawwr_freshness_base_sha() {  # ga0fawwr_freshness_base_sha <label> -> prints a sha
  local label="$1" override_sha
  override_sha="$(printf '%s\n' "$DAEMON_BASELINE_OVERRIDES" | awk -v l="$label" '$1==l{print $2; exit}')"
  if [ -n "$override_sha" ] \
     && git -C "$RUNTIME_DIR" cat-file -e "${override_sha}^{commit}" 2>/dev/null \
     && git -C "$RUNTIME_DIR" merge-base --is-ancestor "$override_sha" "$POST_DEPLOY_SHA" 2>/dev/null; then
    printf '%s' "$override_sha"
  else
    printf '%s' "$PRE_DEPLOY_SHA"
  fi
}

# ga-n2jnsa: the epoch of the MOST RECENT commit in (<base_sha>,
# POST_DEPLOY_SHA] whose changes actually hit <label>'s closure (reusing
# ga0fawwr_label_hits's exact hit-test, single-commit at a time, newest
# first via `git rev-list`) — the per-daemon replacement for "the tip of
# whatever window happens to be under examination this cycle" that
# already_fresh() used exclusively before this fix. Returns 1 (nothing
# printed) when the range is empty or no single commit in it hits the
# closure — the caller falls back to COMMIT_EPOCH, unchanged from today,
# rather than ever guessing. The epoch found here is always <= COMMIT_EPOCH
# (it names a commit at or before POST_DEPLOY_SHA), so swapping it in below
# can only ever ADD true-fresh detections relative to the old COMMIT_EPOCH-
# only comparison — the identical safety argument the COMMIT_EPOCH-vs-
# DEPLOY_EPOCH comment above already established.
# ga-maor6ab: the SHA of that commit (the epoch below is its commit time); the
# floor needs the sha too, to ask when it ARRIVED in the checkout.
ga0fawwr_daemon_closure_sha() {  # ga0fawwr_daemon_closure_sha <label> <base_sha> -> prints sha, or nothing (return 1)
  local label="$1" base_sha="$2" sha single_changed
  [ "$base_sha" != "$POST_DEPLOY_SHA" ] || return 1
  while IFS= read -r sha; do
    [ -n "$sha" ] || continue
    single_changed="$(git -C "$RUNTIME_DIR" diff --name-only "${sha}^" "$sha" 2>/dev/null || true)"
    if ga0fawwr_label_hits "$label" "$single_changed"; then
      printf '%s' "$sha"
      return 0
    fi
  done < <(git -C "$RUNTIME_DIR" rev-list "${base_sha}..${POST_DEPLOY_SHA}" 2>/dev/null)
  return 1
}

ga0fawwr_daemon_closure_epoch() {  # ga0fawwr_daemon_closure_epoch <label> <base_sha> -> prints epoch, or nothing (return 1)
  local label="$1" base_sha="$2" sha
  sha="$(ga0fawwr_daemon_closure_sha "$label" "$base_sha")" || return 1
  [ -n "$sha" ] || return 1
  git -C "$RUNTIME_DIR" show -s --format=%ct "$sha" 2>/dev/null
}

# ga-n2jnsa: already_fresh()'s per-daemon floor, or nothing when it cannot
# be determined (caller falls back to COMMIT_EPOCH — zero regression).
ga0fawwr_daemon_floor_epoch() {  # ga0fawwr_daemon_floor_epoch <label> -> prints epoch, or nothing (return 1)
  local label="$1" base_sha
  base_sha="$(ga0fawwr_freshness_base_sha "$label")"
  ga0fawwr_daemon_closure_epoch "$label" "$base_sha"
}

# ga-maor6ab: the same lookup, answering with the commit's SHA (ga0fawwr_daemon_floor_epoch's
# twin) so already_fresh() can ask when that commit reached the runtime checkout.
ga0fawwr_daemon_floor_sha() {  # ga0fawwr_daemon_floor_sha <label> -> prints sha, or nothing (return 1)
  local label="$1" base_sha
  base_sha="$(ga0fawwr_freshness_base_sha "$label")"
  ga0fawwr_daemon_closure_sha "$label" "$base_sha"
}

# ga-maor6ab (header point 27): unix epoch at which <sha> became reachable from
# $RUNTIME_DIR's HEAD — when the code actually landed in the checkout the daemons
# run from, as opposed to when its author committed it. Same contract as
# story-delivery.sh's runtime_arrival_epoch() (ga-c3oyk6, which floors ITS re-probe
# with it); this one lives here because daemon-refresh.sh runs as a separate process.
# Read from HEAD's reflog, newest first: the entries whose commit contains <sha> form
# the current "arrival run" and the answer is the OLDEST entry of that run.
#   found   -> ARRIVAL_EPOCH_OUT = the epoch, return 0
#   cannot  -> ARRIVAL_EPOCH_OUT empty, return 1 (not a git checkout, <sha> unknown to it, the
#              newest reflog entry does not contain <sha>, a timestamp that does not
#              parse, no reflog at all). NEVER read as "arrived long ago".
# Reaching the cap, or the end of the reflog, answers with the oldest run entry seen:
# later than the true arrival, so only ever the strict side for a freshness floor.
# Cached per sha (one reflog walk per sha per run, not per daemon), so the answer comes
# back in ARRIVAL_EPOCH_OUT, not on stdout: a $(...) call would lose the cache write.
ARRIVAL_CACHE=""
ARRIVAL_EPOCH_OUT=""
runtime_arrival_epoch() {  # runtime_arrival_epoch <sha> [<cap>] -> sets ARRIVAL_EPOCH_OUT, rc 0 | rc 1 (cannot tell)
  local sha="$1" cap="${2:-500}" n=0 arrival="" ent when hit
  ARRIVAL_EPOCH_OUT=""
  [ -n "$sha" ] && [ -n "$RUNTIME_DIR" ] || return 1
  hit="$(printf '%s\n' "$ARRIVAL_CACHE" | awk -v s="$sha" '$1==s{print $2; exit}')"
  if [ -n "$hit" ]; then
    [ "$hit" = "-" ] && return 1
    ARRIVAL_EPOCH_OUT="$hit"
    return 0
  fi
  if git -C "$RUNTIME_DIR" rev-parse --verify -q "${sha}^{commit}" >/dev/null 2>&1; then
    while IFS=' ' read -r ent when; do
      [ -n "$ent" ] || continue
      n=$((n + 1))
      [ "$n" -le "$cap" ] || break
      git -C "$RUNTIME_DIR" merge-base --is-ancestor "$sha" "$ent" 2>/dev/null || break
      when="${when//[^0-9]/}"   # HEAD@{1789875106} -> 1789875106 (no braces: bash 3.2)
      [ -n "$when" ] || { arrival=""; break; }
      arrival="$when"
    done < <(git -C "$RUNTIME_DIR" reflog show --date=unix --format='%H %gd' HEAD 2>/dev/null)
  fi
  ARRIVAL_CACHE="${ARRIVAL_CACHE}
$sha ${arrival:--}"
  [ -n "$arrival" ] || return 1
  ARRIVAL_EPOCH_OUT="$arrival"
}

if [ -n "${DAEMON_BASELINE_OVERRIDES// /}" ] && [ -n "${AFFECTED// /}" ]; then
  NARROWED_AFFECTED=""
  for label in $AFFECTED; do
    # never reconsider a static always-restart override — see comment above.
    case " $FORCE_RESTART_LABELS " in
      *" $label "*) NARROWED_AFFECTED="$NARROWED_AFFECTED $label"; continue ;;
    esac
    override_sha="$(printf '%s\n' "$DAEMON_BASELINE_OVERRIDES" | awk -v l="$label" '$1==l{print $2; exit}')"
    if [ -z "$override_sha" ] \
       || [ "$override_sha" = "$PRE_DEPLOY_SHA" ] \
       || ! git -C "$RUNTIME_DIR" cat-file -e "${override_sha}^{commit}" 2>/dev/null \
       || ! git -C "$RUNTIME_DIR" merge-base --is-ancestor "$override_sha" "$POST_DEPLOY_SHA" 2>/dev/null \
       || ! git -C "$RUNTIME_DIR" merge-base --is-ancestor "$PRE_DEPLOY_SHA" "$override_sha" 2>/dev/null; then
      # no usable, strictly-narrower override for this label (missing, equal
      # to the wide baseline already used above, unresolvable, or not
      # actually between PRE_DEPLOY_SHA and POST_DEPLOY_SHA in this rig's
      # real history — a rebase/force-push/wrong-rig value) — leave it in
      # AFFECTED untouched, exactly as before this fix.
      NARROWED_AFFECTED="$NARROWED_AFFECTED $label"
      continue
    fi
    if ! narrow_changed="$(ga0fawwr_narrow_changed "$override_sha")"; then
      # `git diff` itself failed against a sha that passed every check above
      # (real commit, correctly ordered) — a transient/environmental fault,
      # not evidence of anything. Unknown, so keep the label exactly as the
      # wide computation found it; never treat "could not check" as "checked
      # and clean".
      log "ga-0fawwr: could not compute the narrow changed-set for $label against override $override_sha (git diff failed) — leaving it in AFFECTED, unmodified."
      NARROWED_AFFECTED="$NARROWED_AFFECTED $label"
    elif ga0fawwr_label_hits "$label" "$narrow_changed"; then
      NARROWED_AFFECTED="$NARROWED_AFFECTED $label"
    else
      log "ga-0fawwr: $label downgraded out of AFFECTED — its own closure is clean since $override_sha (its individually-tracked last-clean point), even though the rig-wide window ($PRE_DEPLOY_SHA..$POST_DEPLOY_SHA) still intersects it via a DIFFERENT daemon's unresolved staleness."
    fi
  done
  AFFECTED="$(echo "$NARROWED_AFFECTED" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
fi

# ── ga-n2jnsa: widen AFFECTED back to include still-"stuck" per-daemon
# entries the wide window above no longer covers ──────────────────────────
# The narrowing block above (ga-0fawwr) can only ever REMOVE a label from
# AFFECTED; nothing until now could ever put one back. Once the rig-wide
# marker (PRE_DEPLOY_SHA) advances past the commit that originally caused a
# label's guarded/fresh-fail state (ga-49fwiw's unattributed-release path),
# the wide Step 3 computation above stops seeing that trigger commit at
# all, so the label never even reaches the narrowing block above — it just
# silently disappears from AFFECTED, from the wide list, and from
# consideration, with only its frozen .perdaemon record left behind
# ("<label> <sha> stuck", ga-7polxu) as evidence anything is still wrong.
#
# Re-adding it here means the per-label loop below examines it again this
# cycle exactly like any other AFFECTED label: already_fresh() (fixed below
# to use a per-daemon commit floor instead of the wide window's tip) then
# decides the actual outcome — still genuinely stale -> re-confirmed
# GUARDED/FRESH_FAIL (stays visible, ACEITE 1), already restarted since the
# real last-touching commit -> ALREADY_FRESH (clears on THIS sweep, ACEITE
# 1's "dentro de 1 varredura"). Nothing here decides that itself; it only
# ensures the label is examined at all. A widened-back label is not present
# in AFFECTED_OWN (Step 3's own-file check never ran for it this cycle), so
# classify_guarded() below files it under GUARDED_CLOSURE_ONLY by default —
# a minor severity-display nuance, not a correctness gap this bead is
# scoped to fix.
for ga_n2jnsa_stuck_label in $(printf '%s\n' "$DAEMON_BASELINE_OVERRIDES" | awk '$3=="stuck"{print $1}'); do
  case " $AFFECTED " in
    *" $ga_n2jnsa_stuck_label "*) continue ;;  # already covered this cycle
  esac
  case " $FORCE_RESTART_LABELS " in
    *" $ga_n2jnsa_stuck_label "*) continue ;;  # unrelated static-override path already handles this one
  esac
  AFFECTED="$AFFECTED $ga_n2jnsa_stuck_label"
  log "ga-n2jnsa: $ga_n2jnsa_stuck_label widened back into AFFECTED — .perdaemon records it 'stuck' but the wide window ($PRE_DEPLOY_SHA..$POST_DEPLOY_SHA) no longer reaches its trigger commit; re-examining this cycle instead of letting it silently drop out."
done
AFFECTED="$(echo "$AFFECTED" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"

# wa-flysp (header point 16): keep AFFECTED_OWN in lockstep with any
# per-daemon narrowing just above — a label downgraded OUT of AFFECTED (its
# own closure clean since its individually-tracked last-clean point) must
# never survive as "own file changed" either. A plain intersection against
# the now-final AFFECTED, correct whether or not the narrowing block above
# even ran (its own guard can skip it entirely when DAEMON_BASELINE_OVERRIDES/
# AFFECTED are empty — this is then a same-set no-op).
AFFECTED_OWN="$(for l in $AFFECTED_OWN; do case " $AFFECTED " in *" $l "*) echo "$l" ;; esac; done | tr '\n' ' ' | sed 's/ $//')"

if [ -z "${AFFECTED// /}" ]; then
  # ga-vmq1i: py/template files DID change but detection (a bounded entrypoint
  # + routes-hop scan — see the import-level/route-hop/template-level comments
  # above — ga-q617u added the routes hop, still not a full transitive
  # closure) tied them to no live daemon. That is NOT the same certainty as
  # "nothing daemon-relevant changed" (the earlier not_applicable emits) — it
  # may be a real non-issue, or it may be exactly the blind spot the
  # detection comments already flag.
  # Report not_verified so the caller never claims this was confirmed live.
  log "no running daemon is affected by the changed code — OK."
  emit OK "changed code touches no live daemon" not_verified
fi

# ── Step 4: restart (safe) / flag (sensitive) + verify freshness ──────────────
verify_fresh() {  # verify_fresh <label> -> 0 if a process started after DEPLOY_EPOCH
  local label="$1" waited=0 pid se
  while :; do
    pid="$(daemon_pid "$label")"
    if [ -n "$pid" ]; then
      se="$(pid_start_epoch "$pid" || echo 0)"
      if [ -n "$se" ] && [ "$se" -gt "$DEPLOY_EPOCH" ] 2>/dev/null; then
        log "verify $label: pid $pid started $se > deploy $DEPLOY_EPOCH — FRESH."
        return 0
      fi
    fi
    # bash sleep accepts fractional on macOS
    awk "BEGIN{exit !($waited < $VERIFY_TIMEOUT)}" || break
    sleep "$VERIFY_INTERVAL"
    waited="$(awk "BEGIN{print $waited + $VERIFY_INTERVAL}")"
  done
  log "verify $label: no process started after deploy within ${VERIFY_TIMEOUT}s — STALE."
  return 1
}

# ── ga-n3czl1 (header point 23) ───────────────────────────────────────────────
# (a) smoke_blocks_restart <label> -> 0 = BLOCK the restart, 1 = go ahead.
# Runs daemon-import-smoke.py on the label's own plist. Blocks ONLY on a clean FAIL
# (the entrypoint cannot import under its launchd launch): the label is recorded in
# SMOKE_FAIL and FRESH_FAIL and is left running its previous code. PASS and UNKNOWN
# both go ahead; UNKNOWN — including a missing script, a crashed python3, or output
# with no SMOKE= line — is logged as such and listed in SMOKE_UNKNOWN, because "the
# check did not run" must never read as "the check passed" (and must not read as
# "the code is broken" either: a helper problem would then hold every delivery).
# The verdict comes from the SMOKE= line, never from the exit code: an uncaught
# python error also exits 1.
smoke_blocks_restart() {  # smoke_blocks_restart <label>
  local label="$1" out verdict reason
  [ "$DRY_RUN" = "1" ] && return 1
  if [ ! -f "$DAEMON_SMOKE_SCRIPT" ]; then
    log "import smoke $label: UNKNOWN — $DAEMON_SMOKE_SCRIPT does not exist; restarting without it."
    SMOKE_UNKNOWN="$SMOKE_UNKNOWN $label"
    return 1
  fi
  out="$(DAEMON_SMOKE_TIMEOUT="$DAEMON_SMOKE_TIMEOUT" python3 -I "$DAEMON_SMOKE_SCRIPT" "$LAUNCH_AGENTS_DIR/$label.plist" 2>/dev/null)" || true
  verdict="$(printf '%s\n' "$out" | sed -n 's/^SMOKE=//p' | head -1)"
  reason="$(printf '%s\n' "$out" | sed -n 's/^SMOKE_REASON=//p' | head -1)"
  case "$verdict" in
    PASS)
      log "import smoke $label: PASS — $reason"
      return 1
      ;;
    FAIL)
      log "import smoke $label: FAIL — $reason — NOT restarting it; the running process keeps serving the previous code."
      printf '%s\n' "$out" | sed -n 's/^SMOKE_DETAIL=/[daemon-refresh]   /p' >&2
      SMOKE_FAIL="$SMOKE_FAIL $label"
      SMOKE_FAIL_NOTES="${SMOKE_FAIL_NOTES:+$SMOKE_FAIL_NOTES; }$label [${reason:0:220}]"
      FRESH_FAIL="$FRESH_FAIL $label"
      return 0
      ;;
    *)
      log "import smoke $label: UNKNOWN — ${reason:-no SMOKE= verdict from $DAEMON_SMOKE_SCRIPT} — restarting as before; the stability check after the restart is the backstop."
      SMOKE_UNKNOWN="$SMOKE_UNKNOWN $label"
      return 1
      ;;
  esac
}

# (b) STABILITY. note_restart_baseline <label> is called right after verify_fresh
# passed and records the pid and the time; verify_stable_all (after the label loop)
# then requires the SAME pid at +half and at +RESTART_STABLE_SECS. Two samples and
# not "same pid as at verify": `kickstart -k` has a known port-bind race (ga-l7n3v)
# where the first process dies once and its respawn is healthy, while a crash loop
# at launchd's 10 s respawn throttle changes the pid between any two samples 30 s
# apart (a daemon that dies less often than that is not caught — see header point
# 23). verify_fresh alone called every crash-loop respawn FRESH — that is the other
# half of ga-n3czl1.
note_restart_baseline() {  # note_restart_baseline <label>
  local label="$1" pid
  [ "$DRY_RUN" = "1" ] && return 0
  [ "$RESTART_STABLE_SECS" -gt 0 ] || return 0
  pid="$(daemon_pid "$label")"
  if [ -z "$pid" ]; then
    # verify_fresh saw a live, fresh pid moments ago; none now means it exited again.
    log "stability $label: no live pid right after it verified fresh — it exited again (crash loop?)."
    RESTART_UNSTABLE="$RESTART_UNSTABLE $label"
    FRESH_FAIL="$FRESH_FAIL $label"
    return 0
  fi
  echo "$pid $(date +%s)" > "$DISCO_DIR/stable.$label"
  STABLE_LABELS="$STABLE_LABELS $label"
}

# Sleep until an ABSOLUTE epoch (never negative), so a batch of restarts shares one
# window instead of stacking one per label.
sleep_until() {  # sleep_until <epoch>
  local target="$1" now
  now="$(date +%s)"
  if [ "$target" -gt "$now" ] 2>/dev/null; then sleep $(( target - now )); fi
  return 0
}

verify_stable_all() {
  local label s_pid s_epoch half p_mid p_end
  [ -n "${STABLE_LABELS// /}" ] || return 0
  half=$(( RESTART_STABLE_SECS / 2 ))
  log "stability: watching${STABLE_LABELS} — same pid required at +${half}s and +${RESTART_STABLE_SECS}s after each verified restart."
  for label in $STABLE_LABELS; do
    s_pid=""; s_epoch=""
    read -r s_pid s_epoch < "$DISCO_DIR/stable.$label" 2>/dev/null || true
    case "$s_epoch" in
      ''|*[!0-9]*) log "WARN: stability baseline for $label is unreadable — skipping its check (not counted as stable, not counted as unstable)."; continue ;;
    esac
    sleep_until $(( s_epoch + half ))
    daemon_pid "$label" > "$DISCO_DIR/stable-mid.$label"
  done
  for label in $STABLE_LABELS; do
    [ -f "$DISCO_DIR/stable-mid.$label" ] || continue
    read -r s_pid s_epoch < "$DISCO_DIR/stable.$label" 2>/dev/null || true
    sleep_until $(( s_epoch + RESTART_STABLE_SECS ))
    p_mid="$(cat "$DISCO_DIR/stable-mid.$label")"
    p_end="$(daemon_pid "$label")"
    if [ -n "$p_end" ] && [ "$p_end" = "$p_mid" ]; then
      if [ "$p_end" = "$s_pid" ]; then
        log "stability $label: pid $p_end held for ${RESTART_STABLE_SECS}s — STABLE."
      else
        log "stability $label: STABLE on pid $p_end for the last $(( RESTART_STABLE_SECS - half ))s, but the pid changed once since the verified restart (was $s_pid) — consistent with the kickstart -k bind race, not a crash loop."
      fi
    else
      log "stability $label: NOT STABLE — pid ${s_pid:-<none>} at verify, ${p_mid:-<none>} at +${half}s, ${p_end:-<none>} at +${RESTART_STABLE_SECS}s (changed or gone: crash loop?)."
      RESTART_UNSTABLE="$RESTART_UNSTABLE $label"
      FRESH_FAIL="$FRESH_FAIL $label"
    fi
  done
}

# already_fresh <label> (ga-j3j6s; refined ga-puq8z, tiered gate-fix-2) -> 0
# if the CURRENTLY-live process already started after the code was COMMITTED
# (COMMIT_EPOCH, computed above from POST_DEPLOY_SHA) — a ONE-SHOT snapshot
# check (no wait/retry loop, unlike verify_fresh()): we are not waiting for a
# restart WE are about to perform, we are asking whether one already happened
# via some other path. Deliberately COMMIT_EPOCH, not DEPLOY_EPOCH alone:
# DEPLOY_EPOCH is "now" from THIS check's own point of view, so a restart that
# already happened via another path is — by construction — always BEFORE it;
# requiring pid-start > DEPLOY_EPOCH made this check nearly impossible to
# satisfy and produced exactly the false positives ga-puq8z measured (see the
# COMMIT_EPOCH comment above).
# gate-fix-2 (gate_run=ga-9a45d, Reviewer-1 FAIL): a pid-start in
# (COMMIT_EPOCH, DEPLOY_EPOCH] is NOT the same evidentiary weight as one past
# DEPLOY_EPOCH. verify_fresh() confirms a restart THIS script itself just
# performed, so DEPLOY_EPOCH is a hard floor for it; already_fresh() infers a
# restart that happened somewhere else, and a launchd KeepAlive respawn of a
# crashed daemon can land in that gap while the checkout is still pre-commit
# code — a real correlation, not proof. So this sets the global AFR_TIER on a
# match: "verified" when pid-start is ALSO past DEPLOY_EPOCH (the identical
# bar verify_fresh() clears — a genuine positive confirmation), else
# "not_verified" (a commit-vs-check-time correlation only). Callers fold
# AFR_TIER into the emitted PROOF — see ALREADY_FRESH_PROOF above — never
# assume verified outright. See header point 7 for why a file-mtime
# comparison would be a different (and misleading) alternative.
already_fresh() {  # already_fresh <label> -> 0/1; sets AFR_TIER on a 0 return
  local label="$1" pid se floor_epoch floor_sha arrival_epoch
  pid="$(daemon_pid "$label")"
  [ -n "$pid" ] || return 1
  se="$(pid_start_epoch "$pid" || echo 0)"
  # ga-n2jnsa: prefer the per-daemon closure-touching commit's epoch over
  # COMMIT_EPOCH (the tip of whatever window this cycle happens to examine)
  # — see ga0fawwr_daemon_closure_epoch above for why this can only ever
  # ADD true-fresh detections, never mask a real one. Falls back to
  # COMMIT_EPOCH, unchanged from before this fix, whenever the per-daemon
  # epoch cannot be determined (no AFFECTED context, no resolvable range).
  # ga-maor6ab: ONE walk answers both the floor epoch and the floor sha (this used to call
  # ga0fawwr_daemon_floor_epoch, which does the same walk and keeps only the epoch).
  floor_sha="$(ga0fawwr_daemon_floor_sha "$label" 2>/dev/null)"
  floor_epoch=""
  [ -n "$floor_sha" ] && floor_epoch="$(git -C "$RUNTIME_DIR" show -s --format=%ct "$floor_sha" 2>/dev/null)"
  case "$floor_epoch" in ''|*[!0-9]*) floor_epoch="$COMMIT_EPOCH" ;; esac
  [ -n "$se" ] && [ "$se" -gt "$floor_epoch" ] 2>/dev/null || return 1
  # ga-maor6ab (header point 27): the commit time is when the code was WRITTEN; a process
  # that started between that and the moment the code reached the checkout ran the OLD
  # code. Raise the floor to the arrival of the same commit in $RUNTIME_DIR's HEAD reflog.
  # vazio -> n/a (a floor sha always resolves: it falls back to POST_DEPLOY_SHA);
  # falhou/ilegivel -> NOT claimed fresh (return 1), the guarded/safe path decides.
  [ -n "$floor_sha" ] || floor_sha="$POST_DEPLOY_SHA"
  if runtime_arrival_epoch "$floor_sha" && [ -n "$ARRIVAL_EPOCH_OUT" ]; then
    arrival_epoch="$ARRIVAL_EPOCH_OUT"
    if [ "$se" -le "$arrival_epoch" ] 2>/dev/null; then
      log "$label: current process started ($se) after the commit ($floor_epoch) but NOT after the code reached the runtime checkout ($arrival_epoch, HEAD reflog) — it can only be running the previous code; NOT already fresh (ga-maor6ab)."
      return 1
    fi
  else
    log "$label: cannot tell when commit $floor_sha reached the runtime checkout (HEAD reflog unreadable or does not contain it) — NOT claiming already fresh from the commit time alone (ga-maor6ab)."
    return 1
  fi
  if [ "$se" -gt "$DEPLOY_EPOCH" ] 2>/dev/null; then
    AFR_TIER="verified"
  else
    AFR_TIER="not_verified"
  fi
  return 0
}

# wa-flysp (header point 16): partitions a label just added to GUARDED into
# GUARDED_OWN (its own file/template is in the diff) or GUARDED_CLOSURE_ONLY
# (reached only via a transitively-changed import/route-hop/JSON-closure
# member) — using AFFECTED_OWN, computed once at Step 3 above. A tiny wrapper
# so the three call sites below (drain-guard-refused, no-drain-configured,
# safe-guard-refused) stay one line each instead of repeating the case match.
classify_guarded() {  # classify_guarded <label>
  case " $AFFECTED_OWN " in
    *" $1 "*) GUARDED_OWN="$GUARDED_OWN $1" ;;
    *) GUARDED_CLOSURE_ONLY="$GUARDED_CLOSURE_ONLY $1" ;;
  esac
  # (ga-abofl6, header point 20) a FOURTH, independent split — orthogonal to
  # the OWN/CLOSURE_ONLY partition above, same convention as GUARDED_SYMBOL_*
  # below: never a subdivision of either bucket, just an additional fact.
  case " $AFFECTED_RIG_DETECTOR " in
    *" $1 "*) GUARDED_RIG_DETECTOR="$GUARDED_RIG_DETECTOR $1" ;;
  esac
}

# ga-4oh2r6, replacing the ga-8q1ulq per-label symbol_reachability_for(): does
# <label>'s entrypoint call graph reach a symbol that changed in
# [$SYMREACH_BEFORE, $SYMREACH_AFTER]? Same closure resolution as before
# (json_covers_entry/json_closure_for_entry, or the ad-hoc CHANGED_PY
# fallback) — this function ONLY builds one JSON manifest entry now, it no
# longer invokes the calculator itself. The invocation moved to ONE call for
# the WHOLE GUARDED batch (see the loop below) because 17 separate `timeout
# N python3 compute_symbol_reachability.py ...` subprocesses, one per
# daemon, blew both the per-daemon and total budgets in production 18/09
# (story-delivery.log:120141-120158, 6 timeouts + 11 skipped = 17/17 NÃO
# CALCULADO) — closures in the real rig run 130-211 files each with ~86%
# overlap between daemons (2517 summed paths, 340 distinct), and each
# separate invocation re-fetched + re-parsed every file from scratch with no
# sharing across daemons. compute_symbol_reachability.py's own --batch mode
# (wa-zqyi4, companion bead, same "consult the rig, don't vendor a second
# copy" choice this function's docstring already established) now does that
# work ONCE per run with a shared cache, and this function's only job is to
# describe what the batch needs to know about <label>.
#
# Prints nothing and returns 1 when no entrypoint resolved (a
# FORCE_RESTART_LABELS entry, points 5/16: Step 2 never found a file to
# point the AST parser at) — the caller degrades that label straight to
# NÃO CALCULADO without adding it to the manifest at all, same tri-state
# honesty as before (unknown, never folded into "no evidence").
symbol_reachability_manifest_entry() {  # symbol_reachability_manifest_entry <label>
  local label="$1" entries entry e c closures=()
  entries="$(cat "$DISCO_DIR/$label" 2>/dev/null || true)"
  entry=""
  for e in $entries; do entry="$e"; break; done
  if [ -z "$entry" ]; then
    return 1
  fi

  for e in $entries; do
    [ "$e" = "$entry" ] && continue
    closures+=("$e")
  done
  if json_covers_entry "$entry"; then
    while IFS= read -r c; do
      [ -n "$c" ] && closures+=("$c")
    done < <(json_closure_for_entry "$entry")
  else
    # ad-hoc tier (header point 17): no deploy_deps.json closure for this
    # entrypoint. Coarser fallback — the full changed-.py set, not just what
    # this label actually imports — deliberately, rather than threading a
    # new per-label "which changed file triggered this" tracker through
    # Step 3's exactly-tuned ad-hoc branches (a fully independent, read-only
    # addition, same boundary point 16 already established for AFFECTED_OWN).
    while IFS= read -r c; do
      [ -n "$c" ] && closures+=("$c")
    done < <(printf '%s\n' "$CHANGED_PY")
  fi

  python3 -c '
import json, sys
label, entry = sys.argv[1], sys.argv[2]
closure = sys.argv[3:]
print(json.dumps({"label": label, "entrypoint": entry, "closure": closure}))
' "$label" "$entry" "${closures[@]}"
}

# SELFTEST-EXTRACT daemon-refresh-label-loop: BEGIN (ga-95lo9b) — evaluated
# standalone by daemon-refresh-already-fresh-safe.selftest.sh against stubbed
# daemon_pid/already_fresh/is_sensitive/policy_says_sensitive/
# guard_allows_restart/verify_fresh/classify_guarded/log, real bash control
# flow otherwise. Keep this loop's body free of anything that would not
# survive a bare `eval` (no local declarations at this scope, no early
# `return` — `continue`/`break` only).
for label in $AFFECTED; do
  # Only refresh LONG-LIVED daemons that are running RIGHT NOW (have a live PID).
  # A discovered job with no current PID is a scheduled/one-shot agent (e.g. a
  # daily scraper) or an already-down daemon — kickstarting it would wrongly
  # TRIGGER the job, not "refresh" it, and there is no running stale process to
  # fix. This is precisely the bug's domain: a long-lived process already running
  # stale code. Skip the rest.
  if [ -z "$(daemon_pid "$label")" ]; then
    log "AFFECTED $label is not currently running (scheduled/one-shot or down) — not a dormant-running-daemon; skipping refresh."
    AFFECTED_NOT_RUNNING="$AFFECTED_NOT_RUNNING $label"
    continue
  fi
  # ga-95lo9b: already_fresh() used to be consulted ONLY on the SENSITIVE
  # branch below — a SAFE daemon (deploy_restart-listed but not sensitive,
  # e.g. com.urblink.inbound-sweep) had NO freshness short-circuit at all and
  # went straight to guard_allows_restart() every cycle. For a daemon whose
  # restart_guard_scripts entry refuses based on SCHEDULE STATE (busy mid-
  # sweep) rather than code staleness — inbound_sweep's own
  # restart_guard_scripts comment in restart_policy.yaml names this exact
  # daemon-refresh.sh behavior as a known, out-of-WA's-scope bug — that guard
  # refusal repeats on nearly every cycle regardless of whether the process
  # already restarted onto fresh code via some other path (verified live:
  # ga-95lo9b, a guarded-restart-verified process at 06:08 was still
  # re-flagged NEEDS_GUARDED_RESTART at 06:55-07:05 because this check was
  # never reached for it). Hoisted here so EVERY AFFECTED+running label gets
  # the same floor-epoch proof before either restart path — this can only
  # ever ADD true-fresh detections (same safety argument point 7's own
  # SENSITIVE-only version already established), never mask a real stale
  # daemon: a label that fails this check falls through to the SENSITIVE/SAFE
  # branches exactly as before this change.
  if already_fresh "$label"; then
    if [ "$AFR_TIER" = "verified" ]; then
      log "$label: current process started after DEPLOY_EPOCH ($DEPLOY_EPOCH) via some other restart path — same bar verify_fresh() uses; positively confirmed fresh, not flagging for guarded restart (ga-j3j6s; ga-95lo9b widened this off the SENSITIVE-only path)."
    else
      log "$label: current process started after this code was committed (COMMIT_EPOCH=$COMMIT_EPOCH) but not after DEPLOY_EPOCH ($DEPLOY_EPOCH) — plausibly already running the new code via some other restart path; not flagging for guarded restart, but this is a correlation, not proof (PROOF=not_verified — ga-j3j6s, confidence corrected gate-fix-2; ga-95lo9b widened this off the SENSITIVE-only path)."
      ALREADY_FRESH_PROOF="not_verified"
    fi
    ALREADY_FRESH="$ALREADY_FRESH $label"
    continue
  fi
  if is_sensitive "$label" || policy_says_sensitive "$label"; then
    sani="${label//[^A-Za-z0-9_]/_}"
    drain_var="DRAIN_CMD_${sani}"
    drain="${!drain_var:-}"
    if [ -n "$drain" ]; then
      if ! guard_allows_restart "$label"; then
        log "SENSITIVE $label: guard refused — NOT draining/restarting; flagged for guarded restart."
        GUARDED="$GUARDED $label"
        classify_guarded "$label"
        continue
      fi
      # ga-n3czl1: smoke BEFORE the drain — never pause a sensitive daemon's
      # intake only to find out its new code cannot start.
      if smoke_blocks_restart "$label"; then
        continue
      fi
      log "SENSITIVE $label: draining via \$$drain_var then restarting (guarded path)."
      if [ "$DRY_RUN" != "1" ]; then
        eval "$drain" >&2 2>&1 || log "WARN: drain command for $label failed (rc=$?) — continuing to restart."
        $LAUNCHCTL_BIN kickstart -k "gui/$(id -u)/$label" 2>/dev/null \
          || $LAUNCHCTL_BIN kickstart "$label" 2>/dev/null \
          || log "WARN: kickstart failed for $label"
        RESTARTED="$RESTARTED $label"
        if ! verify_fresh "$label"; then
          FRESH_FAIL="$FRESH_FAIL $label"
        else
          note_restart_baseline "$label"
        fi
      else
        WOULD_RESTART="$WOULD_RESTART $label"
      fi
    else
      log "SENSITIVE $label: NO drain path configured — NOT auto-bounced; flagged for guarded restart."
      GUARDED="$GUARDED $label"
      classify_guarded "$label"
    fi
    continue
  fi

  # SAFE (read-only dashboard etc.): consult any configured guard (ga-ylr2m),
  # then kickstart -k + verify freshness.
  if ! guard_allows_restart "$label"; then
    log "SAFE $label: guard refused — NOT auto-bounced; flagged for guarded restart."
    GUARDED="$GUARDED $label"
    classify_guarded "$label"
    continue
  fi
  # ga-n3czl1: refuse to bounce a daemon whose merged code cannot import.
  if smoke_blocks_restart "$label"; then
    continue
  fi
  log "SAFE $label: kickstart -k + verify fresh."
  if [ "$DRY_RUN" != "1" ]; then
    $LAUNCHCTL_BIN kickstart -k "gui/$(id -u)/$label" 2>/dev/null \
      || $LAUNCHCTL_BIN kickstart "$label" 2>/dev/null \
      || log "WARN: kickstart failed for $label (label wrong or not loaded?)"
    RESTARTED="$RESTARTED $label"
    if ! verify_fresh "$label"; then
      FRESH_FAIL="$FRESH_FAIL $label"
    else
      note_restart_baseline "$label"
    fi
  else
    WOULD_RESTART="$WOULD_RESTART $label"
  fi
done
# SELFTEST-EXTRACT daemon-refresh-label-loop: END

# ga-n3czl1 (header point 23, part b): one shared window for every label restarted above.
verify_stable_all

RESTARTED="$(echo "$RESTARTED" | tr ' ' '\n' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
FRESH_FAIL="$(echo "$FRESH_FAIL" | tr ' ' '\n' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
SMOKE_FAIL="$(echo "$SMOKE_FAIL" | tr ' ' '\n' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
SMOKE_UNKNOWN="$(echo "$SMOKE_UNKNOWN" | tr ' ' '\n' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
RESTART_UNSTABLE="$(echo "$RESTART_UNSTABLE" | tr ' ' '\n' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
GUARDED="$(echo "$GUARDED" | tr ' ' '\n' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
GUARDED_OWN="$(echo "$GUARDED_OWN" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
GUARDED_CLOSURE_ONLY="$(echo "$GUARDED_CLOSURE_ONLY" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
GUARDED_RIG_DETECTOR="$(echo "$GUARDED_RIG_DETECTOR" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
ALREADY_FRESH="$(echo "$ALREADY_FRESH" | tr ' ' '\n' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"
WOULD_RESTART="$(echo "$WOULD_RESTART" | tr ' ' '\n' | grep -v '^$' | tr '\n' ' ' | sed 's/ $//')"

# ── Step 5: verdict ───────────────────────────────────────────────────────────
if [ -n "${FRESH_FAIL// /}" ]; then
  # ga-n3czl1: FRESH_FAIL has three causes and the reader's next move differs for
  # each — never restarted (new code cannot import), restarted but did not stay up
  # (crash loop), restarted but never fresh (the original meaning). With only the
  # last one the wording is exactly what it was before.
  VF_STALE=""
  for vf_l in $FRESH_FAIL; do
    case " $SMOKE_FAIL $RESTART_UNSTABLE " in *" $vf_l "*) ;; *) VF_STALE="$VF_STALE $vf_l" ;; esac
  done
  VF_REASON=""
  [ -n "${VF_STALE// /}" ] && VF_REASON="restarted daemon(s) did not come up fresh:${VF_STALE}"
  if [ -n "${SMOKE_FAIL// /}" ]; then
    VF_REASON="${VF_REASON:+$VF_REASON || }import smoke FAILED, so these daemon(s) were NOT restarted (the running process keeps serving the previous code; the merged code cannot import under the daemon's own launchd launch): ${SMOKE_FAIL_NOTES}"
  fi
  if [ -n "${RESTART_UNSTABLE// /}" ]; then
    VF_REASON="${VF_REASON:+$VF_REASON || }restarted daemon(s) did not STAY up for ${RESTART_STABLE_SECS}s (pid changed or exited — crash loop?):${RESTART_UNSTABLE}"
  fi
  emit VERIFY_FAILED "$VF_REASON" not_verified
elif [ -n "${GUARDED// /}" ]; then
  # ga-puq8z ACEITE 2: affected-daemon detection above (Step 3) is a bounded
  # (entrypoint + routes-hop, ga-q617u) import/template-closure match, not a
  # proof that the daemon's live code path actually reaches the changed
  # symbols — say so here rather than asserting staleness outright, so a
  # human evaluating this hold knows a LISTED daemon can be a false positive
  # and checks pid-start vs. commit time before acting.
  # ga-q617u: the message used to stop there, warning only about the
  # false-positive half. It said nothing about the other direction — the
  # list itself can be INCOMPLETE, because this is still not a full
  # transitive closure (only entrypoint-direct + one routes/*.py hop). Real
  # incident: the one daemon that actually reached the changed symbol two
  # hops away was silently absent from a GUARDED list that named two
  # unrelated daemons instead, and the message gave no hint anything might
  # be missing — a reader had no reason to doubt the list was complete.
  #
  # ga-9lug2k: that false-negative half is no longer true for a rig where
  # deploy_deps.json covers every entrypoint this run considered — measured
  # live for whatsapp_automation (75/75, regenerated 2026-09-16) — and
  # repeating "verify by hand, may be incomplete" on a closure that already
  # IS complete just re-teaches a reader to distrust a list that has already
  # closed the gap it's warning about. Assert completeness only when
  # TOTAL_ENTRY_COUNT/JSON_COVERED_ENTRY_COUNT (Step 3's own per-entry tally,
  # never guessed) actually prove it for THIS run; fall back to the original
  # conservative wording the instant they don't (no deploy_deps.json,
  # unparseable JSON — WARN case above, or partial coverage). Even when
  # asserted, two risks stay real regardless of JSON coverage: the JSON
  # itself going stale (hence the regen date), and TEMPLATE/asset
  # reachability, a structurally separate mechanism this closure does not
  # track (header point 14) — "full closure" here means imports only.
  # wa-flysp (header point 16): rank GUARDED before either REASON branch
  # below — own-file-changed FIRST (the actionable half: the deployer should
  # have restarted these and didn't), closure-only SECOND (known noise, same
  # caveat as always). Renders a section even when the OTHER bucket is empty
  # — a GUARDED list that is 100% closure-only must still show a
  # CLOSURE-ONLY header, not silently vanish (mirrors the exact bug
  # whatsapp_automation's own daemon_refresh_advisory.py::render_advisory()
  # was fixed for, delivered wa-th4b1 — see its step5-ranking selftest).
  NGR_RANKED=""
  if [ -n "${GUARDED_OWN// /}" ]; then
    NGR_RANKED="${NGR_RANKED} || OWN-FILE-CHANGED ($(echo "$GUARDED_OWN" | wc -w | tr -d ' ')) -- its own entrypoint/template is in THIS diff, the deployer should have restarted these and didn't, restart THESE first:${GUARDED_OWN}"
    # ga-0bw1ic (gate FAIL 2): the sentence above reads as fact. For a label whose
    # OWN class rests only on a template matched by file NAME it is a guess, and
    # the line must say so — the qualifier is appended, never substituted, so the
    # sentence every existing reader and test already matches stays as it was.
    ngr_own_name=""
    for ngr_l in $GUARDED_OWN; do
      case " ${OWN_TEMPLATE_BY_NAME:-} " in *" $ngr_l "*) ngr_own_name="$ngr_own_name $ngr_l" ;; esac
    done
    if [ -n "${ngr_own_name// /}" ]; then
      NGR_RANKED="${NGR_RANKED} (of those, ONLY a template matched BY FILE NAME puts these in this group -- a same-named file this daemon may never load, not proof its own file changed; check before treating as own-file-changed:${ngr_own_name})"
    fi
  fi
  if [ -n "${GUARDED_CLOSURE_ONLY// /}" ]; then
    NGR_RANKED="${NGR_RANKED} || CLOSURE-ONLY ($(echo "$GUARDED_CLOSURE_ONLY" | wc -w | tr -d ' ')) -- only imports something that changed, its own code is untouched (known noise -- verify reachability by hand before restarting):${GUARDED_CLOSURE_ONLY}"
  fi
  # ga-8q1ulq (header point 17), batched by ga-4oh2r6: a THIRD, independent
  # ranking pass — symbol (not file) level — only when the rig has the
  # calculator, only up to the time budget below. Rendered AFTER the
  # point-16 sections above, never instead of them. Lazy on purpose: this
  # is the single most expensive thing this script does, so it only ever
  # runs on a batch that is actually about to render a NEEDS_GUARDED_RESTART
  # halt.
  #
  # ga-4oh2r6: ONE python3 invocation for the whole GUARDED batch, not one
  # per label. The prior per-label loop called compute_symbol_reachability.py
  # as a fresh subprocess per daemon, each re-fetching+re-parsing every file
  # in its own closure from scratch — measured blowing both the 5s-per-daemon
  # and 30s-total budgets on 17/17 daemons the same day this feature shipped
  # (story-delivery.log:120141-120158). The rig's --batch mode (wa-zqyi4)
  # shares one (ref,path) cache across every daemon in the run instead;
  # measured on the real repro window (979f89533..d5383b04b, 17 daemons):
  # ~3-5s total, down from timing out at 30s on roughly half of repeated
  # runs under this machine's real load. SYMBOL_REACHABILITY_TIMEOUT (the
  # old PER-DAEMON bound) no longer applies to anything — there is only one
  # process now, bounded by SYMBOL_REACHABILITY_TOTAL_TIMEOUT below.
  if [ -f "$SYMBOL_SCRIPT" ]; then
    SYMREACH_BEFORE="$PRE_DEPLOY_SHA"; SYMREACH_AFTER="$POST_DEPLOY_SHA"
    # Prefer this bead's own attribution range over the wider deploy window
    # when it's available and trustworthy — same ancestor-guard chain
    # ga-agracx already established (point 14) for the same reason: a
    # narrower, more relevant diff makes for a more precise answer.
    if [ -n "$BEAD_MERGE_PRE_SHA" ] && [ -n "$BEAD_MERGE_SHA" ] \
       && [ "$BEAD_MERGE_PRE_SHA" != "$BEAD_MERGE_SHA" ] \
       && git -C "$RUNTIME_DIR" rev-parse --verify -q "$BEAD_MERGE_PRE_SHA" >/dev/null 2>&1 \
       && git -C "$RUNTIME_DIR" rev-parse --verify -q "$BEAD_MERGE_SHA" >/dev/null 2>&1 \
       && git -C "$RUNTIME_DIR" merge-base --is-ancestor "$BEAD_MERGE_PRE_SHA" "$BEAD_MERGE_SHA" 2>/dev/null; then
      SYMREACH_BEFORE="$BEAD_MERGE_PRE_SHA"; SYMREACH_AFTER="$BEAD_MERGE_SHA"
    fi

    if [ "$SYMBOL_REACHABILITY_TOTAL_TIMEOUT" -le 0 ] 2>/dev/null; then
      # `timeout 0 cmd` is NOT "time out instantly" -- coreutils treats a
      # 0 duration as no bound at all (verified live: `timeout 0 sleep 5`
      # runs sleep to completion, exit 0). The old per-label loop's own
      # SECONDS-based budget check degraded every label without ever
      # invoking the calculator once TOTAL_TIMEOUT was 0 from the start;
      # this explicit pre-check preserves that exact behavior instead of
      # relying on `timeout`'s ambiguous zero-duration semantics.
      log "symbol-reachability: SYMBOL_REACHABILITY_TOTAL_TIMEOUT is $SYMBOL_REACHABILITY_TOTAL_TIMEOUT -- skipping the batch calculator entirely, all GUARDED labels NÃO CALCULADO."
      for label in $GUARDED; do
        GUARDED_SYMBOL_NOT_COMPUTED="$GUARDED_SYMBOL_NOT_COMPUTED $label"
      done
    else
      # ga-29uvkf: the manifest lives in $DISCO_DIR (private mktemp -d dir,
      # removed by the EXIT trap above), NOT in its own `mktemp` file. The
      # previous `mktemp "$TMPDIR/daemon-refresh-symreach.XXXXXX.json"` put a
      # suffix after the X's, and BSD/macOS mktemp only substitutes TRAILING
      # X's: it created the LITERAL path "...symreach.XXXXXX.json" and, once a
      # killed run left that file behind, failed with "File exists" on every
      # run after it. SR_MANIFEST was then "", the batch calculator got
      # `--batch ""`, and every GUARDED verdict silently degraded to
      # NÃO CALCULADO (measured 29-30/09: 29 red checks in daemon-refresh.test.sh
      # T62-T81, and the same "line N: : No such file" in story-delivery.log).
      SR_MANIFEST="$DISCO_DIR/symreach-manifest.json"
      {
        printf '{"entries": ['
        SR_FIRST=1
        for label in $GUARDED; do
          SR_LINE="$(symbol_reachability_manifest_entry "$label")" || {
            # No resolved entrypoint (FORCE_RESTART_LABELS, points 5/16) --
            # never in the manifest at all, straight to NÃO CALCULADO.
            GUARDED_SYMBOL_NOT_COMPUTED="$GUARDED_SYMBOL_NOT_COMPUTED $label"
            log "symbol-reachability $label: no resolved entrypoint — NÃO CALCULADO, ranking unaffected."
            continue
          }
          [ "$SR_FIRST" -eq 0 ] && printf ','
          printf '%s' "$SR_LINE"
          SR_FIRST=0
        done
        printf ']}'
      } > "$SR_MANIFEST"

      SR_OUT="$(timeout "$SYMBOL_REACHABILITY_TOTAL_TIMEOUT" python3 "$SYMBOL_SCRIPT" \
                  --batch "$SR_MANIFEST" --before "$SYMREACH_BEFORE" --after "$SYMREACH_AFTER" 2>/dev/null)"
      SR_RC=$?
      rm -f "$SR_MANIFEST"
      if [ "$SR_RC" -ne 0 ]; then
        log "symbol-reachability: batch invocation did not complete (exit $SR_RC, timeout=${SYMBOL_REACHABILITY_TOTAL_TIMEOUT}s) — any label with no JSONL line below is NÃO CALCULADO (partial output, if any, is still honored: compute_symbol_reachability.py flushes each entry as it completes, so a mid-batch kill only loses the entries that hadn't finished yet)."
      fi

      # ONE python3 pass classifies every label from the JSONL output --
      # never a per-label subprocess just to look up its own line. A label
      # absent from SR_OUT entirely (killed mid-batch, or never made it
      # into the manifest above) falls through every branch below and is
      # classified NOT_COMPUTED by the shell loop that follows, same
      # tri-state honesty as the old per-label timeout: an unanswered
      # question, never a negative answer.
      SR_CLASSIFY="$(printf '%s\n' "$SR_OUT" | python3 -c '
import json, re, sys
# ga-j3lh6p (header point 19): reaches=false is NOT always "analysed cleanly,
# found no path". The calculator also returns it for an unparseable or absent
# ENTRYPOINT (reaches=False por padrao seguro / nao da pra avaliar) and after
# DROPPING a closure file whose structural diff failed (a possible false
# negative). This is the ONE warning that leaves the answer trustworthy: a
# CLOSURE file absent at --after (added by a commit later than the range, or
# deleted) - nothing else about the analysis is affected. The separator before
# "ignorado" is an em dash in the calculator wording; it is matched as any single
# character so this Python stays pure ASCII (it runs under launchd with a
# minimal locale) and needs no escape.
BENIGN = re.compile(r"^.+: ausente em --after \([^)]*\) . ignorado$")
confirmed, no_evidence = [], []
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        d = json.loads(line)
    except Exception:
        continue
    label = d.get("label")
    if not label:
        continue
    r = d.get("reaches")
    if r is True:
        confirmed.append(label)
    elif r is False:
        w = d.get("warnings")
        if isinstance(w, list) and all(isinstance(x, str) and BENIGN.match(x) for x in w):
            no_evidence.append(label)
        # else: reaches=false but the analysis was partial or could not run, or
        # this calculator predates the warnings field. NOT a negative answer:
        # appended to neither list, so the shell loop below files it under
        # NOT_COMPUTED (an unevaluated label is never no-evidence).
    # r is anything else (missing/null) -> not appended to either list;
    # the shell loop below defaults an unmatched label to NOT_COMPUTED.
print(" ".join(confirmed))
print(" ".join(no_evidence))
' 2>/dev/null)"
      SR_CONFIRMED_RAW=" $(printf '%s\n' "$SR_CLASSIFY" | sed -n '1p') "
      SR_NO_EVIDENCE_RAW=" $(printf '%s\n' "$SR_CLASSIFY" | sed -n '2p') "

      for label in $GUARDED; do
        case "$SR_CONFIRMED_RAW" in
          *" $label "*)
            GUARDED_SYMBOL_CONFIRMED="$GUARDED_SYMBOL_CONFIRMED $label"
            log "symbol-reachability $label: CONFIRMED."
            continue
            ;;
        esac
        case "$SR_NO_EVIDENCE_RAW" in
          *" $label "*)
            GUARDED_SYMBOL_NO_EVIDENCE="$GUARDED_SYMBOL_NO_EVIDENCE $label"
            continue
            ;;
        esac
        # Not in either list: either it was already routed to NOT_COMPUTED
        # above (no resolved entrypoint), in which case it's already there
        # and this is a harmless re-add (dedup'd by the sort -u below), or
        # its JSONL line never arrived (batch timeout/crash mid-run).
        GUARDED_SYMBOL_NOT_COMPUTED="$GUARDED_SYMBOL_NOT_COMPUTED $label"
      done
    fi
    GUARDED_SYMBOL_CONFIRMED="$(echo "$GUARDED_SYMBOL_CONFIRMED" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
    GUARDED_SYMBOL_NO_EVIDENCE="$(echo "$GUARDED_SYMBOL_NO_EVIDENCE" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
    GUARDED_SYMBOL_NOT_COMPUTED="$(echo "$GUARDED_SYMBOL_NOT_COMPUTED" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
    # ga-j3lh6p (header point 19): the GUARDED subset that is BOTH locked against
    # automation (restart_policy.yaml notify_only_locked) AND cleanly classified
    # no-evidence. Only ever drawn FROM GUARDED_SYMBOL_NO_EVIDENCE, which is
    # itself a subset of GUARDED — so a label can never be named here that the
    # consumer was not already holding. Annotation only: VERDICT and GUARDED are
    # untouched.
    for label in $GUARDED_SYMBOL_NO_EVIDENCE; do
      if label_notify_only_locked "$label"; then
        GUARDED_LOCKED_COSMETIC="$GUARDED_LOCKED_COSMETIC $label"
      fi
    done
    GUARDED_LOCKED_COSMETIC="$(echo "$GUARDED_LOCKED_COSMETIC" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ' | sed 's/ $//')"
    if [ -n "${GUARDED_SYMBOL_CONFIRMED// /}" ]; then
      NGR_RANKED="${NGR_RANKED} || SYMBOL-CONFIRMED ($(echo "$GUARDED_SYMBOL_CONFIRMED" | wc -w | tr -d ' ')) -- entrypoint's call graph reaches a symbol that changed in this window (wa-th4b1), restart THESE first:${GUARDED_SYMBOL_CONFIRMED}"
    fi
    if [ -n "${GUARDED_SYMBOL_NO_EVIDENCE// /}" ]; then
      NGR_RANKED="${NGR_RANKED} || SEM EVIDÊNCIA DE SÍMBOLO ($(echo "$GUARDED_SYMBOL_NO_EVIDENCE" | wc -w | tr -d ' ')) -- imports what changed, no call-graph path found to a changed symbol (not a full transitive closure -- verify by hand):${GUARDED_SYMBOL_NO_EVIDENCE}"
    fi
    if [ -n "${GUARDED_SYMBOL_NOT_COMPUTED// /}" ]; then
      NGR_RANKED="${NGR_RANKED} || NÃO CALCULADO ($(echo "$GUARDED_SYMBOL_NOT_COMPUTED" | wc -w | tr -d ' ')) -- compute_symbol_reachability.py gave no usable answer for these (error/timeout/unparseable output, or a partial analysis its own warnings flag) -- absence of evidence is not evidence of absence, verify by hand:${GUARDED_SYMBOL_NOT_COMPUTED}"
    fi
    if [ -n "${GUARDED_LOCKED_COSMETIC// /}" ]; then
      NGR_RANKED="${NGR_RANKED} || TRAVA HUMANA SEM EVIDÊNCIA ($(echo "$GUARDED_LOCKED_COSMETIC" | wc -w | tr -d ' ')) -- notify_only_locked em restart_policy.yaml (nenhuma automação reinicia; só um humano, e reiniciar derruba o que o daemon hospeda) E nenhum caminho de chamada até símbolo alterado nesta janela: staleness cosmética que não se cura sozinha, então NÃO segura a entrega (ga-j3lh6p). É evidência, não prova -- mesma ressalva do split por símbolo acima (não é fechamento transitivo completo):${GUARDED_LOCKED_COSMETIC}"
    fi
  fi
  if [ -f "$DEPLOY_DEPS_JSON" ] && [ "$TOTAL_ENTRY_COUNT" -gt 0 ] && [ "$JSON_COVERED_ENTRY_COUNT" -eq "$TOTAL_ENTRY_COUNT" ]; then
    NGR_REASON="sensitive hot-path daemon(s) need a guarded restart (import reachability for every entrypoint this run considered — ${TOTAL_ENTRY_COUNT}/${TOTAL_ENTRY_COUNT} — resolved via daemons/deploy_deps.json's real recursive closure, regenerated ${DEPLOY_DEPS_REGEN}: the bare-name/bounded-hop false-negative risk does NOT apply here. Two residual risks remain regardless: the JSON going stale since that regen date, and TEMPLATE/asset reachability, a structurally separate mechanism this closure does not track — verify those two, and still confirm a listed daemon isn't a false positive, before restarting):${GUARDED}${NGR_RANKED}"
  else
    NGR_REASON="sensitive hot-path daemon(s) need a guarded restart (import/template-closure match, not proven reachable to the changed symbols — a listed daemon may be a false positive; this is also NOT a full transitive closure — a daemon reached only through a deeper import chain can be missing from this list entirely, a false negative — verify by hand before treating this list as complete):${GUARDED}${NGR_RANKED}"
  fi
  emit NEEDS_GUARDED_RESTART "$NGR_REASON" not_verified
elif [ -n "${RESTARTED// /}" ]; then
  emit OK "all affected daemons restarted + verified fresh:${RESTARTED}" verified
elif [ -n "${WOULD_RESTART// /}" ]; then
  # ga-omfwe: DRY_RUN=1 skips both the kickstart and verify_fresh calls, so
  # this run confirmed nothing — RESTARTED must never be populated here (the
  # pre-fix bug: it was, and this branch was unreachable because RESTARTED
  # always won first). PROOF=not_applicable, matching the "nothing live to
  # refresh" branch below: verification wasn't attempted, not that it failed.
  emit OK "DRY RUN — no action taken; would restart daemon(s):${WOULD_RESTART}" not_applicable
elif [ -n "${ALREADY_FRESH// /}" ]; then
  # ga-j3j6s (confidence corrected gate-fix-2, gate_run=ga-9a45d): daemon(s)
  # whose live process started after COMMIT_EPOCH via some other restart path
  # (e.g. a sibling bead's own guarded restart, or the rig's own auto-deploy).
  # Still skip the guarded restart either way (reverting to DEPLOY_EPOCH-only
  # would just reintroduce the original over-flagging bug), but
  # ALREADY_FRESH_PROOF (set per-daemon by already_fresh()'s AFR_TIER, at the
  # call site above) tells us whether that pid-start ALSO cleared
  # DEPLOY_EPOCH — the identical bar verify_fresh() uses, a genuine positive
  # confirmation — or only COMMIT_EPOCH, a commit-vs-check-time correlation a
  # launchd KeepAlive respawn from an unrelated crash could satisfy while
  # still running pre-deploy code. A batch is only as trustworthy as its
  # weakest member, so one weak match downgrades the whole emitted PROOF.
  # ga-95lo9b (gate-fix-1): already_fresh() is now consulted for EVERY
  # AFFECTED+running label before the is_sensitive/SAFE split (see the
  # per-label loop above), so ALREADY_FRESH can hold a SAFE, explicitly
  # non-sensitive daemon (e.g. com.urblink.inbound-sweep — restart_policy.yaml
  # keeps it out of sensitive_daemons on purpose) just as easily as a
  # sensitive one. The message below must stay sensitivity-agnostic: calling
  # every member "sensitive" here would contradict the town's own policy file
  # and mislead whoever reads this in a bead comment or halt notification.
  # SELFTEST-EXTRACT daemon-refresh-already-fresh-emit: BEGIN (ga-95lo9b) —
  # evaluated standalone by daemon-refresh-already-fresh-safe.selftest.sh
  # with ALREADY_FRESH/ALREADY_FRESH_PROOF set and emit() stubbed.
  emit OK "daemon(s) already running post-deploy code via some other restart path, no restart needed:${ALREADY_FRESH}" "$ALREADY_FRESH_PROOF"
  # SELFTEST-EXTRACT daemon-refresh-already-fresh-emit: END
else
  # ga-vmq1i: AFFECTED was non-empty, but every affected daemon was skipped for
  # having no live PID (a scheduled/one-shot job, per the Step-4 loop above) —
  # RESTARTED is empty, so nothing was actually restarted or confirmed fresh.
  # The pre-fix code emitted this exact case as "...restarted + verified
  # fresh:" with a literally empty list, which is the concrete false-positive
  # ga-vmq1i reports. Nothing live exists to be stale, so not_applicable —
  # never "verified".
  emit OK "no affected daemon currently running — nothing live to refresh" not_applicable
fi
