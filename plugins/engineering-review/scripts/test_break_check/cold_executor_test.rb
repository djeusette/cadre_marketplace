require_relative "test_helper"
require_relative "executor_contract"
require_relative "fake_profile"

class ColdExecutorTest < Minitest::Test
  include RepoHelper
  include ExecutorContract

  def test_a_run_is_in_breaks_child_while_it_runs
    with_repo(fake_files("child")) do
      run = make_executor(timeout: 10).start.run(["test/a_test.exs"], changed: [])

      assert_includes run.output, "test child tracked (ATest)"
    end
  end

  def test_a_command_that_cannot_start_raises_its_own_error
    with_repo(fake_files("pass")) do
      profile = BreakCheck::Profiles.build("missing", FakeProfile.fields.merge("command" => ["break-check-no-such-command", "{files}"]), partition: nil)
      executor = BreakCheck::ColdExecutor.new(profile:, root: Dir.pwd, children:)

      assert_raises(Errno::ENOENT) { executor.run(["test/a_test.exs"], changed: []) }
    end
  end

  private

  def make_executor(timeout:) = BreakCheck::ColdExecutor.new(profile: FakeProfile.call(timeout:), root: Dir.pwd, children:)
end
