require_relative "test_helper"
require_relative "fake_profile"
require_relative "../test_break_server/kit"
require "rbconfig"
require "stringio"

# The protocol test kit, run on fake_server.rb over a fixture of the fake's
# files: its expected verdicts come from fake_tests.rb's cold runs.
class KitTest < Minitest::Test
  include RepoHelper

  KIT = File.expand_path("../test_break_server/kit.rb", __dir__)

  KIT_JSON = {"breaks" => "breaks.json", "spoof_test" => "test/spoof_test.exs", "slow_test" => "test/slow_test.exs",
              "cold_change" => "lib/cold_change.ex"}.freeze

  CHECKS = ["cold verdicts", "ready once", "own id", "same verdicts, file order", "same verdicts, reverse order",
    "back to start", "cold change", "stops on EOF"].freeze

  def test_a_server_that_speaks_the_protocol_passes_every_check_from_anywhere
    with_repo(fixture) do |root|
      code, out = Dir.chdir(Dir.tmpdir) { kit("--root", root, "--profile", "fake") }

      assert_equal CHECKS.map { "ok #{_1}" }, out.lines(chomp: true)
      assert_equal 0, code
      assert_no_process_left
    end
  end

  def test_a_server_that_never_answers_with_its_own_id_fails_own_id_only
    with_repo(fixture(mode: "wrong_id", timeout: 3)) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal 1, code
      assert_equal ["FAIL own id: no done line with its own id within 3s"], out.lines(chomp: true).grep(/\AFAIL/)
      assert_equal CHECKS.size, out.lines.size
      assert_no_process_left
    end
  end

  def test_the_protocol_requests_name_no_changed_file
    with_repo(fixture(mode: "changed_unanswered", timeout: 3)) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal [0, CHECKS.map { "ok #{_1}" }], [code, out.lines(chomp: true)]
    end
  end

  # Its first spoof request, the warm-up, is the one it misses.
  def test_a_server_that_misses_its_own_id_once_fails_own_id
    with_repo(fixture(mode: "wrong_id_once", timeout: 3)) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal 1, code
      assert_equal ["FAIL own id: no done line with its own id within 3s"], out.lines(chomp: true).grep(/\AFAIL/)
    end
  end

  # The fake refuses to start while another server of the tree still runs,
  # as one holding a partition's database would: the kit stops each server
  # before it starts the next.
  def test_a_server_that_cannot_run_beside_another_passes_every_check
    with_repo(fixture(mode: "exclusive")) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal [0, CHECKS.map { "ok #{_1}" }], [code, out.lines(chomp: true)]
    end
  end

  # As the runner reads one at a server's start: the server didn't start.
  def test_a_server_command_that_does_not_exist_fails_every_server_check
    fields = FakeProfile.fields(server: true)
    fields["server"] = fields["server"].merge("command" => ["/nonexistent/server"])
    with_repo(fixture(kit: KIT_JSON.except("cold_change")).merge(".break-check.json" => RepoHelper.settings({"fake" => fields}))) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      reason = "server didn't start (No such file or directory - /nonexistent/server)"
      assert_equal [1, ["ok cold verdicts", "FAIL ready once: #{reason}", "FAIL own id: #{reason}",
        "FAIL same verdicts, file order: #{reason}", "FAIL same verdicts, reverse order: #{reason}",
        "FAIL back to start: #{reason}", "FAIL stops on EOF: between requests, #{reason}; mid-request, #{reason}"]],
        [code, out.lines(chomp: true)]
      refute File.exist?(".breaks/child"), "a process is still tracked"
    end
  end

  # Without a cold_change, the kit has no cold change check.
  def test_a_second_ready_line_fails_ready_once
    with_repo(fixture(mode: "ready_twice", kit: KIT_JSON.except("cold_change"))) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal 1, code
      assert_equal (CHECKS - ["cold change"]).map { "ok #{_1}" }.tap { _1[1] = "FAIL ready once: its ready and done lines came as: ready, ready, done, done, done, done" },
        out.lines(chomp: true)
    end
  end

  def test_a_server_that_closes_its_stdin_fails_own_id_and_stops_on_eof
    with_repo(fixture(mode: "close_stdin")) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal 1, code
      assert_includes out, "ok ready once\nFAIL own id: it stopped reading its stdin\n"
      assert_includes out, "FAIL same verdicts, file order: " \
        "mode two_failures: cold caught ← test a (ATest), test b (ATest), server inconclusive (failed with no test named: ); " \
        "x: cold NOT CAUGHT, server inconclusive (failed with no test named: ); " \
        "mode compile: cold doesn't compile, server inconclusive (failed with no test named: )\n"
      assert_includes out, "FAIL cold change: answered died, not cold\n"
      assert_includes out, "FAIL stops on EOF: between requests, its group was still there 5 s after EOF; " \
        "mid-request, its group was still there 5 s after EOF\n"
      assert_no_process_left
    end
  end

  def test_a_server_printing_a_line_that_is_not_utf8_passes_every_check
    with_repo(fixture(mode: "bad_bytes_start")) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal [0, CHECKS.map { "ok #{_1}" }], [code, out.lines(chomp: true)]
    end
  end

  def test_a_server_that_never_gets_ready_fails_every_server_check
    with_repo(fixture(mode: "never_ready", start_timeout: 1)) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal 1, code
      assert_equal ["ok cold verdicts", "FAIL ready once: server didn't start (no ready line within 1s)",
        "FAIL own id: server didn't start (no ready line within 1s)",
        "FAIL same verdicts, file order: server didn't start (not ready after 1s)",
        "FAIL same verdicts, reverse order: server didn't start (not ready after 1s)",
        "FAIL back to start: server didn't start (not ready after 1s)",
        "FAIL cold change: server didn't start (not ready after 1s)",
        "FAIL stops on EOF: between requests, server didn't start (no ready line within 1s); " \
        "mid-request, server didn't start (no ready line within 1s)"], out.lines(chomp: true)
      assert_no_process_left
    end
  end

  # A leak's state outlives its request: in reverse order the break run
  # after it fails on the server, not cold. Each order starts its own
  # server, so the file order, which runs the leak last, agrees.
  def test_a_server_that_leaks_state_fails_the_order_that_runs_a_break_after_the_leak
    breaks = [brk(name: "x", from: "x = 1", to: "x = 2"), mode_break("leak")]
    with_repo(fixture(breaks:, kit: KIT_JSON.merge("cold_change" => "lib/a.ex"), timeout: 3)) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal 1, code
      assert_equal ["ok cold verdicts", "ok ready once", "ok own id", "ok same verdicts, file order",
        "FAIL same verdicts, reverse order: x: cold NOT CAUGHT, server caught ← test big (ATest)",
        "FAIL back to start: not green after mode leak; not green after x",
        "FAIL cold change: answered timed_out, not cold", "ok stops on EOF"], out.lines(chomp: true)
    end
  end

  def test_cold_verdicts_fail_on_tests_red_before_their_breaks_and_on_verdicts_no_run_settles
    breaks = [brk(name: "b", file: "lib/b.ex", from: "alone_fails", to: "alone_fails_x", tests: ["test/b_test.exs"]),
      brk(name: "b again", file: "lib/b.ex", from: "mode=pass", to: "mode=pass ", tests: ["test/b_test.exs"]),
      mode_break("garbage"), mode_break("infra_and_fail")]
    files = fixture(breaks:).merge("lib/b.ex" => "mode=pass\nalone_fails\n", "test/b_test.exs" => "test")
    with_repo(files) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal 1, code
      assert_equal "FAIL cold verdicts: test/b_test.exs not green before their breaks; " \
        "mode garbage inconclusive (failed with no test named: something exploded ); " \
        "mode infra_and_fail inconclusive (infrastructure)", out.lines(chomp: true).first
    end
  end

  # Ruby's own INT and TERM handlers raise: the kit's ensure stops the
  # server. INT reaches the kit with Ruby's default handler, even when this
  # test runs with INT ignored, which the kit would inherit.
  def test_an_interrupted_kit_stops_and_reaps_its_server
    %w[INT TERM].each do |signal|
      with_repo(fixture(mode: "deaf")) do |root|
        previous = trap("INT", "DEFAULT")
        pid = Process.spawn(RbConfig.ruby, KIT, "--root", root, "--profile", "fake", out: File::NULL, err: File::NULL)
        trap("INT", previous)
        wait_for { File.exist?(".server_pid") }
        server = File.read(".server_pid").to_i

        Process.kill(signal, pid)
        _, status = Process.wait2(pid)
        pid = nil

        assert_equal Signal.list.fetch(signal), status.termsig, "the kit did not end by #{signal}"
        assert group_gone?(server), "the kit's server is still there after #{signal}"
        refute File.exist?(".breaks/child"), "a process is still tracked after #{signal}"
      ensure
        if pid
          Process.kill("KILL", pid)
          Process.wait(pid)
        end
        # Read again: the kit may have spawned it after wait_for gave up.
        server ||= File.read(".server_pid").to_i if File.size?(".server_pid")
        Process.kill("KILL", -server) if server&.positive? && !group_gone?(server)
      end
    end
  end

  # A caught break whose two names a server prints in another order than a
  # cold run, one not caught, and one that doesn't compile.
  def fixture(mode: nil, kit: KIT_JSON, start_timeout: 5, breaks: nil, timeout: 8)
    breaks ||= [mode_break("two_failures"), brk(name: "x", from: "x = 1", to: "x = 2"), mode_break("compile")]
    {"lib/a.ex" => "mode=pass\nx = 1\n", "lib/cold_change.ex" => "cold\n", "test/a_test.exs" => "test",
     "test/spoof_test.exs" => "test", "test/slow_test.exs" => "test", "kit.json" => JSON.generate(kit),
     "breaks.json" => JSON.generate(breaks.map(&:to_h)),
     ".break-check.json" => RepoHelper.settings({"fake" => FakeProfile.fields(server: true, timeout:, start_timeout:)}),
     **(mode ? {".server_mode" => mode} : {})}
  end

  def kit(*argv)
    out = StringIO.new
    code = BreakServerKit.run(argv, out:)
    [code, out.string]
  end

  def assert_no_process_left
    refute File.exist?(".breaks/child"), "a process is still tracked"
    assert group_gone?(File.read(".server_pid").to_i), "the last server's group is still there"
  end
end
