# Break check speed, increment 1: every stack measured — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Measure, per break, a cold run against a warm loop on every team stack other than ExUnit, and the cost of making and syncing a worker, and record the numbers and the decisions they drive in the spec.

**Architecture:** One throwaway Ruby harness swaps a break into a worker-like copy of a repo and, in one invocation, interleaves cold runs of the profile's command with requests to a warm loop that speaks the spec's protocol, then restores. Each stack gets a throwaway warm loop (Vitest's Node API; a fork-per-request loop for Minitest and Python; Flutter only if a warm path exists). Nothing but this plan and the spec's Measurements section is committed.

**Tech Stack:** Ruby 3.4 (harness), Node 24 and Bun 1.3 (Vitest 3.2.7 and 4.1.2), Python 3.13, Flutter (Homebrew), macOS APFS.

**Spec:** `docs/superpowers/specs/2026-12-10-break-check-speed-design.md` (increment 1, "Other stacks", "The protocol", "The Vitest server", "Workers").

## Global Constraints

- Throwaway code lives in `.breaks/bench/` of this worktree (git-ignored) and is never committed: no tests for it, but every measurement checks its own result (below).
- Repos are measured in copies made as a worker would be: under `.worktrees/bench/<repo>` of this worktree (git-ignored), each top-level entry of `~/Code/<repo>` cloned with `cp -cR`, leaving out `.git`, `.breaks`, `.worktrees` and `.claude/worktrees`. Never touch `~/Code/<repo>` itself.
- The warm loops speak the spec's protocol exactly: print `@@break-check ready`, read one JSON line `{"id", "tests", "changed"}` per request, print the test output then `@@break-check done <id> <0|1|cold>`.
- Cold and warm run in one invocation, interleaved: one discarded warm-up of each, then five rounds of cold-broken, warm-broken, cold-restored, warm-restored. Report medians and the 1-minute load average (`sysctl -n vm.loadavg`) per run; load is recorded, not waited on.
- ExUnit is not measured again: the spec's numbers stand.
- No Docker. Ask David before pushing the branch or opening the PR.
- Decisions, from the spec, refined: Ratio is broken cold median ÷ broken warm median. A stack other than ExUnit and Vitest gets a server at 1.5× or more **and** at least 0.3 s saved per break; a stack at 1.5× or more that saves less goes to David. Vitest's server is built whatever the numbers; below 1.5× they go to David before increment 5.

## Review Focus

1. **A warm loop that doesn't see the break** (stale module cache) reports green on the broken run: the harness aborts unless every broken run fails and every restored run passes, and every warm broken run names the same failing tests as the cold broken run of its round.
2. **A restore that leaves the copy changed** skews every later number: the harness checks the file's SHA-256 against its start value after each restore and aborts on a mismatch.
3. **A copy whose tools see other copies** (Vitest globbing nested worktrees with `dot: true`) runs more test files than asked: the harness aborts unless the first cold run reports exactly the test files it was given (for Vitest, its `Test Files` line).
4. **A warm loop that runs the tests twice** (Minitest's at-exit autorun on top of an explicit run) doubles warm time with identical failing names: the child only requires the files and lets autorun run once.
5. **A break whose tests spend their time outside the framework** (spawned processes) can't gain from a server, whatever the stack: each stack's numbers carry the framework's own test time per run, so the ratio is read against what bounds it.

---

### Task 1: The harness, proven on Minitest

**Files:**
- Create: `.breaks/bench/bench.rb` (throwaway)
- Create: `.breaks/bench/results.jsonl` (written by the harness)

**Interfaces:**
- Produces: `ruby .breaks/bench/bench.rb --name NAME --root DIR --file F --from TEXT --to TEXT --tests T1[,T2] --failing REGEX [--test-time REGEX] [--count-files REGEX] [--env K=V ...] --cold 'CMD...' [--cold-alt LABEL='CMD...'] [--warm 'CMD...']`. Commands are shell-word strings; `{files}` takes the test files, as in a profile. `--warm` starts its command once from `DIR`, records `ready_seconds` (start to ready line), and sends `changed: [F]` when broken and `[]` when restored. `--cold-alt` adds another cold command to each round (Task 3). `--test-time` captures the framework's own reported duration; `--count-files` captures the number of test files the run reports. Appends one JSON line per invocation to `results.jsonl`: `{"name", "load", "ready_seconds", "modes": {"<mode>": {"broken_median", "restored_median", "broken_runs", "restored_runs", "test_time_median"}}, "failing"}`.

- [ ] **Step 1: Write `bench.rb`** with the interface above. Checks, each aborting with a message naming the run: `from` occurs exactly once in `F`; each broken run fails (non-zero exit, or `done … 1`); each restored run passes; every broken run's failing names (`--failing`, multiline) equal the first cold broken run's; with `--count-files`, the first cold run reports exactly as many files as `--tests`; `F`'s SHA-256 after each restore equals its start value; the warm loop is stopped (stdin closed, group killed after 5 s) on exit and on abort.
- [ ] **Step 2: Run it on the marketplace's subprocess-bound Minitest break**, in this worktree (the file is restored and checked):

```bash
ruby .breaks/bench/bench.rb --name minitest-subprocess --root . --file script/check_version_bumps.rb \
  --from 'Gem::Version.new(version) <= Gem::Version.new(old)' --to 'Gem::Version.new(version) < Gem::Version.new(old)' \
  --tests test/check_version_bumps_test.rb --failing '^\s+\d+\) (?:Failure|Error):\n(\S+#test_\w+)' \
  --test-time 'Finished in ([\d.]+)s' --env LANG=en_US.UTF-8 --env SEED=0 \
  --cold "ruby -e 'ARGV.each { require File.expand_path(_1) }' {files}"
```

Expected: one line in `results.jsonl` with a `cold` mode, five broken and five restored times, `failing` naming at least one test, and a test time close to the cold time (these tests spawn `ruby` and git).
- [ ] **Step 3: Check the abort paths by hand**: a `--to` the tests don't catch (`<=` → `<=  `) aborts on the first broken run; `git status --short` is clean afterwards.

### Task 2: Minitest and Python warm loops

**Files:**
- Create: `.breaks/bench/warm_minitest.rb`, `.breaks/bench/warm_unittest.py` (throwaway)

**Interfaces:**
- Consumes: `bench.rb` from Task 1.
- Produces: two protocol speakers, started from the repo root.

- [ ] **Step 1: Write `warm_minitest.rb`**: requires `minitest` once, prints ready, then per request `fork`s; the child only requires each test file (they require `minitest/autorun`, which runs them once at exit with the env's `SEED`), so the code under test loads fresh, the parent having loaded none of it; the parent waits and prints `done <id> <0|1>` from the child's exit status.
- [ ] **Step 2: Write `warm_unittest.py`**: imports `unittest` once, prints ready, then per request `os.fork()`s; the child runs the profile's loader on the request's files (each folder first on `sys.path`, `loadTestsFromName`, `TextTestRunner(verbosity=2)`) and exits with its result; the parent prints `done`.
- [ ] **Step 3: Measure Minitest, both breaks, cold and warm** (`--warm 'ruby .breaks/bench/warm_minitest.rb'`):
  - `minitest-subprocess`: Task 1's break, again with `--warm`.
  - `minitest-inprocess`: `plugins/engineering-review/scripts/break_check/ledger.rb`, `entry["from"]).size == 1` → `entry["from"]).size != 1`, tests `plugins/engineering-review/scripts/test_break_check/ledger_test.rb`, same `--failing`, `--test-time` and env.
  Expected: two lines, each with `cold` and `warm` modes and equal failing names.
- [ ] **Step 4: Measure Python, cold and warm**: `plugins/engineering-review/scripts/check_plugin.py`, `entry.get("source") != expected_source` → `entry.get("source") == expected_source`, tests `plugins/engineering-review/scripts/test_check_plugin.py`; `--failing`, the env and the cold command copied from `.break-check.json`'s `unittest` profile; `--test-time 'Ran \d+ tests? in ([\d.]+)s'`; `--warm 'python3 .breaks/bench/warm_unittest.py'`. Expected: one line with equal failing names.

### Task 3: Vitest, cold and warm, on 3.2 and 4.1

**Files:**
- Create: `.breaks/bench/warm_vitest.mjs` (throwaway)
- Copies: `.worktrees/bench/colette-app`, `.worktrees/bench/rooms-app`

**Interfaces:**
- Consumes: `bench.rb` from Task 1.
- Produces: a throwaway Vitest server on the API the spec names, the first test of the protocol against a second language.

- [ ] **Step 1: Make both copies** as the Global Constraints say, and run each repo's break test file once cold in its copy.
- [ ] **Step 2: Check what runtime `bunx vitest run` uses**: in each copy, a scratch test file printing `process.versions.bun` (placed beside the break's test: `app/utils/` in colette-app, the `__tests__` folder of Step 5 in rooms-app), run through `bunx vitest run <it>`. `undefined` means Node. Record it; delete the file.
- [ ] **Step 3: Write `warm_vitest.mjs`**, run with `node` from the copy's root: resolves `vitest/node` through `createRequire(<root>/package.json)`, `createVitest("test", { watch: false })` with the repo's config and reporters, prints ready; per request `globTestSpecifications` on `tests`, `invalidateFile` on the previous request's and this request's `changed` (absolute paths), `runTestSpecifications`, status 1 when any module in the result's `testModules` failed or `unhandledErrors` is non-empty.
- [ ] **Step 4: Measure colette-app (3.2.7)**: `app/utils/area.ts`, `a.code === area` → `a.code !== area`, tests `app/utils/area.test.ts`, env and `--failing` from colette-app's profile, `--test-time 'Duration\s+([\d.]+)m?s'` (normalize to seconds), `--count-files 'Test Files\s+.*\((\d+)\)'`, `--cold 'bunx vitest run {files}'`, `--cold-alt node='node node_modules/vitest/vitest.mjs run {files}'`, `--warm 'node <worktree>/.breaks/bench/warm_vitest.mjs'`. Expected: `cold`, `node` and `warm` modes with equal failing names.
- [ ] **Step 5: Measure rooms-app (4.1.2)**: `'src/app/(listing)/annonces/[id]/components/CollapsibleText.tsx'`, `if (!text) return null;` → `if (text) return null;`, tests `'src/app/(listing)/annonces/[id]/components/__tests__/CollapsibleText.test.tsx'` (quote both: they hold parentheses and brackets), env (`TZ=UTC NO_COLOR=1`) and `--failing` from rooms-app's profile, the rest as in Step 4. If the warm loop can't be made to work on 4.1 within the session, record why: that is an input to increment 4.

### Task 4: Flutter

**Files:**
- Copy: `.worktrees/bench/club-mobile`

- [ ] **Step 1: Make the copy** and run the break's test once cold: `lib/logic/cubit/auth/registration_validation_cubit.dart`, `error.message.contains("taken")` → `error.message.contains("token")`, tests `test/logic/cubit/auth/registration_validation_cubit_test.dart`.
- [ ] **Step 2: Measure cold** with `bench.rb --cold 'flutter test --reporter expanded --no-pub {files}'`, `--failing` copied from club-mobile's profile.
- [ ] **Step 3: Split the cold time** into the test's compile and its run (`flutter test -v` timestamps, or `--machine` events) and record both.
- [ ] **Step 4: Look for a warm path, timeboxed to one hour.** First candidate: `flutter run -d flutter-tester <test file>`, then `R` (hot restart) after each swap, reading the test output. Then whether `flutter test` can keep its frontend server between runs. If one works, write `warm_flutter` and measure it as in Task 2; if not, record what was tried and why it doesn't work.

### Task 5: Making and syncing a worker

**Files:**
- Create: `.breaks/bench/sync_bench.rb` (throwaway)

**Interfaces:**
- Produces: `ruby .breaks/bench/sync_bench.rb --tree DIR --skip .git,.breaks,.worktrees,.claude/worktrees [--owned _build]`, printing the file count and median times (5 runs) of: a copy made with `cp -cR` per top-level entry under a temporary name, then renamed; a walk recording every file's size and modification time (lstat, no reads); a sync after one file changed (walk both sides, rewrite that file as new).

- [ ] **Step 1: Write `sync_bench.rb`** with the interface above, workers in `~/Library/Caches/break-check-bench/` (deleted at the end).
- [ ] **Step 2: Measure cadre** (`--tree ~/Code/cadre --owned _build`) **and colette-app** (`--tree ~/Code/colette-app`). Expected: colette-app's file count near 171k; cadre's printed.

### Task 6: The numbers in the spec

**Files:**
- Modify: `docs/superpowers/specs/2026-12-10-break-check-speed-design.md` (a new `## Measurements (increment 1)` section after "Intent"; "Other stacks"; increment 1's status line)
- Commit: this plan

- [ ] **Step 1: Write the Measurements section** from `results.jsonl` and Task 5's output:

| Stack | Repo, version | Break | Cold broken | Warm broken | Ratio | Saved per break | Cold restored | Warm restored | Test time | Warm start | Load |
|---|---|---|---|---|---|---|---|---|---|---|---|

  and for workers: tree, file count, copy, walk, sync after one change. Under the tables: what runtime `bunx vitest run` used, and bunx's overhead (`cold` against `node`); Flutter's compile/run split and what its warm-path search found.
- [ ] **Step 2: Apply the decisions** in "Other stacks": name each stack that gets a server (1.5× or more and 0.3 s or more saved), each that doesn't, and each that goes to David (1.5× or more but less saved, or Vitest under 1.5×). Where syncing colette-app takes long enough to eat `--jobs`' gain on a small breaks file, say so in "Workers" as an input to increment 6.
- [ ] **Step 3: Commit** the spec and this plan:

```bash
git add docs/superpowers/specs/2026-12-10-break-check-speed-design.md docs/superpowers/plans/2026-12-10-break-check-speed-1-measure.md
git commit -m "docs: the break check speed design records every stack measured"
```

- [ ] **Step 4: Clean up**: delete `.worktrees/bench/`, `.breaks/bench/` and `~/Library/Caches/break-check-bench/`; `git status --short` is clean.
- [ ] **Step 5: Ask David** before pushing `docs/break-check-server-spec` and opening the docs PR (title and body per `cadre:pr-description`), which carries the spec, this plan and the measurements; then tick increment 1 (`- [x] PR #<n>`) in a follow-up commit on the branch.
