---
id: "7fycbk"
title: "go-worker: the worker in Go, then delete cli/src/ and end the Crystal overlap"
state: "todo"
assignee: []
updated_date: '2026-10-26 13:19'
labels: ["feature-next","tooling","worker","go-port","not-install-upgrade","half-done"]
rank: "000000000028"
dependencies: []
type: "feature"
origin: "backlog:STATBUS-093"
aliases: ["STATBUS-093"]
backlog_type: "enhancement"
created: "2026-06-18 17:05"
updated: "2026-10-26 13:19"
stage: "design"
design_since: "2026-12-22T14:19"
design_asked_by: "hibiscus"
design_question: "**Next release?** 7fycbk: the worker in Go, then delete the Crystal code.\n\n1 of 5 checks is done (the architect's design review). Left:\n- port the worker loop and the derive pipeline;\n- build the image from Go;\n- prove it on a real box;\n- delete cli/src/.\n\nThe options:\n- **A. Yes, tag next-release:** a large port, with a real-box proof (paid or Norway).\n- **B. Wait.**\n\nI recommend B. It is large and risky, and unrelated to landing what is half done."
design_for: "jhf"
---

## Goal
The worker runs in Go like the sb CLI, and cli/src/ with its Crystal code is deleted.

## Purpose
Crystal code in cli/src/ is the live worker and also overlaps what the Go CLI already does; two languages do one job.

## Principle
Port the worker's orchestration only, reuse what Go already provides, and delete the Crystal tree once the Go worker runs.

