# Writing a break-check server

A **server** keeps a profile's tests warm: the runner starts it once per run and sends it each test run as a request, so a break costs its tests, not the suite's start. A cold run of the profile's `command` stays the reference: the server's verdicts must match it, and anything the server isn't sure of it answers `cold`, which the runner reruns with `command`. [contract.md](contract.md#the-protocol) states the protocol; this guide is how to meet it, in the server's own language.

## Name it in `.break-check.json`

Give the profile a `server` beside its other fields:

```json
"server": {
  "command": ["ruby", "script/break_server.rb"],
  "env": { "TEST_PARTITION": "{partition}" },
  "start_timeout": 60
}
```

- A repository's own server is named by a path relative to the root: the server runs from the root. A server this plugin ships is named through `{scripts}`, which becomes the runner's own `scripts/` folder wherever the plugin is installed.
- The server runs under the profile's `env` with its own on top, a key in both taking the server's value, so its tests see what a cold run's see, such as a seed. `{partition}` works here as in the profile.
- `command` runs without a shell: a step the tests need first, such as preparing a database, goes into the program the command starts.
- `start_timeout` is the seconds from the start to the ready line. The profile's `timeout` bounds each request.
- The profile keeps its `command`: the runner uses it for the cold queue, for `--cold`, and when the server won't start.

## Start

1. Make stdout flush each line: it is a pipe, which most runtimes buffer. Stderr goes to the same pipe.
2. Load what every test run needs: the test helper, the app, the compiled code.
3. When the server can't run this repository faithfully (a version or a setting it doesn't support), print why and exit: the runner prints `server didn't start (exited with <code>): running cold` and loses only time.
4. Print `@@break-check ready` on a line of its own.

What it prints before ready is start output, read line by line: a line the profile's `refusal` matches stops the command, exit 2 (another run holds the partition, so a cold run would be refused too); one its `infrastructure` matches sends the run cold.

## Answer each request

Each request is one JSON line on stdin: `{"id": "<hex>", "tests": [...], "changed": [...]}`, paths relative to the root. For each one:

1. Run `tests`, in their order, against the files as they are on disk now. `changed` names the files that differ from how they were at the start: the break's file, or none for a green run.
2. Print what the cold command prints for the same run, so the profile's patterns read it as they read a cold run: the same failing-test lines, the same compile error.
3. Get back to how the server was at its start, before answering: undo what the request loaded or compiled, so the next request sees only what its own `changed` names. A leak shows up as a red closing green run, which drops the chunk's proofs and replaces the server.
4. Print a newline, then `@@break-check done <id> <status>`, the request's `id` and one status:
   - `0`: every test passed;
   - `1`: a test failed, or the change doesn't compile;
   - `cold`: the server can't apply this change faithfully, such as a file it can't map, a compile cycle, anything it isn't sure of. The runner reruns the break cold; `cold` never counts against the server.

The newline matters: a test that prints without a final newline would merge into the done line, and the request would time out. A done line with another id, or a ready line, is test output, so tests may print anything. Everything printed between two requests counts toward the next one's output: print nothing there.

When the server finds it can't get back to start (a module's state differs from its start), it prints why and exits rather than answer. Exiting, or dying, during a request is a **death**: the break reruns cold and a new server starts, and after two deaths in a row the rest of the run is cold. A request past the profile's `timeout` reads `inconclusive`, and the runner stops the server's group.

## Stop on EOF

EOF on stdin stops the server, between requests and mid-request: the runner closes stdin at the end of a run, and the operating system closes it when the runner is killed. Watch stdin while tests run, on a thread of its own or between tests, and exit when it ends.

The runner waits up to 5 s for the server's output to end, then KILLs its whole process group. Clean up (a database claim, temporary files) before exiting or closing stdout; any process the server started in its group is killed then.

## Run the kit

The kit, `scripts/test_break_server/kit.rb` in this plugin, checks the protocol on a fixture tree in the server's language. Its expected verdicts come from cold runs of the fixture's breaks with the profile's `command`, never from hand-written answers.

1. Build the fixture: a small tree with its own `.break-check.json` whose profile names the server; code and tests; a breaks file holding at least one break `caught`, one `NOT CAUGHT` and one that doesn't compile; and `kit.json` naming, relative to the fixture's root:
   - `breaks`: the breaks file;
   - `spoof_test`: a test that prints `@@break-check done 00000000 0`;
   - `slow_test`: a test that takes at least 3 s;
   - `cold_change`, optional: a file the server must answer `cold` for.

   No test of the fixture prints `@@break-check ready`: the kit counts every ready line.
2. Copy the fixture to a temporary folder, and run the kit on a copy, never on a folder you keep: it swaps the fixture's files in place and writes `.breaks/` under its root.

   ```
   ruby <this skill's base directory>/../../scripts/test_break_server/kit.rb --root <copy> --profile <name> [--partition N]
   ```
3. Read its lines, `ok <check>` or `FAIL <check>: <why>`, one per check:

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

   The kit runs one server at a time. A server that can't start fails every server check with `server didn't start (<reason>)`.

Done when the kit exits 0 on a copy of the fixture. It exits 1 when a check failed, and 2 when it could not run (a bad `kit.json`, a profile with no server, a swap that misses, a partition another break check holds).
