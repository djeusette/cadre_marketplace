# Break check: a warm test server — design

> Not tracked in Cadre *(my call, as for the shared-runner spec)*. Plan each increment with `superpowers:writing-plans`, one at a time; its status line becomes `- [x] PR <repo>#<n>` when that PR opens.

Follows `2026-11-27-shared-break-check-runner-design.md`. Brainstormed with David on 2026-12-09 and 2026-12-10, after three agents measured the runner on cadre and prototyped two speedups. Then read by a builder check and a Fable review, whose points are folded in. The calls I made are marked *(my call)*.

**Words.** As in the shared-runner spec: a *break*, a *proof*, the *runner*, a *profile*. A *cold run* is today's way: the profile's `command`, started fresh for one test run. A *server* is a test process the runner starts once and sends test runs to. A *request* is one test run sent to it. A *test set* is the list of test files a break names; breaks with the same list share one green baseline.

## Intent

The break check is too slow. Measured on cadre (2026-12-09, machine under load):

- One break costs 2.7–3.3 s cold, and the tests take 0.09–0.6 s of that. The rest is fixed cost per run: mise and the BEAM starting (0.3 s), `deps.loadpaths` (0.15 s), recompiling the broken file and the same five dependents every time (1 s), `ash.setup` (0.5–0.65 s), starting the app (0.25 s).
- A PR has 9 to 97 breaks (#218: 97; #213–#216: 60–86). A pass takes 3–8 minutes, and `--stale --replay` pays it again.

A prototype server (one BEAM, the break compiled in memory, the tests rerun with `ExUnit.run`) gave the same verdict and the same failing tests as cold `mix test` on every break tried, at 0.7–1.3 s per break for a context module or an Ash resource, and 4.2–6.1 s for a LiveView whose tests alone take 4.5–5.9 s (cold: 8–14 s). It starts once, in 1.1–1.9 s.

David decided (2026-12-10): a server mode in the shared runner, with server scripts for ExUnit and Vitest, which is what the team's repos run.

## End goal

cadre, colette-api, colette-app, admin-app and rooms-app run their breaks through a server, at least 3× faster per PR than cold on cadre, and every proof is one a cold run would also record.

## Goals

- A generic `server` field in a profile: the runner starts the server once, sends it one request per test run, and reads its output with the profile's existing patterns.
- `engineering-review` ships two servers: one for ExUnit, one for Vitest.
- A repo turns a server on by adding the field to its `.break-check.json`, nothing else.
- On cadre, a breaks file of 20 or more real breaks runs at least 3× faster than with `--cold`, with identical verdicts and failing-test names.

## Non-goals

- Parallel breaks (`--jobs`). Still a non-goal, as in the shared-runner spec. The prototype on `proto/break-check-parallel` (cadre marketplace) stays unmerged.
- Servers for Flutter, Python `unittest` or Minitest: their cold runs start fast or have no warm path worth the work.
- kinfield's umbrella. Its one profile runs five apps from the root, and a break in one app can be caught by another's tests: one server would need per-app manifests and cross-app cascades. It stays cold; a spike can reopen it *(my call)*.
- Cutting cadre's own compile-time links (the Ash domains aliasing resources, `VerifyWebhook` plugged in the endpoint at compile time, `AccountCheck.platforms/0` read by `SetupLive`) and skipping `ash.setup` in break runs. Both speed up cold runs and the server's recompiles, but they are cadre changes for their own spec.
- Changing what a break, a proof, the ledger or the table is.

## Anti-goals

- A proof a cold run would not have recorded: a server that reports `caught` because state leaked from an earlier request, because it recompiled less than mix would, or because it ignored a warning the cold compile treats as an error.
- A proof in the ledger that no green run after it has vouched for.
- A server mode that only works for Elixir: the runner knows a protocol, never a language.
- A repo that must keep a server script of its own: the scripts ship in the plugin.
- A server left running after the runner exits, is killed or times out.

## Constraints

- The runner stays Ruby 3.2+, standard library only. The servers are written in their own language: an `.exs` script for ExUnit, an `.mjs` script for Vitest.
- **The plugin's path differs per machine**, and `.break-check.json` is committed: a profile can't name a server script by its absolute path.
- **No cold run while a server is alive.** cadre's `test/support/test_database.ex` holds a session advisory lock on the partition's database for the server's whole life, so a cold `mix test` on that partition prints the `refusal` line. A cold run also writes the broken beams into `_build`, which the ExUnit server restores modules from.
- **The ExUnit server reads mix's compile manifest** (`Mix.Compilers.Elixir.read_manifest`), which is not public API. cadre and colette-api both pin Elixir 1.20.4, so one manifest shape is enough today.
- **colette-api compiles with `--warnings-as-errors`**, and its profile's `compile_error` reads "Compilation failed due to warnings": a break that leaves an unused variable doesn't compile there.
- **Vitest 3.2 and 4.1** are both in use (colette-app 3.2.7, admin-app 3.2.4, rooms-app 4.1.2). A script outside the repo resolves `import "vitest/node"` from its own folder, not the repo's.
- Every merge to the cadre marketplace's `main` is a release, and bumps `engineering-review`'s version.
- One break-check command at a time per worktree, as today.

## Approaches

1. **A server per run (chosen).** The runner starts a long-lived test process once and sends each break to it. Saves the fixed cost of every run; needs a server per test framework.
2. **Parallel workers (`--jobs N`).** Each break runs cold in its own APFS clone of the tree. Works for every language with no server, but measured 1.6× with four jobs under load, and adds threads, clone syncing and contract changes to every part of the runner.
3. **Cheaper cold runs.** `--max-failures 1`, dropping mise, VM flags: measured at 0–0.5 s per break. Not enough.

David chose 1, with servers for ExUnit and Vitest.

## The design

### The `server` field

An optional object in a profile:

```json
"server": {
  "command": ["mise", "exec", "--", "mix", "do", "cadre.claim_test_database", "+", "ash.setup", "+", "run", "{scripts}/break_server/exunit.exs"],
  "env": { "MIX_ENV": "test", "MIX_TEST_PARTITION": "{partition}" },
  "start_timeout": 180
}
```

- `command` and `env` work as the profile's own: `{partition}` becomes `--partition N`.
- `{scripts}` becomes the absolute path of the runner's own `scripts/` folder, so a committed profile names a shipped server wherever the plugin is installed *(my call)*. It may appear anywhere in `command` or `env`, in the profile's own `command` too.
- `start_timeout` is how long the server may take to say it is ready, in seconds.
- Every field the profile already has keeps its meaning. `timeout` is per request. `failing_test`, `compile_error`, `infrastructure` and `refusal` read the server's output for each request exactly as they read a cold run's.
- A profile with `server` still needs `command`: the runner uses it for the cold queue, for `--cold`, and when the server won't start.

### The protocol

Line-based, over the server's stdin and stdout (stderr merged into stdout, as for a cold run).

1. The runner starts the server in its own process group, from the repository root, and records its pid in `.breaks/child` as for a cold run.
2. The server prints `@@break-check ready` on a line of its own once it can take requests. What it prints before that is its start output: the runner reads it for `refusal` and `infrastructure`.
3. Per request, the runner writes one JSON line:
   `{"id": "<random hex>", "tests": ["test/a_test.exs"], "changed": ["lib/a.ex"]}`
   `tests` are the test files, in the order a cold run gets them. `changed` lists the files that differ from how they were when the server started: the break's file, or none for a green run.
4. The server runs those tests against the files as they are on disk now, prints what the cold command would print for the same run, gets back to how it was at its start, then prints `@@break-check done <id> <status>` on a line of its own:
   - `0`: every test passed;
   - `1`: a test failed, or the change doesn't compile;
   - `cold`: the server can't apply this change faithfully (a file it can't map to a module, a compile cycle, anything it isn't sure of). The runner sends the break to the cold queue.
   The `id` keeps a test's own output from ending the request early.
5. Getting back to start is the server's business, and done before `done`: the next request sees only what its own `changed` names.
6. EOF on its stdin stops the server. That is how the runner stops it at the end of a run, and how it stops when the runner is killed outright. A server still alive 5 s after EOF gets its group killed *(my call)*.

The runner hands a request's output, without the `done` line, and its status to the same classification as a cold run (contract Internals item 9).

### How a run goes with a server

1. **Before the server.** Lock, recovery, the checks and the skip of proven breaks, as today. The server starts only when a break or a replay will run. One server per profile; a replay of two profiles serves each in turn.
2. **One test set at a time.** The runner runs breaks grouped by test set *(my call)*: the set's green baseline as a request with `changed: []`, then each of its breaks, then the set's **closing green run**, another request with `changed: []`. Result lines print as each break's verdict is final, so their order follows the sets, not the breaks file.
3. **Only `caught` comes from the server.** A server `caught` is held, not written: once the set's closing green run passes, the set's held proofs go to the ledger. A red closing run means state leaked: the runner drops the held proofs, restarts the server, and sends the set's breaks to the cold queue. A run killed before a set closes loses that set's held proofs, which the next run redoes *(my call: a proof needs a green run after it; this changes contract item 10 for server proofs)*.
4. **The cold queue.** These go to it: a server `NOT CAUGHT`, a server `doesn't compile`, a `cold` status, a break whose request the server died in, and a closed set's breaks after a red closing run. The queue runs after the server has exited, as today's cold loop: each test set's green baseline cold first, then its breaks. Their verdicts are the ones printed and kept.
5. **Failures of the server itself.**
   - A server that exits, times out at start or prints `refusal` before ready: the runner prints `server didn't start (<reason>): running each break cold` and runs everything cold *(my call: the cold run is the reference, so falling back loses nothing but time)*.
   - A request that times out: the break reads `inconclusive` as today, and the runner kills the server's group and starts a new one. A loop that never ends is the break's fault, not the server's.
   - A server that dies mid-request: that break goes to the cold queue, the set's held proofs are dropped and queued cold, and a new server starts. After two deaths in a row, the rest of the run goes cold *(my call)*.
6. **`--cold`** runs every break with `command`, server or not, so anyone can compare the two *(my call)*.
7. Signals and exit codes are unchanged. An interrupt kills the server's group as it kills a cold run's. `.breaks/child` holds the one process alive, server or cold run, since they never overlap.

The ledger format and the table don't change: a proof doesn't say whether it came from a server.

### The ExUnit server

`plugins/engineering-review/scripts/break_server/exunit.exs`, started with `mix run` in `MIX_ENV=test`, so the app starts as `mix test` starts it. The prototype at `/Users/djeusette/Code/cadre/.worktrees/bc-beam-clone/break_server/server.exs` (scratch, not committed) shows each step working on cadre.

- **Start.** Loads `test/test_helper.exs`, turns ExUnit's autorun off, records the md5 of every loaded app module, and prints ready. The repo's `mix test` alias doesn't run: a repo whose tests need the database prepared (cadre's `cadre.claim_test_database` and `ash.setup`) puts that step in its server `command`, as above; a forgotten one shows as a red green baseline.
- **Flags.** `--warnings-as-errors` makes a compile that warns fail, printing the line mix prints for it (`Compilation failed due to warnings`), so the profile's `compile_error` reads it. A repo whose cold compile uses the flag passes it in its server `command`.
- **The manifest.** At start, the server reads the manifest and checks its shape; a shape it doesn't know makes it exit before ready, naming the Elixir version, so the runner falls back to cold.
- **What it recompiles: at least what mix would.** Recompiling less than mix can make a test fail that passes cold (an old dependent beside the new module), so the server errs on the side of more:
  1. A changed file that is a manifest source is changed; one that is another source's `external` resource (a `.heex` template) marks that source changed. A file that is neither answers `cold`.
  2. The stale modules are the changed files' modules, then every module whose file holds a compile, export or runtime reference to a stale one, to a fixed point (mix's closure, with export references always counted *(Fable's call, taken)*).
  3. The files to recompile are the changed ones plus every file with a compile or export reference to a stale module.
  4. They compile in batches, one after another, each batch holding the files whose compile and export references reach no file still waiting. Compiling a dependent in the same batch as what it reads gives the old module: the prototype missed a break in `AccountCheck.platforms/0` that way, which cold `mix test` caught with 70 failures. A wait no batch can clear (a cycle) answers `cold`.
- **Tests.** Each request unrequires its test files (`Code.unrequire_files`) and requires them again, so test modules always compile against the code as it is now, then runs `ExUnit.run/0` with seed 0. A test file that doesn't compile prints mix's compile error and status 1, never crashes the server. Reusing compiled test modules would save about 1.2 s on a long LiveView test file but is wrong when a test reads a broken module at compile time (a router path in `~p`): not done.
- **Back to start.** Each module the request compiled (from the compiler's own return, not only the manifest) is purged and loaded again from its beam in `_build`, which the server never writes. A module compiled that has no beam is purged and deleted. Then each restored module's md5 must match its start value; a mismatch makes the server print why and exit, which the runner treats as a death *(Fable's call, taken: a leak a later restore heals would escape every green run)*.
- **A compile error** prints `== Compilation error in file <path> ==`, as mix does, and status 1.
- Known and harmless: Ash resources redefine an `Inspect` implementation after protocol consolidation (a warning only, not under `--warnings-as-errors`, which applies to the request's own compile); a supervised process running a module that is put back dies and its supervisor restarts it.

### The Vitest server

`plugins/engineering-review/scripts/break_server/vitest.mjs`, started with `node` *(my call: Vitest's bin has a node shebang, so `bunx vitest run` runs on Node already; increment 1 checks that)*.

- Loads `vitest/node` from the repository (`createRequire` on the root), so the repo's own Vitest version runs.
- Uses only the API both 3.2.7 and 4.1.2 declare: `createVitest` in run mode with the repo's config and the default reporter (so the profile's `failing_test`, `^ FAIL  \S+ > (.+)$`, reads it), `globTestSpecifications` to turn the request's files into specifications, `invalidateFile` on every file the previous request and this one name in `changed`, and `runTestSpecifications`. The status comes from this request's result only: its `testModules` and `unhandledErrors`.
- A config with `isolate: false` is not supported: the server prints why and exits before ready, so the runner falls back to cold. colette-app's and rooms-app's configs keep the default isolation.

### The skill and the contract

- `contract.md`: the `server` field in the `.break-check.json` table; the protocol; Internals gains the server's start, grouping by test set, the closing green run and held proofs (item 10 for server proofs), the cold queue, the fallback and `--cold`; Its tests gains the server cases.
- `SKILL.md`: `--cold` in the flags; one line that a profile with a server starts it once per run, that result lines then come per test set, and that `server didn't start` means the run went cold.

## Tests

- **The runner**, with Minitest against a fake server (a Ruby script, like today's fake test command): ready; a set's breaks caught and written only after the closing green run; a red closing run, its proofs dropped and the set rerun cold; a run killed before a set closes, leaving no proof; not caught, doesn't compile and `cold`, each rerun cold after the server exits, with a cold green baseline first; a timeout, `inconclusive`, and the restart; a death mid-request, the set queued cold; two deaths in a row, then all cold; a server that never says ready, or prints `refusal` before ready; output holding a `done` line with another id; `--cold`; `{scripts}` and `{partition}` substituted; an interrupt that kills the server's group; a replay of two profiles each with its own server.
- **The ExUnit server**, against a small mix project fixture under `scripts/test_break_server/`: caught; not caught; a compile error; a test file that doesn't compile; a module read by another at compile time (the `platforms/0` case); a stale dependent through an export reference (a struct); a `.heex`-style external resource; a file it can't map, answering `cold`; `--warnings-as-errors` on a break that leaves an unused variable; back to start between requests, md5s checked; an unknown manifest shape. These run in CI with Elixir 1.20 installed *(my call)*.
- **The Vitest server**, against a small fixture with Vitest pinned at 3.2 and at 4.1: caught, not caught, a changed file invalidated then restored, `isolate: false` refused.
- **The server scripts hold branches**, so the cadre marketplace's `.break-check.json` gains a profile for each script's fixture tests, and each increment breaks its script's branches through it.
- **Each adopting repo** runs one real breaks file twice, through the server and with `--cold`, and records both times and the identical verdicts in its PR. colette-api's includes a break that leaves an unused variable.

## Left to the builder

- File layout under `scripts/`, help text and messages, within this design.
- The JSON reading in the `.exs` (Elixir's `JSON`) and the `.mjs`.
- Each repo's server `command`, including its database preparation.
- Version numbers, following the marketplace's release steps.

## Increments

### Increment 1 — Vitest measured (cadre marketplace, no release)

- **Delivers:** the cold and warm times of one break on colette-app (3.2) and rooms-app (4.1), through a throwaway script on the API above, recorded in this spec; that `bunx vitest run` runs on Node. Below 1.5× per break on both, increments 4 and 5 are dropped and the protocol is built for ExUnit alone *(my call)*.
- **Deployable alone:** a spec change only.
- **Consumers:** none.
- **Code files:** 0.
- [ ] PR

### Increment 2 — Server mode and the ExUnit server (cadre marketplace)

- **Delivers:** the `server` field, `{scripts}`, the protocol, grouping by test set, held proofs, the cold queue, the fallback, `--cold`; `exunit.exs` and its fixture tests in CI; the marketplace profile for them; `contract.md` and `SKILL.md` updated. One PR, so the protocol ships with a real server *(my call)*; the runner and the server may land as two stacked PRs if the size calls for it.
- **Deployable alone:** no repo profile has a server yet, so every run stays cold.
- **Consumers:** none yet.
- **Code files:** about 8 — `scripts/break_check/profile.rb`, `run.rb`, `cli.rb`, a new `server.rb`, `scripts/break_server/exunit.exs`, `.break-check.json`, the CI workflow, `plugin.json`, `marketplace.json` (the fixture project and its tests are tests).
- [ ] PR

### Increment 3 — cadre and colette-api use the ExUnit server (cadre, colette-api)

- **Delivers:** each repo's ExUnit profile gains `server` (colette-api's with `--warnings-as-errors`); each PR records the server and `--cold` times on one breaks file. cadre's `AGENTS.md` raises its "engineering-review 0.23.0 or later" line to the version from increment 2, since an older runner refuses the unknown field.
- **Deployable alone:** each repo's PR is its own; colette-api's after cadre's has run for a while *(my call)*.
- **Consumers:** every session in those repos that runs breaks.
- **Code files:** 1 per repo — `.break-check.json` (plus `mix.exs` if a database-preparing alias is needed).
- [ ] PR djeusette/cadre#, colette-club/colette-api#

### Increment 4 — The Vitest server (cadre marketplace)

- **Delivers:** `scripts/break_server/vitest.mjs` and its fixture tests at both Vitest versions, in CI, with its marketplace profile.
- **Deployable alone:** unused until a profile names it.
- **Consumers:** none yet.
- **Code files:** about 5 — `vitest.mjs`, `.break-check.json`, the CI workflow, `plugin.json`, `marketplace.json`.
- [ ] PR

### Increment 5 — The Vitest repos use it (colette-app, admin-app, rooms-app)

- **Delivers:** each repo's `vitest` profile gains `server`, its PR recording the server and `--cold` times on one breaks file, and its Skills-table version line raised where it has one.
- **Deployable alone:** each repo's PR is its own.
- **Consumers:** each repo's own sessions.
- **Code files:** 1 per repo — `.break-check.json`.
- [ ] PR colette-club/colette-app#, colette-club/admin-app#, colette-club/rooms-app#
