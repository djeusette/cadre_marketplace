# Writing a break-check server

A **server** keeps a profile's tests warm: the runner starts it once per run, and again after a death, a timeout, or a baseline or closing run that doesn't pass, and sends it each test run as a request, so a break costs its tests, not the suite's start. A cold run of the profile's `command` stays the reference: the server's verdicts must match it, and anything the server isn't sure of it answers `cold`, which the runner reruns with `command`. [contract.md](contract.md#the-protocol) holds the rules, step by step; this guide is how to meet them, in the server's own language.

## Name it in `.break-check.json`

Give the profile a `server`; [contract.md's `.break-check.json`](contract.md#break-checkjson) says what each field holds:

```json
"server": {
  "command": ["ruby", "script/break_server.rb"],
  "env": { "TEST_PARTITION": "{partition}" },
  "start_timeout": 60
}
```

- Name a repository's own server by its path from the root, where it runs. A server this plugin ships goes through `{scripts}`.
- Put in `env` only what the server needs beyond the profile's `env`, which it runs under already.
- A step the tests need first, such as preparing a database, goes into the program the command starts: no shell runs it.

## Start

Protocol steps 1 and 2.

1. Make stdout flush each line: it is a pipe, which most runtimes buffer.
2. Load what every test run needs: the test helper, the app, the compiled code.
3. When the server can't run this repository faithfully (a version or a setting it doesn't support), exit before ready: the run goes on cold and loses only time.
4. Print `@@break-check ready` on a line of its own.

The runner keeps none of what a server prints when it fails to start or dies: it shows only the reason, such as `exited with 1`. To read the server's own words, run its `command` by hand from the repository root, with the profile's and the server's `env`, and type a request line into it.

## Answer each request

Protocol steps 3 to 5, for each request line:

1. Run `tests`, in their order, against the files as they are on disk now; `changed` names the ones that differ from the start.
2. Print what the cold command prints for the same run: the profile's patterns read the server's output as they read a cold run's.
3. Get back to how the server was at its start, then answer: undo what the request loaded or compiled. A leak shows up as a closing run that comes back red, which drops the chunk's proofs and replaces the server.
4. Print a newline, then the done line with the request's `id` and its status (step 4 gives the statuses and why the newline). Answer `cold` rather than guess: it never counts against the server.

Print nothing between requests (step 4). When the server finds it can't get back to start, it exits rather than answer: a death, which reruns the break cold.

## Stop on EOF

Protocol step 6. Watch stdin while tests run, on a thread of its own or between tests, and exit when it ends, mid-request too. Clean up (a database claim, temporary files) before exiting or closing stdout: once the output ends, the runner kills every process left in the server's group.

## Run the kit

The kit, `scripts/test_break_server/kit.rb` in this plugin, checks the protocol on a fixture tree in the server's language. Its expected verdicts come from cold runs of the fixture's breaks with the profile's `command`, never from hand-written answers.

1. Build the fixture: a small tree with its own `.break-check.json`, whose profile names the server by the same path as the repository's; code and tests; a breaks file holding at least one break `caught`, one `NOT CAUGHT` and one that doesn't compile; and `kit.json` naming, relative to the fixture's root:
   - `breaks`: the breaks file;
   - `spoof_test`: a test that prints `@@break-check done 00000000 0`;
   - `slow_test`: a test that takes at least 3 s;
   - `cold_change`, optional: a file the server must answer `cold` for.

   No test of the fixture prints `@@break-check ready`: the kit counts every ready line.
2. Copy the fixture to a temporary folder, and run the kit on a copy, never on a folder you keep: it swaps the fixture's files in place and writes `.breaks/` under its root. A repository's own server runs from the copy's root, so copy the server too, with any file it loads from the repository, at the path the fixture's `.break-check.json` names.
3. Run it, giving `--partition` when the profile names `{partition}`. The copy is outside git, so its claim guards only the copy: pick an N no break check in the repository uses.

   ```
   ruby <this skill's base directory>/../../scripts/test_break_server/kit.rb --root <copy> --profile <name> [--partition N]
   ```
4. Read its lines, `ok <check>` or `FAIL <check>: <why>`, one per check:

   | Check | Passes when |
   |---|---|
   | `cold verdicts` | the fixture's tests are green before their breaks, and no break is `inconclusive` cold |
   | `ready once` | one ready line, before any done line |
   | `own id` | each request ends on the done line of its own id, though the spoof test prints another |
   | `same verdicts, file order` | each break's verdict and failing names match the cold ones, the breaks run in the file's order |
   | `same verdicts, reverse order` | the same, in reverse order |
   | `back to start` | a green request after each break passes |
   | `cold change` | a request naming `cold_change` is answered `cold` (only when `kit.json` names it) |
   | `stops on EOF` | the server's group is gone within 5 s of EOF, between requests and mid-request |

   The kit runs one server at a time. A server that can't start fails every server check with `server didn't start (<reason>)`: run it by hand, as in Start.

Done when the kit exits 0 on a copy of the fixture. It exits 1 when a check failed, and 2 when it could not run (a bad `kit.json`, a profile with no server, a swap that misses, a partition another break check holds, a test command that can't run).
