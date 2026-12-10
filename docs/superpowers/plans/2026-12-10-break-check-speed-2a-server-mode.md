# Break check speed, increment 2a: server mode in the runner, and the kit — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The shared break-check runner runs a profile's breaks through a warm server when the profile names one, keeping only a server's `caught` once a closing green run vouches for it and rerunning everything else cold, behind `Worker` and `Executor` interfaces that increment 6 extends with copies of the tree.

**Architecture:** Two stacked PRs. PR A moves today's behaviour, unchanged, behind the interfaces: a `Scheduler` drives `TreeWorker`s, each owning a `ColdExecutor`. PR B adds `ServerExecutor` and the protocol, partition claims, chunks with held proofs and a closing green run, the cold queue, the fallback to cold, `--cold`, the protocol test kit, the Minitest end-to-end fixture and the docs.

**Tech Stack:** Ruby 3.2+ standard library (threads only for reading a server's output), Minitest.

**Spec:** `docs/superpowers/specs/2026-12-10-break-check-speed-design.md` — "Settings", "The protocol", "Partitions", "How a run goes", "The code's structure", "The protocol test kit", "The skill and the contract", "Tests", increment 2a.

## Global Constraints

- Ruby 3.2 or later, standard library only; the runner never writes to its own directory: everything it keeps is under the repository's `.breaks/`, partition locks under the git common dir.
- Paths: runner `plugins/engineering-review/scripts/break_check.rb` and `scripts/break_check/`; its tests `scripts/test_break_check/` (run by `all.rb`, which loads every `*_test.rb` there); the kit `scripts/test_break_server/kit.rb`.
- Every break-check command on the runner's own code uses this checkout's runner: `ruby plugins/engineering-review/scripts/break_check.rb`, profile `minitest`.
- Checks before every commit (AGENTS.md): `LANG=en_US.UTF-8 ruby plugins/cadre/test/plugin_test.rb`, `python3 -m unittest discover -s plugins/engineering-review/scripts -p 'test_*.py'`, `python3 plugins/engineering-review/scripts/check_plugin.py plugin plugins/engineering-review`, `ruby test/check_version_bumps_test.rb`, `ruby plugins/engineering-review/scripts/test_break_check/all.rb`.
- Each PR bumps `engineering-review` in `plugins/engineering-review/.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json`: PR A 0.24.2 → 0.24.3, PR B → 0.25.0.
- Ask David before pushing a branch or opening a PR. PR B is stacked on PR A: once PR A merges, retarget PR B onto `main` before deleting PR A's branch, or GitHub closes PR B.
- Exit codes, the ledger's format, the table and every existing printed line are unchanged. New lines, exactly: `server didn't start (<reason>): running cold`; `partition <N> is held by another break check (<lock path>)`; a red baseline: `the tests are not green before their breaks (<test files, comma-separated>):` then the names or the output's tail.
- Skills to load: `engineering-review:engineering-principles`, `engineering-review:break-check`, `mattpocock-skills:tdd` for code; `security-audit:security-audit` for the code that spawns processes (Tasks 1, 7); `mattpocock-skills:writing-for-agents` for `contract.md`, `server.md`, `SKILL.md` (Tasks 4, 11).

## Review Focus

1. **A server's line endings.** A server on Windows-style output prints `@@break-check done <id> 0\r\n`: the runner still reads it as the done line. Test in Task 7.
2. **A test that prints `@@break-check ready` mid-request** is test output, not a second ready: the runner reads ready only before the first request. Test in Task 7.
3. **A request whose output is larger than a pipe buffer** (1 MB) never deadlocks: the server's output is drained by a reader thread while the runner waits. Test in Task 7.
4. **A server that exits right after ready** makes the first request `died` (its break goes to the cold queue), never an `EPIPE` that escapes as "unexpected error". Test in Task 7.
5. **An interrupt while a server is starting** stops the server's process group and leaves no pid in `.breaks/child`. Test in Task 9.

---

## PR A — the interfaces, no change in behaviour

Branch `feat/break-check-server-mode-a` from `main`. Every existing test in `scripts/test_break_check/` passes unchanged at the end of each task.

### Task 1: `TestRun`, `Children` and `ColdExecutor`

**Files:**
- Create: `scripts/break_check/test_run.rb`, `scripts/break_check/children.rb`, `scripts/break_check/executor.rb`, `scripts/break_check/cold_executor.rb`
- Modify: `scripts/break_check/run.rb` (drop `execute`, `kill_child`, `signal_group`, the old `TestRun`), `scripts/break_check/workspace.rb` (drop `track_child`; `name_left_child` reads one pid per line), `scripts/break_check/cli.rb` (require the new files)
- Test: `scripts/test_break_check/executor_contract.rb` (a module, not a `_test.rb`), `scripts/test_break_check/cold_executor_test.rb`, `scripts/test_break_check/workspace_test.rb`

**Interfaces:**
- Produces:
  - `BreakCheck::TestRun = Data.define(:output, :status, :seconds)`; `status` is one of `:passed`, `:failed`, `:timed_out`, `:cold`, `:died`; `#passed?` is `status == :passed`.
  - `BreakCheck::NotStarted < Error` (its message is the reason).
  - `module BreakCheck::Executor`: the documented interface (`start` → self, raises `NotStarted` or `Refused`; `run(tests, changed:)` → `TestRun`; `alive?` → bool; `stop` → nil). Holds no code but `def server? = false`, which `ServerExecutor` overrides.
  - `BreakCheck::Children.new(root)`: `#track(pid) { … }` writes `pid` to `.breaks/child` (one per line, under a mutex) for the block, removes it after; `#stop_all` sends TERM, waits 0.5 s, then KILL to each tracked group; `#pids` → `[Integer]`. macOS answers EPERM, not ESRCH, once only a group's zombie leader is left: both are ignored.
  - `BreakCheck::ColdExecutor.new(profile:, root:, children:)` includes `Executor`: `start` → self; `run(tests, changed:)` runs `profile.command.call(tests)` in its own process group, from `root`, output and errors merged, read by a thread, the group killed (TERM, 0.5 s, KILL) after `profile.timeout`; status `:timed_out`, else `:passed`/`:failed` from the exit; `changed:` is ignored; `alive?` → true; `stop` → nil.

- [ ] **Step 1: Write `ExecutorContract`**, a module of tests every executor includes, each using `make_executor(mode)` that the including test class defines over a `with_repo` of `fake_tests.rb`'s files:
  - `test_contract_a_green_run_passes`: `run(["test/a_test.exs"], changed: [])` → status `:passed`, output includes `"0 failures"`.
  - `test_contract_a_red_run_fails_with_its_output`: mode `fail` → `:failed`, output includes `"1) test big (ATest)"`.
  - `test_contract_a_run_past_the_timeout_is_timed_out_and_its_group_killed`: mode `hang`, timeout 1 → `:timed_out` within 10 s, and `Process.kill(0, -pid)` (pid from `.hang-pid`) raises `Errno::ESRCH` once the group is gone (reuse `cli_test.rb`'s `wait_for`/`group_gone?`, moved to `test_helper.rb`).
  - `test_contract_output_is_carried_whole`: a mode `big` added to `fake_tests.rb`, printing 1 MB then a failing name → `:failed`, output size ≥ 1_000_000, ends with the name line.
  - `test_contract_stop_leaves_no_process`: after `stop`, no pid in `Children#pids` and `.breaks/child` absent.
- [ ] **Step 2: `ColdExecutorTest` includes it**, plus `test_a_tracked_run_is_in_breaks_child_while_it_runs` (mode `child` → output names `tracked`). Run `ruby scripts/test_break_check/cold_executor_test.rb`: FAIL, `uninitialized constant BreakCheck::ColdExecutor`.
- [ ] **Step 3: Add `test_lock_names_each_test_run_a_killed_run_left_behind`** to `workspace_test.rb`: two live pids on two lines of `.breaks/child` → two "may still be running; stop it with: kill -TERM -<pid>" lines. Run it: FAIL.
- [ ] **Step 4: Implement** the four files; `Run#call` keeps its loop and calls a `ColdExecutor` for each test run (its `classify` reads `TestRun#status` instead of `Process::Status`); `Run#with_traps`' handler calls `@children.stop_all` before raising.
- [ ] **Step 5: Run `ruby scripts/test_break_check/all.rb`.** Expected: every test passes, the old ones unchanged.
- [ ] **Step 6: Commit** `refactor: the break-check runner runs its tests through a ColdExecutor`.

### Task 2: `Worker` and `TreeWorker`

**Files:**
- Create: `scripts/break_check/worker.rb`, `scripts/break_check/tree_worker.rb`
- Modify: `scripts/break_check/ledger.rb` (`record` takes `hashes:`), `scripts/break_check/run.rb`
- Test: `scripts/test_break_check/worker_contract.rb` (module), `scripts/test_break_check/tree_worker_test.rb`, `scripts/test_break_check/ledger_test.rb`

**Interfaces:**
- Consumes: `ColdExecutor`, `Children` (Task 1); `Workspace#swap`, `#recover`.
- Produces:
  - `module BreakCheck::Worker`: documented interface — `root`, `partition`, `label` (a name for messages), `prepare`, `swap(brk) { … }`, `run(tests, changed:)` → `TestRun`, `executor`, `replace_executor(executor)` (stops the old one), `hashes(paths)` → `{path => sha256}` of the files as this worker holds them, `close` (stops its executor).
  - `BreakCheck::TreeWorker.new(root:, partition:, executor:, workspace:)`: `label` → `"tree"`; `prepare` → `workspace.recover` (returns the restored paths); `swap` → `workspace.swap`.
  - `Ledger#record(brk, line:, tests_failed:, profile:, hashes:)`: writes the given hashes instead of computing them.

- [ ] **Step 1: Write `WorkerContract`** (tests every worker includes, through `make_worker`):
  - `test_contract_swap_puts_the_break_in_and_takes_it_out`: inside the block the file holds `to`; after, its original bytes.
  - `test_contract_a_swap_that_raises_restores`: a block raising `RuntimeError` leaves the original and no journal entry.
  - `test_contract_a_killed_runs_break_is_undone_by_prepare`: a journal entry and a broken file left as `run_test.rb`'s leftover-journal test leaves them → `prepare` restores it.
  - `test_contract_hashes_are_the_files_this_worker_holds`: `hashes(["lib/a.ex"])` equals `Digest::SHA256.file(File.join(worker.root, "lib/a.ex")).hexdigest`.
- [ ] **Step 2: `TreeWorkerTest` includes it**, plus `test_ledger_record_writes_the_hashes_it_is_given` in `ledger_test.rb`. Run both: FAIL.
- [ ] **Step 3: Implement** the files; `Run` builds one `TreeWorker` and swaps and runs through it, recording with `worker.hashes([brk.file, *brk.tests])`.
- [ ] **Step 4: Run `all.rb`.** Expected: all pass.
- [ ] **Step 5: Commit** `refactor: breaks swap and run through a TreeWorker`.

### Task 3: `Scheduler` and `Output`

**Files:**
- Create: `scripts/break_check/scheduler.rb`, `scripts/break_check/output.rb`
- Modify: `scripts/break_check/run.rb` (keeps the checks, the skip of proven breaks, the traps and the summary; hands the breaks to run to the scheduler)
- Test: `scripts/test_break_check/scheduler_test.rb`

**Interfaces:**
- Consumes: `Worker` (Task 2), `TestRun` (Task 1).
- Produces:
  - `BreakCheck::Output.new(io)`: `#line(text)` writes `text` and a newline under a mutex.
  - `BreakCheck::Scheduler.new(profile:, workers:, ledger:, output:)`: `#call(breaks)` → `[Outcome]` in the breaks' order, for breaks none of which is proven. Owns the green baselines, the per-break swap and run, the classification (contract Internals item 9, moved from `Run#classify` unchanged), the infrastructure rerun, the ledger write and the result line. PR A: every baseline first, then every break, as today.
  - `BreakCheck::Outcome` unchanged.

- [ ] **Step 1: Write `scheduler_test.rb`** against a `TreeWorker` with a `ColdExecutor` over `fake_tests.rb`:
  - `test_outcomes_come_back_in_the_breaks_order`: breaks `[fail on lib/b.ex, garbage on lib/a.ex]` → results `[:caught, :inconclusive]`.
  - `test_each_result_line_is_printed_through_output`: `Output` over a `StringIO` holds `"caught  mode fail  ← test big (ATest)"`.
- [ ] **Step 2: Run it:** FAIL, `uninitialized constant BreakCheck::Scheduler`.
- [ ] **Step 3: Implement**; `run.rb` shrinks to its checks, `Scheduler.new(...).call(to_run)`, merging `proven` outcomes back in order, and the summary.
- [ ] **Step 4: Run `all.rb`.** Expected: all pass, `run_test.rb` and `cli_test.rb` unchanged.
- [ ] **Step 5: Commit** `refactor: a Scheduler drives the break-check workers`.

### Task 4: PR A ready

**Files:**
- Modify: `plugins/engineering-review/skills/break-check/contract.md` ("Reference implementation" lists the new files), `plugins/engineering-review/.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json` (0.24.3)

- [ ] **Step 1: Update the file list in `contract.md`** and bump the version; run every check in Global Constraints. Expected: all green.
- [ ] **Step 2: Break-check the moved branches** with this checkout's runner: `ruby plugins/engineering-review/scripts/break_check.rb --uncovered origin/main`, then a breaks file under `.breaks/` per the skill for every listed line that holds a branch, run until it exits 0 and `--uncovered` lists no branch.
- [ ] **Step 3: Commit** `chore: engineering-review 0.24.3, the break-check runner behind Worker and Executor`, rebase on `origin/main`, and open PR A with the title `Break check speed (2a/8, part 1 of 2): the runner behind Worker and Executor, no change in behaviour` and a description per `cadre:pr-description` whose Break checks part is `--table origin/main`.

## PR B — server mode, partitions, the kit

Branch `feat/break-check-server-mode` stacked on PR A's branch.

### Task 5: The `server` field and `{scripts}`

**Files:**
- Modify: `scripts/break_check/profile.rb`
- Test: `scripts/test_break_check/profile_test.rb`

**Interfaces:**
- Produces:
  - `Profile` gains `:partition` (the `--partition` it was built with, or nil when it takes none) and `:server` (nil or a `ServerSettings`).
  - `BreakCheck::ServerSettings = Data.define(:command, :start_timeout)`: `command` is a lambda of no arguments → `[env, *argv]`, `{partition}` and `{scripts}` filled, raising `Usage` like the profile's when `--partition` is missing.
  - `Profiles::SCRIPTS = File.expand_path("..", __dir__)` (the runner's `scripts/` folder): `{scripts}` becomes it in the profile's `command`, `env`, and the server's `command` and `env`.
  - A `server` object holds `command` (required: a non-empty list of strings without `{files}`), `env` (optional: names to strings), `start_timeout` (required: a positive number); any other key, or a wrong kind, refuses with `Usage` naming the profile and `server.<field>`.

- [ ] **Step 1: Write the tests:**
  - `test_a_server_is_built_with_its_partition_and_scripts`: a profile with `"server" => {"command" => ["ruby", "{scripts}/s.rb"], "env" => {"P" => "{partition}"}, "start_timeout" => 5}` built with partition 7 → `server.command.call == [{"P" => "7"}, "ruby", "#{Profiles::SCRIPTS}/s.rb"]`, `server.start_timeout == 5`, `partition == 7`.
  - `test_scripts_fills_the_profiles_own_command`: `["ruby", "{scripts}/x.rb", "{files}"]` → argv holds `"#{Profiles::SCRIPTS}/x.rb"`.
  - one refusal test per rule: `test_a_server_without_command_refuses`, `test_a_server_command_holding_files_refuses`, `test_a_server_without_a_positive_start_timeout_refuses`, `test_a_server_with_an_unknown_key_refuses`, each asserting the message names `server.<field>`.
  - `test_a_profile_without_a_server_has_none`: `server` is nil, `partition` nil without `{partition}`.
- [ ] **Step 2: Run `ruby scripts/test_break_check/profile_test.rb`:** FAIL.
- [ ] **Step 3: Implement** in `profile.rb`: `server` joins `OPTIONAL`; checks beside `check_values`.
- [ ] **Step 4: Run it:** PASS; then `all.rb`.
- [ ] **Step 5: Commit** `feat: a break-check profile may name a server, and {scripts} names the runner's scripts`.

### Task 6: Partition claims

**Files:**
- Create: `scripts/break_check/partition_claims.rb`
- Modify: `scripts/break_check/run.rb` (claims `[profile.partition].compact` around the scheduler)
- Test: `scripts/test_break_check/partition_claims_test.rb`

**Interfaces:**
- Produces: `BreakCheck::PartitionClaims.claim(root, partitions) { … }`: for each partition, `flock(LOCK_EX | LOCK_NB)` on `<dir>/<N>.lock`, `<dir>` being `<git common dir>/break-check/partitions` (`git -C root rev-parse --git-common-dir`, made absolute against `root`), or `<root>/.breaks/partitions` when `root` is not in a git repository *(ruling: the runner's own tests use plain folders)*; a lock held elsewhere raises `Refused`, `partition <N> is held by another break check (<lock path>)`; all are held for the block and released after.

- [ ] **Step 1: Write the tests:**
  - `test_a_free_partition_is_claimed_for_the_block`: inside the block, a second process (`Process.spawn` of `ruby -e` doing the same `flock`) fails to take `<N>.lock`.
  - `test_a_held_partition_refuses_naming_it`: a lock held by a child process → `Refused` whose message equals the exact copy with that path.
  - `test_two_worktrees_of_one_repo_share_the_claim`: a git repo plus `git worktree add`; held from the first, claimed from the second → `Refused`.
  - `test_a_folder_outside_git_claims_under_breaks`: no git → the lock file is under `.breaks/partitions/`.
  - In `cli_test.rb`, `test_a_run_with_a_partition_held_elsewhere_exits_2`: exit 2, nothing ran (`.invoked` absent).
- [ ] **Step 2: Run them:** FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them, then `all.rb`:** PASS.
- [ ] **Step 5: Commit** `feat: the break-check runner claims each partition it uses`.

### Task 7: `ServerExecutor` and the fake server

**Files:**
- Create: `scripts/break_check/server_executor.rb`, `scripts/test_break_check/fake_server.rb`
- Modify: `scripts/test_break_check/fake_profile.rb` (`fields(server: false)`), `scripts/test_break_check/fake_tests.rb` (mode `server_misses`: fails like `fail`)
- Test: `scripts/test_break_check/server_executor_test.rb`

**Interfaces:**
- Consumes: `Executor`, `TestRun`, `NotStarted`, `Children` (Task 1); `ServerSettings` (Task 5).
- Produces:
  - `BreakCheck::ServerExecutor.new(profile:, root:, children:)` includes `Executor`, `server?` → true.
    - `start`: spawns `profile.server.command.call` in its own process group from `root`, stdin a pipe, stdout and stderr one pipe drained line by line into a `Queue` by a thread; reads until a line equal to `@@break-check ready` (trailing `\r` ignored) within `start_timeout`. Before ready: a `refusal` match raises `Refused` with the start output's tail; exit, timeout or an `infrastructure` match raise `NotStarted` with the reason (`"exited with <status>"`, `"not ready after <n>s"`, `"infrastructure"`), the group stopped.
    - `run(tests, changed:)`: writes `{"id" => SecureRandom.hex(8), "tests" => tests, "changed" => changed}` as one JSON line; collects lines until `/\A@@break-check done (\h+) (0|1|cold)\r?\z/` with this id; `"0"` → `:passed`, `"1"` → `:failed`, `"cold"` → `:cold`; the done line is not in `output`. No done within `profile.timeout` → group stopped, `:timed_out`. End of output or `EPIPE`/`IOError` on writing → `:died`. After `:timed_out` or `:died`, `alive?` is false.
    - `stop`: closes stdin, waits up to 5 s, then KILLs the group.
  - `fake_server.rb`: at start appends a line to `.server_starts` and writes its pid to `.server_pid`; reads `.server_mode` (if present) for its start: `never_ready` (sleeps), `refuse` (prints `Another mix test run is using this partition`, sleeps), `exit` (exits 3), `exit_after_ready`. Prints ready, then per request reads `mode=` from `lib/*.ex` as `fake_tests.rb` does and acts: `pass`, `fail`, `compile`, `big`, `server_misses` (passes), `cold` (status `cold`), `die` (exits mid-request), `hang` (sleeps), `crlf` (done line ends `\r\n`), `spoof` (prints `@@break-check done 00000000 0` first), `ready_again` (prints `@@break-check ready` then fails), `leak` (the first request after a broken one writes `.leaked`; while `.leaked` exists every request fails), `count_ledger` (fails, naming `test ledger has <n> (ATest)` with the ledger's line count). Start mode `wrong_id` answers every request with id `00000000` (for the kit's test).

- [ ] **Step 1: `ServerExecutorTest` includes `ExecutorContract`** (with `make_executor` starting a `ServerExecutor` over `FakeProfile.call(server: true)`) and adds:
  - `test_ready_comes_before_any_request` and `test_start_output_with_a_refusal_raises_refused`, `test_a_server_never_ready_raises_not_started_and_is_stopped`, `test_a_server_that_exits_before_ready_raises_not_started`;
  - `test_cold_status_comes_back_as_cold`, `test_a_server_dying_mid_request_is_died_and_not_alive`;
  - `test_a_done_line_with_another_id_is_output` (mode `spoof`: `:passed`, output includes the spoofed line);
  - Review Focus 1, `test_a_done_line_ending_in_crlf_is_read`; 2, `test_ready_mid_request_is_output` (mode `ready_again` → `:failed`, output includes the ready line); 3, covered by the contract's `big`; 4, `test_a_server_gone_after_ready_makes_the_first_request_died` (`.server_mode` `exit_after_ready` → `:died`, no exception).
- [ ] **Step 2: Run it:** FAIL.
- [ ] **Step 3: Implement both files.**
- [ ] **Step 4: Run it, then `all.rb`:** PASS.
- [ ] **Step 5: Commit** `feat: a ServerExecutor speaks the break-check server protocol`.

### Task 8: Chunks, held proofs, the closing green run and the cold queue

**Files:**
- Modify: `scripts/break_check/scheduler.rb`, `scripts/break_check/run.rb`
- Test: `scripts/test_break_check/scheduler_test.rb`, `scripts/test_break_check/cli_test.rb`

**Interfaces:**
- Consumes: `ServerExecutor` (Task 7), `Worker` (Task 2).
- Produces:
  - `Scheduler.chunks(breaks, workers)` → `[[Break]]`: breaks grouped by `tests` in first-seen order, each group sliced to at most `(breaks.size / workers.to_f).ceil`, largest first (stable).
  - `Scheduler.new(profile:, workers:, ledger:, output:, make_cold:)`: `make_cold` is a lambda `->(worker) { ColdExecutor }`. Per chunk, on one worker: baseline (`run(tests, changed: [])`), each break (swap, `run(tests, changed: [brk.file])`), and, when `worker.executor.server?`, the closing green run.
  - From a server: a `caught` is held (not written, not printed) until its chunk's closing run passes, then each is recorded and its line printed; `not_caught`, `doesnt_compile` and status `:cold` go to the cold queue; `inconclusive` (timeout, refusal, unreadable output) is final. A red closing run drops the chunk's held proofs and sends the chunk's breaks to the cold queue.
  - The cold queue runs after every worker's executor is replaced by `make_cold.(worker)` (servers stopped): its breaks re-chunked, each chunk's baseline cold first; their outcomes are final and a `caught` is written at once, as today.
  - A red baseline anywhere raises `Refused` with the exact copy in Global Constraints, after chunks already closed are recorded.

- [ ] **Step 1: Write the tests** (scheduler over `TreeWorker`, the server executor over `fake_server.rb`):
  - `test_chunks_group_by_tests_split_at_the_ceiling_largest_first`: 5 breaks on set X, 1 on set Y, 2 workers → sizes `[3, 2, 1]`, X's before Y's.
  - `test_a_servers_caught_is_written_only_after_the_closing_green_run`: a `count_ledger`-style probe in the fake server (mode `count_ledger` printing the ledger's line count) on the second break of a chunk names 0 lines; after `call`, the ledger holds both.
  - `test_a_red_closing_run_drops_the_chunks_proofs_and_reruns_them_cold`: chunk `[fail, leak]` → `.leaked` makes the closing run red; outcomes come from cold runs (`fake_tests.rb`): `fail` caught, `leak` not caught; `.server_starts` has 2 lines (restarted).
  - `test_a_servers_not_caught_is_confirmed_cold`: mode `server_misses` → final `:caught` from the cold run, ledger has it.
  - `test_doesnt_compile_and_cold_from_a_server_rerun_cold`: modes `compile`, `cold` → cold verdicts.
  - `test_the_cold_queue_starts_with_a_cold_baseline_and_runs_after_the_server_stops`: the fake server's process is gone (`.server_pid` checked dead) before the first cold run of the queue writes `.invoked`.
  - `test_a_red_baseline_mid_run_keeps_closed_chunks_and_refuses`: set A's chunk caught; set B's baseline red → `Refused` with `the tests are not green before their breaks (test/b_test.exs):`; the ledger holds A's proof.
  - In `cli_test.rb`: `test_each_set_of_tests_is_green_before_its_breaks_run` keeps passing (exit 2).
- [ ] **Step 2: Run them:** FAIL.
- [ ] **Step 3: Implement**; `Run` builds the worker's executor as a `ServerExecutor` when `profile.server`, a `ColdExecutor` otherwise.
- [ ] **Step 4: Run them, then `all.rb`:** PASS.
- [ ] **Step 5: Commit** `feat: only a server's caught is kept, once a green run vouches for it; the rest reruns cold`.

### Task 9: Falling back to cold, server deaths, `--cold`

**Files:**
- Modify: `scripts/break_check/scheduler.rb`, `scripts/break_check/run.rb`, `scripts/break_check/cli.rb`
- Test: `scripts/test_break_check/scheduler_test.rb`, `scripts/test_break_check/cli_test.rb`

**Interfaces:**
- Produces:
  - A server's `start` raising `NotStarted` → the line `server didn't start (<reason>): running cold`, and the worker runs cold for the rest of the run; `Refused` propagates (exit 2).
  - A request `:timed_out` → the break `inconclusive` (`timed out after <n>s`), the worker's server replaced by a new started one.
  - A request `:died` → its break to the cold queue, the chunk's held proofs dropped and its breaks queued cold, a new server started; two `:died` in a row (a passing request resets the count) → the worker runs cold for the rest of the run.
  - CLI `--cold` (no argument; also with `--stale --replay`): every run uses a `ColdExecutor`. `Run.new(profile:, out:, cold: false)`.

- [ ] **Step 1: Write the tests:**
  - `test_a_server_that_wont_start_falls_back_to_cold`: `.server_mode` `never_ready`, `start_timeout` 1 → the exact line with `not ready after 1s`, outcomes from cold runs.
  - `test_a_refusal_before_ready_exits_2` (CLI).
  - `test_a_timed_out_request_is_inconclusive_and_the_server_restarts`: mode `hang` on one break, `pass` on the next → `.server_starts` 2 lines.
  - `test_a_death_queues_the_break_and_the_chunk_cold`; `test_two_deaths_in_a_row_run_the_rest_cold` (`.server_starts` stops growing; later breaks from `fake_tests.rb`).
  - `test_cold_runs_every_break_with_the_command`: `--cold` with a server profile → `.server_starts` absent.
  - Review Focus 5, `test_an_interrupt_while_the_server_starts_stops_its_group`: CLI in a child process, `.server_mode` `never_ready`, TERM once `.server_starts` exists → its pid (fake server writes `.server_pid`) gone, `.breaks/child` absent.
- [ ] **Step 2: Run them:** FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them, then `all.rb`:** PASS.
- [ ] **Step 5: Commit** `feat: a server that won't start or keeps dying falls back to cold, and --cold runs cold`.

### Task 10: The protocol test kit and the Minitest end-to-end fixture

**Files:**
- Create: `scripts/test_break_server/kit.rb`, `scripts/test_break_server/fixtures/minitest/` (`lib/calc.rb`, `test/calc_test.rb`, `.break-check.json` with one `minitest` profile, `breaks.json` with 3 breaks: one caught, one not caught, one that doesn't compile), `scripts/test_break_check/kit_test.rb`, `scripts/test_break_check/end_to_end_test.rb`
- Modify: `.break-check.json` (the `minitest` profile's `watched` gains `plugins/engineering-review/scripts/test_break_server/kit.rb`)

**Interfaces:**
- Consumes: `ColdExecutor`, `ServerExecutor`, `Scheduler`'s classification, `Profiles.load` (Tasks 1–9).
- Produces: `ruby kit.rb --root DIR --profile NAME [--partition N]`, reading `DIR/kit.json`: `{"breaks": "<breaks file>", "spoof_test": "<a test file printing '@@break-check done 00000000 0'>", "cold_change": "<a file the server must answer cold for>"}`. Prints one `ok <check>` or `FAIL <check>: <why>` line per check and exits 0 only when all pass. The checks, from the spec: expected verdicts and failing names from cold runs; ready once before any `done`; own-id `done` despite the spoof test; server verdicts and names equal cold, breaks in file order and in reverse; a green request after each break is green; `cold` for `cold_change`; EOF stops it within 5 s between requests and mid-request, no process left in its group. The kit swaps through a `TreeWorker`, so a killed kit is recovered by the next runner command.

- [ ] **Step 1: Write `kit_test.rb`**: a fixture built in `with_repo` whose profile's server is `fake_server.rb` → exit 0, every line `ok`; the same with a broken server → exit 1 and `FAIL` naming the own-id check (`.server_mode` `wrong_id`, defined in Task 7).
- [ ] **Step 2: Write `end_to_end_test.rb`**: copies `fixtures/minitest` to a temp dir and runs the real CLI with its `breaks.json` → exit 1, the summary `1 caught, 1 not caught, 1 doesn't compile, 0 inconclusive`, one ledger line. (Increment 6 adds `--jobs 2` to it.)
- [ ] **Step 3: Run both:** FAIL.
- [ ] **Step 4: Implement `kit.rb` and the fixture.**
- [ ] **Step 5: Run both, then `all.rb`:** PASS.
- [ ] **Step 6: Commit** `feat: a protocol test kit for break-check servers, and a Minitest end-to-end fixture`.

### Task 11: The contract, `server.md` and the skill

**Files:**
- Modify: `plugins/engineering-review/skills/break-check/contract.md`, `plugins/engineering-review/skills/break-check/SKILL.md`, `plugins/engineering-review/.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json` (0.25.0)
- Create: `plugins/engineering-review/skills/break-check/server.md`

- [ ] **Step 1: `contract.md`**, as the spec's "The skill and the contract" lists for 2a: the `server` field in the `.break-check.json` table; a "The protocol" section; Internals gains partitions claimed, chunks, the closing green run and held proofs (item 10 for server proofs), the cold queue, a red baseline mid-run, the fallback and `--cold`; "Its tests" gains the cases of Tasks 5–10; the reference implementation lists the new files. `parallel`, `worker_owned` and `--jobs` wait for increment 6.
- [ ] **Step 2: `server.md`**: what a server prints and reads, the statuses, getting back to start before `done`, EOF, a repo-local server named by a relative path, and running the kit on it.
- [ ] **Step 3: `SKILL.md`**: `--cold` in the flags; a profile with a server starts it once per run; result lines come per chunk; `server didn't start` means the run went cold.
- [ ] **Step 4: Run every check in Global Constraints** (`check_plugin.py` reads the skill folder: a new `server.md` must pass it, or the check learns it here). Expected: all green.
- [ ] **Step 5: Commit** `docs: the break-check contract, skill and server guide describe server mode`.

### Task 12: PR B ready

- [ ] **Step 1: Break-check PR B's branches** with this checkout's runner: `--uncovered <PR A's branch>`, breaks files under `.breaks/` until every listed line holding a branch has a fresh proof, then `--stale --replay` until `0 stale`.
- [ ] **Step 2: Rebase on PR A's branch**, run every check, push, and open PR B on it: `Break check speed (2a/8, part 2 of 2): server mode, partition claims and the protocol kit`, its description per `cadre:pr-description`, Break checks from `--table <PR A's branch>`.
