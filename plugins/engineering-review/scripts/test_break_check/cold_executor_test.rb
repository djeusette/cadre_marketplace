require_relative "test_helper"
require_relative "executor_contract"
require_relative "fake_profile"

class ColdExecutorTest < Minitest::Test
  include RepoHelper
  include ExecutorContract

  def test_a_cold_executor_is_alive_and_not_a_server
    with_repo(fake_files("pass")) do
      executor = make_executor(timeout: 10)

      assert_predicate executor, :alive?
      refute_predicate executor, :server?
    end
  end

  def test_a_run_is_in_breaks_child_while_it_runs
    with_repo(fake_files("child")) do
      run = make_executor(timeout: 10).start.run(["test/a_test.exs"], changed: [])

      assert_includes run.output, "test child tracked (ATest)"
    end
  end

  # The caller's ensure (a swap's restore) runs only once the group is gone.
  def test_an_interrupted_run_stops_its_group_before_it_leaves
    with_repo(fake_files("hang")) do
      executor = make_executor(timeout: 60)
      runner = Thread.current
      interrupter = Thread.new do
        wait_for { File.exist?(".hang-pid") }
        runner.raise(Interrupt)
      end

      assert_raises(Interrupt) { executor.run(["test/a_test.exs"], changed: []) }

      assert group_gone?(File.read(".hang-pid").to_i), "the interrupted run's group outlived the run"
      assert_empty children.pids
    ensure
      interrupter&.join
    end
  end

  # Children whose `add` is interrupted: the run is spawned but never tracked.
  class InterruptedChildren < BreakCheck::Children
    attr_reader :spawned

    def add(pid)
      @spawned = pid
      raise Interrupt
    end
  end

  def test_a_run_interrupted_before_it_is_tracked_is_stopped_and_leaves_no_pipe_open
    with_repo(fake_files("hang")) do |root|
      children = InterruptedChildren.new(root)
      executor = BreakCheck::ColdExecutor.new(profile: FakeProfile.call(timeout: 60), root:, children:)
      open_before = Dir.children("/dev/fd").size

      assert_raises(Interrupt) { executor.run(["test/a_test.exs"], changed: []) }

      assert group_gone?(children.spawned), "the untracked run's group outlived the run"
      assert_equal open_before, Dir.children("/dev/fd").size, "a pipe end is still open"
    end
  end

  def test_a_command_that_cannot_start_raises_its_own_error
    with_repo(fake_files("pass")) do
      profile = BreakCheck::Profiles.build("missing", FakeProfile.fields.merge("command" => ["break-check-no-such-command", "{files}"]), partition: nil)
      executor = BreakCheck::ColdExecutor.new(profile:, root: Dir.pwd, children:)

      assert_raises(Errno::ENOENT) { executor.run(["test/a_test.exs"], changed: []) }
    end
  end

  # One string is one program's path, never a shell line: the same as a
  # server's command.
  def test_a_command_of_one_string_runs_without_a_shell
    with_repo(fake_files("pass")) do
      profile = BreakCheck::Profiles.build("one", FakeProfile.fields.merge("command" => ["#{RbConfig.ruby} #{FakeProfile::FAKE}", "{files}"]), partition: nil)
      executor = BreakCheck::ColdExecutor.new(profile:, root: Dir.pwd, children:)

      assert_raises(Errno::ENOENT) { executor.run([], changed: []) }
      refute File.exist?(".invoked"), "a shell ran the command"
    end
  end

  private

  def make_executor(timeout:) = BreakCheck::ColdExecutor.new(profile: FakeProfile.call(timeout:), root: Dir.pwd, children:)
end
