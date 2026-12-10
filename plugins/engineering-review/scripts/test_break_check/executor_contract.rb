require_relative "test_helper"
require_relative "../break_check"

# What every executor must do, run against each one. The including class
# defines `make_executor(timeout:)`, an executor over the fake test command
# in the current repo that tracks its processes in `children`.
module ExecutorContract
  def test_contract_a_green_run_passes
    with_repo(fake_files("pass")) do
      run = make_executor(timeout: 10).start.run(["test/a_test.exs"], changed: [])

      assert_equal :passed, run.status
      assert_includes run.output, "0 failures"
    end
  end

  def test_contract_a_red_run_fails_with_its_output
    with_repo(fake_files("fail")) do
      run = make_executor(timeout: 10).start.run(["test/a_test.exs"], changed: [])

      assert_equal :failed, run.status
      assert_includes run.output, "1) test big (ATest)"
    end
  end

  def test_contract_utf_8_output_whatever_the_locale
    with_repo(fake_files("fail_utf8")) do
      with_ascii_locale do
        run = make_executor(timeout: 10).start.run(["test/a_test.exs"], changed: [])

        assert_includes run.output, "test a → b (ATest)"
      end
    end
  end

  def test_contract_output_that_is_not_utf_8_is_scrubbed
    with_repo(fake_files("bad_bytes")) do
      run = make_executor(timeout: 10).start.run(["test/a_test.exs"], changed: [])

      assert_predicate run.output, :valid_encoding?
      assert_includes run.output, "1) test big (ATest)"
    end
  end

  def test_contract_a_run_past_the_timeout_is_timed_out_and_its_group_gone
    with_repo(fake_files("hang")) do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      run = make_executor(timeout: 1).start.run(["test/a_test.exs"], changed: [])
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_equal :timed_out, run.status
      assert_operator elapsed, :<, 10, "the hung test run was not stopped"
      assert group_gone?(File.read(".hang-pid").to_i), "the hung test run's group is still there"
      assert_empty children.pids
    end
  end

  def test_contract_output_is_carried_whole
    with_repo(fake_files("big")) do
      run = make_executor(timeout: 10).start.run(["test/a_test.exs"], changed: [])

      assert_equal :failed, run.status
      assert_operator run.output.bytesize, :>=, 1_000_000
      assert run.output.end_with?("  1) test big (ATest)\n"), "the output's last line is not the name line"
    end
  end

  def test_contract_stop_leaves_no_process
    with_repo(fake_files("pass")) do
      executor = make_executor(timeout: 10).start
      executor.run(["test/a_test.exs"], changed: [])

      assert_nil executor.stop
      assert_empty children.pids
      refute File.exist?(".breaks/child")
    end
  end

  private

  def children = @children ||= BreakCheck::Children.new(Dir.pwd)

  # A repo whose fake test command acts as `mode` says.
  def fake_files(mode) = {"lib/a.ex" => "mode=#{mode}\n", "test/a_test.exs" => "test"}
end
