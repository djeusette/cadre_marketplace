# A stand-in for `mix test`, for the runner's tests. It reads `mode=<word>`
# from the repo's lib/*.ex files and acts on the first word that isn't
# `pass`, printing ExUnit-shaped output. fake_server.rb answers its requests
# through the same `FakeTests.run`, so a server's verdict and a cold run's
# agree.
module FakeTests
  PASS = "Finished in 0.1 seconds\n3 tests, 0 failures\n"
  FAIL = "  1) test big (ATest)\n     test/a_test.exs:3\n\n3 tests, 1 failure\n"
  COMPILE = "== Compilation error in file lib/a.ex ==\n"
  INFRASTRUCTURE = "** (Postgrex.Error) FATAL 53300 (too_many_connections)\n"

  # The modes only a server acts on: a cold run fails as `fail`.
  SERVER_ONLY = %w[server_misses server_compile cold die leak].freeze

  # The modes whose server output adds only protocol lines to a cold run's.
  PASSING_ON_A_SERVER = %w[crlf].freeze
  FAILING_ON_A_SERVER = %w[ready_again].freeze

  def self.mode = Dir["lib/*.ex"].sort.filter_map { File.read(_1)[/mode=(\w+)/, 1] }.find { _1 != "pass" } || "pass"

  # What a run of the test files `files` prints, and its exit status, acting
  # as `mode` says.
  def self.run(mode, files)
    # A test that fails when run alone but passes beside another: order-dependent.
    return ["  1) test b_test (BTest)\n", 1] if files == ["test/b_test.exs"] && File.read("lib/b.ex").include?("alone_fails")

    case mode
    when "pass", *PASSING_ON_A_SERVER then [PASS, 0]
    when "fail", *SERVER_ONLY, *FAILING_ON_A_SERVER then [FAIL, 1]
    when "child" then ["  1) test child #{File.exist?(".breaks/child") ? "tracked" : "missing"} (ATest)\n", 1]
    # More than any pipe buffer holds: a runner that reads only after the
    # exit never sees one.
    when "big" then [("x" * 99 + "\n") * 10_000 + "  1) test big (ATest)\n", 1]
    when "names_but_pass" then ["  1) test big (ATest)\n3 tests, 0 failures\n", 0]
    when "two_failures" then ["  1) test a (ATest)\n  2) test b (ATest)\n", 1]
    when "fail_utf8" then ["  1) test a → b (ATest)\n", 1]
    when "bad_bytes" then ["\xFF\n".b + "  1) test big (ATest)\n", 1]
    when "lock_file"
      File.chmod(0o444, "lib/a.ex")
      ["  1) test big (ATest)\n", 1]
    when "compile_when_marked" then [File.exist?(".compile_marker") ? COMPILE : "  1) test big (ATest)\n", 1]
    when "compile" then [COMPILE, 1]
    when "infra_once"
      attempts = File.exist?(".attempts") ? File.read(".attempts").to_i : 0
      File.write(".attempts", (attempts + 1).to_s)
      [attempts.zero? ? INFRASTRUCTURE : "  1) test big (ATest)\n", 1]
    when "infra_and_fail" then ["#{INFRASTRUCTURE}  1) test big (ATest)\n", 1]
    when "hang"
      File.write(".hang-pid", Process.pid.to_s)
      sleep 30
      ["", 0]
    when "hang_exit_0"
      trap("TERM") { exit 0 }
      sleep 30
      ["", 0]
    when "garbage" then ["something exploded\n", 1]
    when "refuse" then ["Another mix test run is using this partition\n", 1]
    when "count_ledger"
      lines = File.exist?(".breaks/ledger.jsonl") ? File.readlines(".breaks/ledger.jsonl").size : 0
      ["  1) test ledger has #{lines} (ATest)\n", 1]
    else ["", 0]
    end
  end

  # The fake server whose pid .server_pid holds: "true" while it runs,
  # "zombie" once it exited unreaped, "false" once no process is left.
  # kill(0) answers for a zombie too, so ps tells: no line once it is gone,
  # Z while it is a zombie.
  def self.server_state
    return "false" unless File.exist?(".server_pid")

    state = IO.popen(["ps", "-o", "stat=", "-p", File.read(".server_pid").strip], &:read)
    return "false" if state.empty?

    state.start_with?("Z") ? "zombie" : "true"
  end
end

if $PROGRAM_NAME == __FILE__
  File.write(".invoked", "yes")
  File.write(".runs", "x\n", mode: "a")
  mode = FakeTests.mode
  File.write(".cold_log", "#{mode} server_alive=#{FakeTests.server_state}\n", mode: "a")
  output, status = FakeTests.run(mode, ARGV)
  print output
  exit status
end