## Details
Former goal (kept verbatim): > NORTH STAR: one language for the CLI + worker. The `sb` Go binary already owns config/migrations/ops (it replaced manage.cr); the worker is the last Crystal holdout. Recreate it in Go, then delete cli/src/ entirely — no service runs two languages, no dead-but-compiled Crystal shadows the live Go.
> RESHAPED (King, 2026-07-13): the original "delete the dead Crystal tree" premise was REFUTED — cli/src/ is the LIVE worker (builds the production statbus-worker image, running on every box; the mechanic's pre-delete sweep caught it, comment #1). The real state: cli/src/ holds BOTH the live worker AND Crystal code (dotenv.cr/config.cr) whose job the Go CLI now ALSO does — a genuine overlap. Two ways out; the King chose the first.
> COMPLEXITY: engineer-substantial — a real port + a proof, then the deletion.
> DEPENDS ON: nothing.

THE OVERLAP (why this is not hygiene): cli/src/ compiles ONE Crystal binary `statbus worker` from cli.cr → {dotenv, config, import, worker}.cr, built by cli/Dockerfile (Crystal toolchain, `shards build`) as the worker image (images.yaml:60, release.yaml:68). The Go CLI (cli/internal/, cli/cmd/) independently reimplements dotenv/config/migration/ops — so config parsing, .env handling, etc. exist in BOTH languages, maintained twice, able to drift. The worker's actual job (doc/worker.md §1: a long-running process that listens for NOTIFY and calls worker.process_tasks()) is the only part with no Go equivalent.

THE DECISION (King, 2026-07-13): TWO options, he chose RECREATE-IN-GO.
- CHOSEN — recreate the worker in Go: port worker.cr's task-processing loop + NOTIFY listener into the Go tree (reuse the existing Go dotenv/config/migration code — no duplication), build the worker image from Go (cli/Dockerfile.sb-style, no Crystal toolchain), then DELETE cli/src/ + cli/lib/ (9 vendored shards) + shard.yml/lock + the Crystal Dockerfile path. Rationale (King): "this is the age of AI, and AI is good with Go" — a Go worker is far more maintainable by this team than Crystal. (Not chosen: trim cli/src/ down to only the worker, removing the Go-duplicated Crystal — leaves two languages forever.)

SCOPE (engineer to detail, architect to review the port design first):
1. Map worker.cr + its real dependencies (what of import.cr/dotenv.cr/config.cr the worker path actually uses vs what the Go CLI already provides).
2. Port the worker: the NOTIFY-listen loop, worker.process_tasks(), the task/queue model (cross-check the worker's structured-concurrency model in doc/worker-structured-concurrency.md + doc/derive-pipeline.md — the Go port must preserve the ONE-top-level-task-per-queue + scoped-parallel-children semantics, not just the surface behavior).
3. Build the worker image from the Go binary; retire the Crystal Dockerfile/shards path (images.yaml + release.yaml worker matrix entries point at the Go build).
4. PROVE equivalence on a real box: the Go worker processes the same task types with the same concurrency semantics as the Crystal worker (the derive pipeline still runs correctly) — a real run, not just unit tests.
5. Only after the Go worker is proven live: delete cli/src/, cli/lib/, shard.yml, shard.lock, and sweep doc/comment references (doc/worker.md updated to the Go worker).

NON-NEGOTIABLE: the Crystal worker is NOT deleted until the Go worker is proven equivalent on a real box. No overlap window where neither is authoritative.

## Acceptance
- [x] #1 Architect reviews the port design FIRST: the worker's real dependency surface (what it uses vs what Go already provides), and the structured-concurrency semantics the Go port must preserve (one-top-task-per-queue + scoped parallel children, per doc/worker-structured-concurrency.md)
- [ ] #2 The worker's NOTIFY-listen loop + task processing + the derive pipeline are ported to Go, reusing the existing Go dotenv/config/migration code (no re-duplication)
- [ ] #3 The worker image builds from the Go binary; the Crystal Dockerfile/shards path is retired from images.yaml + release.yaml
- [ ] #4 PROVEN on a real box: the Go worker processes tasks with the same concurrency semantics as Crystal (the derive pipeline runs correctly) — the run is the oracle
- [ ] #5 Only after that proof: cli/src/, cli/lib/, shard.yml, shard.lock deleted and doc/comment references swept (doc/worker.md updated to the Go worker) — zero Crystal/Go overlap remains

## Status 2026-09-24

**In Progress:** #1 met by the recorded architect design and `doc/worker-structured-concurrency.md` (`730b5001c` ticket history); #2-5 not met: `cli/src/worker.cr`, `cli/Dockerfile`, and shards remain live. **Remaining:** port worker orchestration to Go, prove derive concurrency on a real box, then retire Crystal and update docs.

Baseline: `origin/master` at `373d15fc3`. Criterion disposition and remaining positive targets are above; the acceptance criteria below remain authoritative. An authored but unrun VM scenario is **proof pending**, not met.

## Implementation Notes

Audit after v2026.09.3 (2026-09-29): no work in v2026.09.3 (git log v2026.09.2..v2026.09.3 has no commits for it). Set In Progress by the 2026-09-24 reconcile (b20dc1395); back to To Do until work starts.

2026-10-26 (STATBUS-527): naming decided — the Go worker's long-running command is `sb worker run`. Verbs act on upgrades (`sb upgrade ...`); nouns are long-running programs (`sb upgrader` now, `sb worker` here). Each program's long-running process is started with `run`. systemd manages the upgrader on the host (so it also has install/start/stop/status); Docker manages the worker in its container through `./sb start|stop|restart worker`, so the worker needs only `run`.

## Comments

<!-- COMMENTS:BEGIN -->
author: mechanic (relayed by foreman)
created: 2026-07-13 09:55
---
PREMISE REFUTED AT EXECUTION (mechanic verification sweep, 2026-07-13) — NOTHING DELETED. cli/src/ is the LIVE source of the production WORKER image, built by CI today: images.yaml:60 + release.yaml:68 build {name: worker, context: ./cli, file: ./cli/Dockerfile}; that Dockerfile installs the Crystal toolchain, `shards build statbus --release`, CMD [/app/bin/statbus, worker]; all five .cr files compile into that one binary (cli.cr requires dotenv/config/import/worker); doc/worker.md §1 documents worker.cr as the CURRENT architecture; the built image (statbus-worker:23101161) is running on this machine right now; cli/lib/ (9 vendored shards) is required by the same build; test/test_concurrent_worker.sh/.py stat-compare cli/src/worker.cr as a second live consumer. WHAT IS TRUE: the Go CLI replaced manage.cr's territory (config/migrations/ops — the 'Ported from Crystal' comments in cli/internal confirm), and no obviously-dead individual file exists inside cli/src/. RE-SCOPE NEEDED (King-level): either (a) close this ticket as wrong-premise — the Crystal worker is live BY current design and its retirement is a real Go-rewrite project someone must deliberately choose, or (b) re-purpose it into that rewrite decision. The triage's 'verified zero-reference' verdict is corrected by this sweep.
---

author: foreman
created: 2026-07-13 12:13
---
RESHAPED (King, 2026-07-13) from 'delete dead Crystal tree' to 'recreate the worker in Go, then delete Crystal'. The original premise was refuted (cli/src/ is the LIVE worker — comment #1); the King ruled the real fix is to end the Crystal/Go OVERLAP, and chose recreate-in-Go over trim-to-worker-only: 'this is the age of AI, and AI is good with Go' — a Go worker is maintainable by this team in a way Crystal is not (his words: he personally loves Crystal, but the age of AI decides it). Priority medium, engineer-substantial, NOT on the current release critical path. Hard gate: the Crystal worker is not deleted until the Go worker is proven equivalent on a real box (the derive pipeline runs with the same structured-concurrency semantics) — no window where neither is authoritative.
---

author: architect
created: 2026-07-13 15:00
---
GO-WORKER PORT DESIGN RULED (architect, 2026-07-13) — grounded in the actual .cr surface first (worker.cr 1288 lines read; requires ONLY ./config — import.cr is NOT in its dependency graph).

(1) SCOPE — port worker.cr's ORCHESTRATION only; everything else already exists in Go: config.cr's surface (PG params, project dir, per-queue concurrency map + default) is cli/internal/config plus a small env-parse extension; dotenv.cr is cli/internal/dotenv; the PG driver incl. LISTEN is pgx (the upgrade daemon's listenConn is the in-house precedent). import.cr (475 lines, legacy CSV import) is out of the worker's graph — confirm zero live callers and it dies with the tree. Deliverable: cli/internal/worker + a `sb worker` subcommand; the worker image's CMD becomes the sb binary and cli/Dockerfile (Crystal toolchain, shards) leaves the build entirely — one binary, one toolchain, the 093 deletion happens as a CONSEQUENCE of the port, not before it.

(2) THE SEMANTICS THAT MUST SURVIVE, as behavior contracts (from worker.cr + doc/worker-structured-concurrency.md): (a) THE KEY INVARIANT — notifications are HINTS, the TABLE is the queue: bounded channels (8192) may coalesce/drop under load and nothing is lost because processors drain worker.tasks, not the channel — the Go port must preserve exactly this hint semantic (non-blocking sends, never unbounded buffering); (b) structured concurrency: ONE top-level task per queue, serialized; parent fans out scoped children and WAITS for all before completing — goroutines + errgroup.WithContext per parent IS the nursery analogue (fan-out / sync / continue); (c) the task-state machine verbatim: pending→processing→{completed,failed,waiting}; interrupted (engine crash) retried BEFORE pending by the serial loop; (d) dynamic queue discovery from command_registry ⋈ queue_registry with env-overridable per-queue concurrency; (e) the advisory lock (hashtext('worker.tasks')) single-worker guard; (f) pause/resume via pg_notify('worker_control','pause:N'/'resume') with auto-expiry; (g) graceful shutdown ordering (close channels → bounded fiber drain → timeout warn). The SQL contract is THE interface — the port calls the same worker.* procedures, ZERO schema changes.

(3) ORACLE — three layers, because pg_regress does NOT exercise the live orchestration (tests call worker.process_tasks() manually per worker.cr's own header): (i) Go unit tests on the state machine + queue discovery + pause/resume + hint-coalescing; (ii) ONE live integration test against real PG: spawn `sb worker`, drive a real import job end-to-end via the dev stack, assert task trajectories incl. an interrupted-retry (kill the worker mid-task, restart, assert interrupted picked before pending); (iii) the full pg_regress suite green (derivation correctness unchanged) + a dev-slot soak via the normal deploy channel before the fleet sees it. 

(4) SEQUENCING + RISK: engineer-substantial, post-campaign; the port rides the normal image pipeline so dev-slot canary is free; fiber-vs-goroutine scheduling differences are absorbed by the SQL-side transactional claims, and the one place they could leak (channel buffering) is pinned by contract (a). The Crystal tree's deletion — this ticket's original ask — becomes the port's final commit.
---
<!-- COMMENTS:END -->

## Reconciliation 2026-09-23

Classification: OPEN. Evidence: cli/src, cli/lib, shard.yml, shard.lock and cli/Dockerfile still exist. No part of the item's own done-when is complete beyond any design already recorded above.


## Questions
- 2026-12-21T17:48 question 1 by hibiscus to jhf:
  **Next release?** 7fycbk: the worker in Go, then delete the Crystal code.
  
  1 of 5 checks is done (the architect's design review). Left:
  - port the worker loop and the derive pipeline;
  - build the image from Go;
  - prove it on a real box;
  - delete cli/src/.
  
  The options:
  - **A. Yes, tag next-release:** a large port, with a real-box proof (paid or Norway).
  - **B. Wait.**
  
  I recommend B. It is large and risky, and unrelated to landing what is half done.
  answered 2026-12-22T14:19 by hibiscus:
    Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 question 2 by hibiscus to jhf:
  **Next release?** 7fycbk: the worker in Go, then delete the Crystal code.
  
  1 of 5 checks is done (the architect's design review). Left:
  - port the worker loop and the derive pipeline;
  - build the image from Go;
  - prove it on a real box;
  - delete cli/src/.
  
  The options:
  - **A. Yes, tag next-release:** a large port, with a real-box proof (paid or Norway).
  - **B. Wait.**
  
  I recommend B. It is large and risky, and unrelated to landing what is half done.


## History
- 2026-12-21T17:48 todo -> todo/design (ask)
- 2026-12-22T14:19 answered design, by hibiscus, for hibiscus (todo/design -> todo/ready):
  > **Next release?** 7fycbk: the worker in Go, then delete the Crystal code.
  >
  > 1 of 5 checks is done (the architect's design review). Left:
  > - port the worker loop and the derive pipeline;
  > - build the image from Go;
  > - prove it on a real box;
  > - delete cli/src/.
  >
  > The options:
  > - **A. Yes, tag next-release:** a large port, with a real-box proof (paid or Norway).
  > - **B. Wait.**
  >
  > I recommend B. It is large and risky, and unrelated to landing what is half done.
  Asked again below, word for word, by hibiscus: hug tui lists questions by when they were asked, and this puts them in review order.
- 2026-12-22T14:19 todo/ready -> todo/design (ask)
