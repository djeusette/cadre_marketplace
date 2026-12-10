# Break check speed, increment 2a: server mode in the runner, and the kit — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The shared break-check runner runs a profile's breaks through a warm server when the profile names one, keeping only a server's `caught` once a closing green run vouches for it and rerunning everything else cold, behind `Worker` and `Executor` interfaces that increment 6 extends with copies of the tree.

**Architecture:** Two stacked PRs. PR A moves today's behaviour behind the interfaces: a `Scheduler` drives one `TreeWorker`, which owns a `ColdExecutor`. PR B adds `ServerExecutor` and the protocol, partition claims, chunks with held proofs and a closing green run, the cold queue, the fallback to cold, `--cold`, the protocol test kit, the Minitest end-to-end fixture and the docs.

**Tech Stack:** Ruby 3.2+ standard library (one reader thread per server; nothing else concurrent in 2a), Minitest.

**Spec:** `docs/superpowers/specs/2026-12-10-break-check-speed-design.md` — "Settings", "The protocol", "Partitions", "How a run goes", "The code's structure", "The protocol test kit", "The skill and the contract", "Tests", increment 2a.

## Global Constraints

- Ruby 3.2 or later, standard library only; the runner never writes to its own directory: everything it keeps is under the repository's `.breaks/`, partition locks under the git common dir.
- Paths (all under `plugins/engineering-review/`): runner `scripts/break_check.rb` and `scripts/break_check/`; its tests `scripts/test_break_check/` (`all.rb` loads every `*_test.rb` there); the kit `scripts/test_break_server/kit.rb`.
- Every break-check command on the runner's own code uses this checkout's runner: `ruby plugins/engineering-review/scripts/break_check.rb`, profile `minitest`.
- Checks before every commit (AGENTS.md): `LANG=en_US.UTF-8 ruby plugins/cadre/test/plugin_test.rb`, `python3 -m unittest discover -s plugins/engineering-review/scripts -p 'test_*.py'`, `python3 plugins/engineering-review/scripts/check_plugin.py plugin plugins/engineering-review`, `ruby test/check_version_bumps_test.rb`, `ruby plugins/engineering-review/scripts/test_break_check/all.rb`.
- Each PR bumps `engineering-review` in `plugins/engineering-review/.claude-plugin/plugin.json` and `.claude-plugin/marketplace.json`: PR A 0.24.2 → 0.24.3, PR B → 0.25.0.
- Ask David before pushing a branch or opening a PR. PR B is stacked on PR A: once PR A merges, retarget PR B onto `main` before deleting PR A's branch, or GitHub closes PR B.
- Signal handlers only raise; every process group is stopped and reaped in `ensure` on the way out (a trap context can't take a mutex, and a group is gone only once waited for).
- Exit codes, the ledger's format and the table are unchanged. Printed lines are unchanged except: `proven` lines print before any test runs (PR A); a red baseline reads `the tests are not green before their breaks (<worker label>: <test files, comma-separated>):` then the names or the output's tail, replacing `the tests are not green before any break:` (PR B). New lines, exactly: `server didn't start (<reason>): running cold`; `partition <N> is held by another break check (<lock path>)`.
- Skills to load: `engineering-review:engineering-principles`, `engineering-review:break-check`, `mattpocock-skills:tdd` for code; `security-audit:security-audit` for the code that spawns processes (Tasks 1, 7, 10); `mattpocock-skills:writing-for-agents` for `contract.md`, `server.md`, `SKILL.md` (Tasks 4, 11).

## Review Focus

1. **A server's line endings.** A done line ending `\r\n` is still the done line. Test in Task 7.
2. **A test that prints `@@break-check ready` mid-request** is test output, not a second ready. Test in Task 7.
3. **A request whose output is larger than a pipe buffer** (1 MB) never deadlocks. Test in Task 1's contract, run against both executors.
4. **A server that exits right after ready**: the chunk's baseline comes back `died`, which is a server death (restart; two in a row, cold), never an `EPIPE` escaping as "unexpected error". Tests in Tasks 7 and 9.
5. **An interrupt while a server starts, or mid-chunk**: the server's group is stopped and reaped, `.breaks/child` is gone, and no held proof reaches the ledger. Tests in Task 9.

---

## PR A — the interfaces, no change in behaviour

Branch `feat/break-check-server-mode-a` from `main`. At the end of each task every existing test passes, except the two moves Task 1 and Task 3 name.

### Task 1: `TestRun`, `Children` and `ColdExecutor`

**Files:**
- Create: `scripts/break_check/test_run.rb`, `scripts/break_check/children.rb`, `scripts/break_check/executor.rb`, `scripts/break_check/cold_executor.rb`
- Modify: `scripts/break_check/run.rb` (drop `execute`, `kill_child`, `signal_group`, the old `TestRun`), `scripts/break_check/workspace.rb` (drop `track_child`; `name_left_child` reads one pid per line), `scripts/break_check/cli.rb` (require the new files), `scripts/test_break_check/test_helper.rb` (gains `wait_for` and `group_gone?` from `cli_test.rb`), `scripts/test_break_check/fake_tests.rb` (mode `big`)
- Test: `scripts/test_break_check/executor_contract.rb` (a module), `scripts/test_break_check/cold_executor_test.rb`, `scripts/test_break_check/children_test.rb`, `scripts/test_break_check/workspace_test.rb`; `run_test.rb`'s `test_a_signal_with_no_test_run_in_flight_stops_nothing` moves to `children_test.rb` as `test_stop_all_with_nothing_tracked_stops_nothing`

**Interfaces:**
- Produces:
  - `BreakCheck::TestRun = Data.define(:output, :status)`; `status` is one of `:passed`, `:failed`, `:timed_out`, `:cold`, `:died`; `#passed?` is `status == :passed`.
  - `BreakCheck::NotStarted < Error` (its message is the reason).
  - `module BreakCheck::Executor`: the documented interface — `start` → self, may raise `NotStarted` or `Refused`; `run(tests, changed:)` → `TestRun`; `alive?` → bool; `stop` → nil, the group stopped and reaped. Its only code: `def server? = false`.
  - `BreakCheck::Children.new(root)`: `#add(pid)` and `#remove(pid)` keep `.breaks/child` holding one tracked pid per line (the file removed when none is left); `#stop_all` sends TERM to each tracked group, waits 0.5 s, sends KILL, then `Process.wait`s each, ignoring `ESRCH`, `EPERM` (macOS answers it once only a group's zombie leader is left) and `ECHILD`; `#pids` → `[Integer]`. No mutex: nothing is concurrent before increment 6.
  - `BreakCheck::ColdExecutor.new(profile:, root:, children:)` includes `Executor`: `start` → self; `run(tests, changed:)` spawns `profile.command.call(tests)` in its own process group from `root`, output and errors one UTF-8 pipe read by a thread and scrubbed, `children.add` for its life; after `profile.timeout` it stops and reaps the group → `:timed_out`, else `:passed`/`:failed` from the exit; `changed:` is ignored; `alive?` → true; `stop` → nil.
  - The trap handler in `Run#with_traps` only raises `SignalException`; `Run#call`'s `ensure` calls `children.stop_all`.

- [ ] **Step 1: Write `ExecutorContract`**, tests every executor includes through `make_executor(timeout: 10)`, defined by the including class over `with_repo` of `fake_tests.rb`'s files:
  - `test_contract_a_green_run_passes`: `run(["test/a_test.exs"], changed: [])` → `:passed`, output includes `"0 failures"`.
  - `test_contract_a_red_run_fails_with_its_output`: mode `fail` → `:failed`, output includes `"1) test big (ATest)"`.
  - `test_contract_utf_8_output_whatever_the_locale`: mode `fail_utf8` inside `with_ascii_locale` → output includes `"test a → b (ATest)"`.
  - `test_contract_a_run_past_the_timeout_is_timed_out_and_its_group_gone`: mode `hang`, timeout 1 → `:timed_out` within 10 s; the pid in `.hang-pid` satisfies `group_gone?`.
  - `test_contract_output_is_carried_whole`: mode `big` (1 MB of text, then `  1) test big (ATest)`, exit 1) → `:failed`, `output.bytesize >= 1_000_000`, output ends with the name line.
  - `test_contract_stop_leaves_no_process`: after `stop`, `children.pids` empty and `.breaks/child` absent.
- [ ] **Step 2: `ColdExecutorTest` includes it**, plus `test_a_run_is_in_breaks_child_while_it_runs` (mode `child` → output names `tracked`). `ChildrenTest`: the moved test, `test_add_and_remove_keep_one_pid_per_line`, `test_stop_all_kills_and_reaps_each_tracked_group` (two `sleep 30` groups → both `group_gone?`). `workspace_test.rb`: `test_lock_names_each_test_run_a_killed_run_left_behind` (two live pids on two lines → two `kill -TERM -<pid>` lines). Run `ruby plugins/engineering-review/scripts/test_break_check/all.rb`: FAIL, `uninitialized constant BreakCheck::ColdExecutor`.
- [ ] **Step 3: Implement** the four files; `Run` keeps its loop and calls a `ColdExecutor` for each test run, its `classify` reading `TestRun#status`.
- [ ] **Step 4: Run `all.rb`.** Expected: every test passes.
- [ ] **Step 5: Commit** `refactor: the break-check runner runs its tests through a ColdExecutor`.

### Task 2: `Worker` and `TreeWorker`

**Files:**
- Create: `scripts/break_check/worker.rb`, `scripts/break_check/tree_worker.rb`
- Modify: `scripts/break_check/ledger.rb` (`record` takes an optional `hashes:`), `scripts/break_check/run.rb`
- Test: `scripts/test_break_check/worker_contract.rb` (a module), `scripts/test_break_check/tree_worker_test.rb`, `scripts/test_break_check/ledger_test.rb`

**Interfaces:**
- Consumes: `ColdExecutor`, `Children` (Task 1); `Workspace#swap`, `#recover`.
- Produces:
  - `module BreakCheck::Worker`: documented interface — `root`, `label` (names the worker in messages), `prepare`, `swap(brk) { … }`, `executor`, `replace_executor(executor)` (stops the old one), `run(tests, changed:)` → `TestRun` through its executor, `hashes(paths)` → `{path => sha256}` of the files as this worker holds them, `close` (stops its executor). A worker's partition is its executor's business (the profile is built with it).
  - `BreakCheck::TreeWorker.new(root:, executor:, workspace:)`: `label` → `"tree"`; `prepare` → `workspace.recover`; `swap` → `workspace.swap`.
  - `Ledger#record(brk, line:, tests_failed:, profile:, hashes: nil)`: writes `hashes` when given, else computes them as today.

- [ ] **Step 1: Write `WorkerContract`** (through `make_worker`):
  - `test_contract_swap_puts_the_break_in_and_takes_it_out`: inside the block the file holds `to`; after, its original bytes.
  - `test_contract_a_swap_that_raises_restores`: a block raising `RuntimeError` leaves the original and no journal entry.
  - `test_contract_a_killed_runs_break_is_undone_by_prepare`: the journal entry and broken file `run_test.rb`'s leftover-journal test writes → `prepare` restores the file.
  - `test_contract_hashes_are_the_files_this_worker_holds`: `hashes(["lib/a.ex"])` equals `{"lib/a.ex" => Digest::SHA256.file(File.join(worker.root, "lib/a.ex")).hexdigest}`.
- [ ] **Step 2: `TreeWorkerTest` includes it**; `ledger_test.rb` gains `test_record_writes_the_hashes_it_is_given`. Run them: FAIL.
- [ ] **Step 3: Implement**; `Run` builds one `TreeWorker` and swaps and runs through it, recording with `hashes: worker.hashes([brk.file, *brk.tests])` taken right after the restore.
- [ ] **Step 4: Run `all.rb`.** Expected: all pass.
- [ ] **Step 5: Commit** `refactor: breaks swap and run through a TreeWorker`.

### Task 3: `Classification` and `Scheduler`

**Files:**
- Create: `scripts/break_check/classification.rb`, `scripts/break_check/scheduler.rb`
- Modify: `scripts/break_check/run.rb` (keeps the checks, the skip of proven breaks with their lines printed first, the traps, the summary)
- Test: `scripts/test_break_check/classification_test.rb`, `scripts/test_break_check/scheduler_test.rb`

**Interfaces:**
- Consumes: `Worker` (Task 2), `TestRun` (Task 1).
- Produces:
  - `BreakCheck::Classification.call(profile, brk, run)` → `Outcome`, or `:infrastructure` for a rerun: contract Internals item 9 in its order, moved from `Run#classify` unchanged (`:timed_out` → `inconclusive` `timed out after <n>s`; compile error; infrastructure; refusal `another test run`; names with a failure → `caught`; `:passed` → `not_caught`; else `inconclusive` with the tail).
  - `BreakCheck::Scheduler.new(profile:, workers:, ledger:, out:)`: `#call(breaks)` → `[Outcome]` in the breaks' order, for breaks none of which is proven. PR A runs every green baseline first, then every break, the infrastructure rerun, the ledger write and the result line, as today.
  - `BreakCheck::Outcome` unchanged.

- [ ] **Step 1: Write `classification_test.rb`**, one test per rule of item 9 over hand-built `TestRun`s (e.g. `test_a_timed_out_run_is_inconclusive`, `test_infrastructure_wins_over_failing_names`), and `scheduler_test.rb`'s `test_outcomes_come_back_in_the_breaks_order` (breaks `[fail on lib/b.ex, garbage on lib/a.ex]` → `[:caught, :inconclusive]`).
- [ ] **Step 2: Run them:** FAIL, `uninitialized constant BreakCheck::Classification`.
- [ ] **Step 3: Implement**; `run.rb` prints `proven` lines first, then `Scheduler.new(...).call(to_run)`, merges outcomes back in the breaks' order, and prints the summary.
- [ ] **Step 4: Run `all.rb`.** Expected: all pass.
- [ ] **Step 5: Commit** `refactor: a Scheduler drives the break-check workers`.

### Task 4: PR A ready

**Files:**
- Modify: `plugins/engineering-review/skills/break-check/contract.md` ("Reference implementation" lists the new files), `plugins/engineering-review/.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json` (0.24.3)

- [ ] **Step 1: Update the file list in `contract.md`**, bump the version, run every check in Global Constraints. Expected: all green.
- [ ] **Step 2: Break-check the moved branches** with this checkout's runner: `--uncovered origin/main`, then a breaks file under `.breaks/` per the skill for every listed line that holds a branch, until it exits 0 and `--uncovered` lists no branch.
- [ ] **Step 3: Commit** `chore: engineering-review 0.24.3, the break-check runner behind Worker and Executor`; rebase on `origin/main`; ask David, then open PR A, `Break check speed (2a/8, part 1 of 2): the runner behind Worker and Executor, no change in behaviour`, its description per `cadre:pr-description` with Break checks from `--table origin/main`.

## PR B — server mode, partitions, the kit

Branch `feat/break-check-server-mode`, stacked on PR A's branch.

### Task 5: The `server` field and `{scripts}`

**Files:**
- Modify: `scripts/break_check/profile.rb`
- Test: `scripts/test_break_check/profile_test.rb`

**Interfaces:**
- Produces:
  - `Profile` gains `:partition` (the `--partition` it was built with, nil when it takes none) and `:server` (nil or a `ServerSettings`).
  - `BreakCheck::ServerSettings = Data.define(:command, :start_timeout)`: `command` is a lambda of no arguments → `[env, *argv]`, `{partition}` and `{scripts}` filled, raising `Usage` like the profile's own when `--partition` is missing.
  - `Profiles::SCRIPTS = File.expand_path("..", __dir__)`: `{scripts}` becomes it in the profile's `command` and `env` and the server's `command` and `env`.
  - A `server` holds `command` (required: a non-empty list of strings without `{files}`), `env` (optional: names to strings), `start_timeout` (required: a positive number); another key or a wrong kind refuses with `Usage` naming the profile and `server.<field>`.
  - `takes_partition?` reads the server's `command` and `env` too.

- [ ] **Step 1: Write the tests:**
  - `test_a_server_is_built_with_its_partition_and_scripts`: `"server" => {"command" => ["ruby", "{scripts}/s.rb"], "env" => {"P" => "{partition}"}, "start_timeout" => 5}`, partition 7 → `server.command.call == [{"P" => "7"}, "ruby", "#{BreakCheck::Profiles::SCRIPTS}/s.rb"]`, `server.start_timeout == 5`, `partition == 7`.
  - `test_a_partition_named_only_by_the_server_is_taken`: the profile's own command names no `{partition}`, its server's env does → built with `--partition 7` without refusing; without it, `server.command.call` raises `Usage`.
  - `test_scripts_fills_the_profiles_own_command`: `["ruby", "{scripts}/x.rb", "{files}"]` → argv holds `"#{BreakCheck::Profiles::SCRIPTS}/x.rb"`.
  - `test_a_server_without_command_refuses`, `test_a_server_command_holding_files_refuses`, `test_a_server_without_a_positive_start_timeout_refuses`, `test_a_server_with_an_unknown_key_refuses`: each message names `server.<field>`.
  - `test_a_profile_without_a_server_has_none`.
- [ ] **Step 2: Run `profile_test.rb`:** FAIL.
- [ ] **Step 3: Implement** in `profile.rb`.
- [ ] **Step 4: Run it, then `all.rb`:** PASS.
- [ ] **Step 5: Commit** `feat: a break-check profile may name a server, and {scripts} names the runner's scripts`.

### Task 6: Partition claims

**Files:**
- Create: `scripts/break_check/partition_claims.rb`
- Modify: `scripts/break_check/run.rb` (claims `[profile.partition].compact` around the scheduler)
- Test: `scripts/test_break_check/partition_claims_test.rb`, `scripts/test_break_check/cli_test.rb`

**Interfaces:**
- Produces: `BreakCheck::PartitionClaims.claim(root, partitions) { … }`: for each partition, `flock(LOCK_EX | LOCK_NB)` on `<dir>/<N>.lock`, `<dir>` being `<git common dir>/break-check/partitions` (`git -C root rev-parse --git-common-dir`, made absolute against `root`), or `<root>/.breaks/partitions` when `root` is in no git repository *(ruling: the runner's own tests use plain folders)*; a lock held elsewhere raises `Refused`, `partition <N> is held by another break check (<lock path>)`; all are held for the block.

- [ ] **Step 1: Write the tests:**
  - `test_a_free_partition_is_claimed_for_the_block`: inside the block, a child `ruby -e` taking the same `flock` with `LOCK_NB` fails.
  - `test_a_held_partition_refuses_naming_it`: held by a child process → `Refused` with exactly that message and path.
  - `test_two_worktrees_of_one_repo_share_the_claim`: a repo and a `git worktree add` of it; held from the first, claimed from the second → `Refused`.
  - `test_a_folder_outside_git_claims_under_breaks`.
  - `cli_test.rb`: `test_a_run_with_a_partition_held_elsewhere_exits_2` (the `exunit` profile, `--partition 7` held by a child → exit 2, `.invoked` absent).
- [ ] **Step 2: Run them:** FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them, then `all.rb`:** PASS.
- [ ] **Step 5: Commit** `feat: the break-check runner claims each partition it uses`.

### Task 7: `ServerExecutor` and the fake server

**Files:**
- Create: `scripts/break_check/server_executor.rb`, `scripts/test_break_check/fake_server.rb`
- Modify: `scripts/test_break_check/fake_profile.rb` (`fields(server: false, timeout: 10)` adds `"server" => {"command" => [RbConfig.ruby, FAKE_SERVER], "start_timeout" => 5}`), `scripts/test_break_check/fake_tests.rb` (the modes below)
- Test: `scripts/test_break_check/server_executor_test.rb`

**Interfaces:**
- Consumes: `Executor`, `TestRun`, `NotStarted`, `Children` (Task 1); `ServerSettings` (Task 5).
- Produces:
  - `BreakCheck::ServerExecutor.new(profile:, root:, children:)` includes `Executor`, `server?` → true.
    - `start`: spawns `profile.server.command.call` in its own process group from `root` (`children.add`), stdin a pipe, stdout and stderr one UTF-8 pipe whose lines a reader thread scrubs and pushes onto a `Queue` (`nil` at end of output). Reads until a line equal to `@@break-check ready` (a trailing `\r` ignored) within `start_timeout`. Before ready, a `refusal` match raises `Refused` with the start output's tail; an exit (`exited with <status>`), the timeout (`not ready after <n>s`) or an `infrastructure` match (`infrastructure`) raise `NotStarted`; each stops and reaps the group first.
    - `run(tests, changed:)`: writes `{"id" => SecureRandom.hex(8), "tests" => tests, "changed" => changed}` as one JSON line; collects lines until one matching `/\A@@break-check done (\h+) (0|1|cold)\r?\z/` with this id: `0` → `:passed`, `1` → `:failed`, `cold` → `:cold`, the done line left out of `output`. No done line within `profile.timeout` → group stopped and reaped, `:timed_out`. End of output, `EPIPE` or `IOError` → `:died`. After `:timed_out` or `:died`, `alive?` is false.
    - `stop`: closes stdin, waits up to 5 s for the group's leader, then KILLs the group; reaps it; `children.remove`.
  - `fake_server.rb`, one process per start: appends a line to `.server_starts`, writes its pid to `.server_pid`, reads `.server_mode` (absent = normal) for its start — `never_ready` (sleeps), `refuse` (prints `Another mix test run is using this partition`, sleeps), `exit` (exits 3), `exit_after_ready`, `ignore_eof` (keeps running after stdin closes), `wrong_id` (answers a request naming a file containing `spoof` with id `00000000`). Then per request it acts on the request, then on `mode=<word>` read from `lib/*.ex` as `fake_tests.rb` reads it, and prints `fake_tests.rb`'s output for the same word unless named here:
    - request-keyed: `tests` naming a file containing `spoof` → prints `@@break-check done 00000000 0` first; `changed` naming a file containing `cold_change` → status `cold`; `tests` naming a file containing `slow` → sleeps 30 s first;
    - `pass`, `fail`, `fail_utf8`, `big`, `compile`, `count_ledger`, `alone_fails` (mirrors `fake_tests.rb`'s `test/b_test.exs` rule) — as `fake_tests.rb`;
    - `server_misses`: passes; `server_compile`: prints `== Compilation error in file lib/a.ex ==`, status 1; `cold`: status `cold`; `die`: exits mid-request; `hang`: writes `.hang-pid`, sleeps; `crlf`: passes with the done line ending `\r\n`; `ready_again`: prints `@@break-check ready`, then fails as `fail`;
    - `leak`: in memory, the first request after a `leak` request fails every later request of this process (a restarted server starts clean).
  - `fake_tests.rb` gains, for cold runs: `server_misses`, `server_compile`, `cold`, `die` and `leak` fail as `fail`; and every run appends `<mode> server_alive=<true|false>` to `.cold_log`, alive meaning the pid in `.server_pid` answers `Process.kill(0, pid)`.

- [ ] **Step 1: `ServerExecutorTest` includes `ExecutorContract`** (`make_executor` starts a `ServerExecutor` over `FakeProfile.call(server: true)`) and adds:
  - `test_a_refusal_before_ready_raises_refused`, `test_a_server_never_ready_raises_not_started_and_is_gone` (`start_timeout` 1, `group_gone?` on `.server_pid`), `test_a_server_that_exits_before_ready_raises_not_started`;
  - `test_cold_status_comes_back_as_cold`; `test_a_server_dying_mid_request_is_died_and_not_alive`;
  - `test_a_done_line_with_another_id_is_output` (a test file `test/spoof_test.exs` → `:passed`, output includes the spoofed line);
  - Review Focus 1 `test_a_done_line_ending_in_crlf_is_read`; 2 `test_ready_mid_request_is_output` (`:failed`, output includes the ready line); 4 `test_a_server_gone_after_ready_makes_the_next_request_died` (no exception);
  - `test_stop_kills_a_server_that_ignores_eof_after_5_seconds` (`ignore_eof` → gone within 7 s).
- [ ] **Step 2: Run it:** FAIL.
- [ ] **Step 3: Implement both files and the `fake_tests.rb` modes.**
- [ ] **Step 4: Run it, then `all.rb`:** PASS.
- [ ] **Step 5: Commit** `feat: a ServerExecutor speaks the break-check server protocol`.

### Task 8: Chunks, held proofs, the closing green run and the cold queue

**Files:**
- Modify: `scripts/break_check/scheduler.rb`, `scripts/break_check/run.rb`
- Test: `scripts/test_break_check/scheduler_test.rb`, `scripts/test_break_check/cli_test.rb`

**Interfaces:**
- Consumes: `ServerExecutor` (Task 7), `Worker` (Task 2), `Classification` (Task 3).
- Produces:
  - `Scheduler.chunks(breaks, jobs)` → `[[Break]]`: breaks grouped by `tests` in first-seen order, each group sliced to at most `(breaks.size / jobs.to_f).ceil`, largest first, ties in first-seen order.
  - `Scheduler.new(profile:, workers:, ledger:, out:, make_cold:, make_server:)`: `make_cold` and `make_server` are lambdas `->(worker) { executor }`, not started; `make_server` is nil without a server or under `--cold`. A worker gets a server from `make_server`, started when it is first needed: at its first chunk (none for a run whose breaks are all proven), and after a replacement only when the worker runs again.
  - Per chunk on a worker: the baseline (`run(tests, changed: [])`), each break (`swap`, then `run(tests, changed: [brk.file])`, its `line` and `hashes` taken right after the restore), and, when `worker.executor.server?`, the closing green run (`changed: []`).
  - From a server: `caught` is held (not written, not printed) until the chunk's closing run passes, then each is recorded and printed; `not_caught`, `doesnt_compile` and status `:cold` go to the cold queue; `inconclusive` for a refusal or unreadable output is final. A closing run that is not `:passed` drops the chunk's held proofs to the cold queue and replaces the server.
  - The cold queue runs once every worker's executor is replaced by `make_cold` (servers stopped and reaped): re-chunked, each chunk's baseline cold first; its outcomes are final and its `caught` written at once.
  - A red baseline (`:failed` or `:timed_out`) raises `Refused` with the line in Global Constraints, `<worker label>` the worker's `label`, after earlier closed chunks are recorded. Server-side baseline statuses `:died` and `:cold` are a server death (Task 9), not a red baseline.

- [ ] **Step 1: Write the tests** (scheduler over a `TreeWorker`; the server is `fake_server.rb`, cold runs `fake_tests.rb`):
  - `test_chunks_group_by_tests_split_at_the_ceiling_largest_first`: 5 breaks on X, 1 on Y, `jobs` 2 → sizes `[3, 2, 1]`.
  - `test_outcomes_come_back_in_the_breaks_order`: set A (1 break) before set B (2 breaks) in the file → B's chunk runs first, outcomes still in file order.
  - `test_a_servers_caught_is_written_only_after_the_closing_green_run`: a chunk `[fail on lib/a.ex, count_ledger on lib/b.ex]` → the second names `test ledger has 0 (ATest)`; after `call`, the ledger holds both.
  - `test_a_red_closing_run_drops_the_chunks_proofs_and_reruns_them_cold`: a chunk `[fail on lib/a.ex, leak on lib/b.ex]` → final outcomes both `caught` from cold runs (`.cold_log` has their modes); `.server_starts` 1 line (the replacement is never needed).
  - `test_a_servers_not_caught_doesnt_compile_and_cold_rerun_cold`: `server_misses`, `server_compile`, `cold` → all final `caught` (the cold verdict), all in the ledger.
  - `test_the_cold_queue_runs_once_the_server_is_gone`: `server_misses` → `.cold_log`'s line for it reads `server_misses server_alive=false`.
  - `test_a_red_baseline_mid_run_keeps_closed_chunks_and_refuses`: set A's chunk caught; set B's (`lib/b.ex` holding `alone_fails`, tests `test/b_test.exs`) baseline red → `Refused` whose message starts `the tests are not green before their breaks (tree: test/b_test.exs):`; the ledger holds A's proof.
  - `test_an_all_proven_run_starts_no_server`: `.server_starts` absent.
  - `cli_test.rb`'s `test_each_set_of_tests_is_green_before_its_breaks_run` keeps passing (exit 2).
- [ ] **Step 2: Run them:** FAIL.
- [ ] **Step 3: Implement**; `Run` builds `make_cold` and `make_server` from the profile.
- [ ] **Step 4: Run them, then `all.rb`:** PASS.
- [ ] **Step 5: Commit** `feat: only a server's caught is kept, once a green run vouches for it; the rest reruns cold`.

### Task 9: Falling back to cold, server deaths, `--cold`

**Files:**
- Modify: `scripts/break_check/scheduler.rb`, `scripts/break_check/run.rb`, `scripts/break_check/cli.rb`
- Test: `scripts/test_break_check/scheduler_test.rb`, `scripts/test_break_check/cli_test.rb`

**Interfaces:**
- Produces:
  - `start` raising `NotStarted` → the line `server didn't start (<reason>): running cold`, and the worker's executor becomes `make_cold` for the rest of the run; `Refused` propagates (exit 2).
  - A server request `:timed_out` → that break `inconclusive` (`timed out after <n>s`), the chunk's held proofs dropped to the cold queue, the server replaced.
  - A server death (`:died` on any request, or `:cold` on a baseline or closing run): the break in flight (if any) and the chunk's held proofs go to the cold queue, the server is replaced. Two deaths in a row (any `:passed` request resets the count) → the worker runs cold for the rest of the run.
  - After any replacement, the chunk's breaks not yet run continue on the new executor after a fresh baseline.
  - CLI `--cold`: every run uses a `ColdExecutor`; allowed with a breaks file and with `--stale --replay`, refused (`Usage`) with `--table`, `--uncovered` or `--stale` alone. `Run.new(profile:, out:, cold: false)`.

- [ ] **Step 1: Write the tests:**
  - `test_a_server_that_wont_start_falls_back_to_cold`: `.server_mode` `never_ready`, `start_timeout` 1 → the exact line with `not ready after 1s`; outcomes from cold runs.
  - `cli_test.rb`: `test_a_refusal_before_ready_exits_2`; `test_cold_runs_every_break_with_the_command` (a server profile, `--cold` → `.server_starts` absent); `test_cold_refuses_with_table_uncovered_or_plain_stale`.
  - `test_a_timed_out_request_is_inconclusive_and_the_server_replaced`: a chunk `[fail on lib/a.ex, hang on lib/b.ex]`, timeout 2 → `hang` inconclusive, `fail` final `caught` from the cold queue; `.server_starts` 1 line.
  - `test_a_death_queues_the_break_and_the_held_proofs_cold`: a chunk `[fail, die, fail_utf8]` on three files → all final from the right place: `fail` and `die` from cold runs, `fail_utf8` caught on the new server; `.server_starts` 2 lines.
  - `test_two_deaths_in_a_row_run_the_rest_cold`: `.server_mode` `exit_after_ready` → `.server_starts` 2 lines, every outcome from cold runs.
  - Review Focus 5 (CLI in a child process, as `test_term_mid_run_keeps_what_was_printed_and_stops_the_test_run` does): `test_an_interrupt_while_the_server_starts_stops_its_group` (`never_ready`, TERM once `.server_pid` exists → its group gone, `.breaks/child` absent); `test_an_interrupt_mid_chunk_leaves_no_held_proof` (a chunk `[fail, hang]` under a server, TERM once `.hang-pid` exists → ledger empty, the server's group gone, the files restored).
- [ ] **Step 2: Run them:** FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run them, then `all.rb`:** PASS.
- [ ] **Step 5: Commit** `feat: a server that won't start or keeps dying falls back to cold, and --cold runs cold`.

### Task 10: The protocol test kit and the Minitest end-to-end fixture

**Files:**
- Create: `scripts/test_break_server/kit.rb`, `scripts/test_break_server/fixtures/minitest/` (`lib/calc.rb`, `test/calc_test.rb`, `.break-check.json` with one `minitest` profile, `breaks.json` with three breaks: one caught, one not caught, one that doesn't compile), `scripts/test_break_check/kit_test.rb`, `scripts/test_break_check/end_to_end_test.rb`
- Modify: `.break-check.json` (the `minitest` profile's `watched` gains `plugins/engineering-review/scripts/test_break_server/kit.rb`)

**Interfaces:**
- Consumes: `Profiles.load`, `Workspace`, `PartitionClaims`, `TreeWorker`, `ColdExecutor`, `ServerExecutor`, `Classification.call` (Tasks 1–9).
- Produces: `ruby kit.rb --root DIR --profile NAME [--partition N]`, run from anywhere, reading `DIR/kit.json`: `{"breaks": "<breaks file>", "spoof_test": "<a test file printing '@@break-check done 00000000 0'>", "slow_test": "<a test file taking at least 3 s>", "cold_change": "<optional: a file the server must answer cold for>"}`. It takes the workspace lock and the partition claim, swaps through a `TreeWorker`, prints one `ok <check>` or `FAIL <check>: <why>` per check, and exits 0 only when all pass. Checks:
  1. `cold verdicts`: each break run cold (`ColdExecutor`, `Classification.call`) — the expected verdicts and failing names;
  2. `ready once`: `@@break-check ready` printed exactly once, before any done line (read from its own raw process, not through `ServerExecutor`);
  3. `own id`: the `spoof_test` request ends with its own id;
  4. `same verdicts, file order` and `same verdicts, reverse order`: through a `ServerExecutor`, equal to check 1;
  5. `back to start`: a green request after each break is `:passed`;
  6. `cold change` (only with `cold_change`): a request naming it in `changed` → `:cold`;
  7. `stops on EOF`: stdin closed between requests → the group gone within 5 s; and mid-request — the kit writes the `slow_test` request on the raw process, closes stdin after 0.5 s, and expects the group gone within 5 s.

- [ ] **Step 1: Write `kit_test.rb`**: a fixture built in `with_repo` (the fake's files, `test/spoof_test.exs`, `test/slow_test.exs`, `lib/cold_change.ex`, a `kit.json`, a profile whose server is `fake_server.rb`) → exit 0, every line `ok`; the same with `.server_mode` `wrong_id` → exit 1, exactly one `FAIL`, naming `own id`.
- [ ] **Step 2: Write `end_to_end_test.rb`**: copies `fixtures/minitest` to a temp dir and runs the real CLI on its `breaks.json` → exit 1, the summary `1 caught, 1 not caught, 1 doesn't compile, 0 inconclusive`, one ledger line. (Increment 6 adds `--jobs 2`.)
- [ ] **Step 3: Run both:** FAIL.
- [ ] **Step 4: Implement `kit.rb` and the fixture.**
- [ ] **Step 5: Run both, then `all.rb`:** PASS.
- [ ] **Step 6: Commit** `feat: a protocol test kit for break-check servers, and a Minitest end-to-end fixture`.

### Task 11: The contract, `server.md` and the skill

**Files:**
- Modify: `plugins/engineering-review/skills/break-check/contract.md`, `plugins/engineering-review/skills/break-check/SKILL.md`, `plugins/engineering-review/.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json` (0.25.0)
- Create: `plugins/engineering-review/skills/break-check/server.md`

- [ ] **Step 1: `contract.md`**, for 2a: "everything the runner keeps is under `.breaks/`" gains the partition locks under the git common dir; the `server` field in the `.break-check.json` table and `{scripts}`; a "The protocol" section; Internals: partitions claimed, item 7 (a baseline per chunk, a red one mid-run), item 8 (chunks, largest set first), the closing green run and held proofs (item 10 for server proofs), the cold queue, the fallback, server deaths, `--cold` and where it is refused; "Its tests" gains Tasks 5–10's cases; "Reference implementation" lists the new files. `parallel`, `worker_owned` and `--jobs` wait for increment 6.
- [ ] **Step 2: `server.md`**: what a server reads and prints, its statuses, getting back to start before `done`, stopping on EOF, a repo-local server named by a path relative to the root, and running the kit on it.
- [ ] **Step 3: `SKILL.md`**: `--cold` in the flags; a profile with a server starts it once per run; result lines come per chunk and `proven` ones first; `server didn't start` means the run went cold; Exit codes' "tests red before any break" becomes "tests red before their breaks".
- [ ] **Step 4: Run every check in Global Constraints** (`check_plugin.py` reads the skill folder: `server.md` must pass it, or the check learns it here). Expected: all green.
- [ ] **Step 5: Commit** `docs: the break-check contract, skill and server guide describe server mode`.

### Task 12: PR B ready

- [ ] **Step 1: Break-check PR B's branches** with this checkout's runner: `--uncovered <PR A's branch>`, breaks files under `.breaks/` until every listed line holding a branch has a fresh proof, then `--stale --replay` until `0 stale`.
- [ ] **Step 2: Rebase on PR A's branch**, run every check, ask David, push, and open PR B on PR A's branch: `Break check speed (2a/8, part 2 of 2): server mode, partition claims and the protocol kit`, its description per `cadre:pr-description`, Break checks from `--table <PR A's branch>`.
