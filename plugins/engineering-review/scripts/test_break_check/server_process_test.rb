require_relative "test_helper"
require_relative "../break_check/children"
require_relative "../break_check/server_process"
require "rbconfig"

class ServerProcessTest < Minitest::Test
  include RepoHelper

  def test_an_unspawned_process_is_not_alive_holds_nothing_and_releases
    with_repo do |root|
      process = BreakCheck::ServerProcess.new(root:, children: BreakCheck::Children.new(root))

      refute_predicate process, :alive?
      refute_predicate process, :unreaped?
      assert_nil process.release
    end
  end

  # The runner holds no end of the server's output: once the server exits,
  # the output ends.
  def test_the_output_ends_once_the_server_exits
    with_repo do |root|
      process = BreakCheck::ServerProcess.new(root:, children: BreakCheck::Children.new(root)).spawn([{}, RbConfig.ruby, "-e", "exit"])

      process.wait_for_end(5)

      assert_predicate process, :ended?
    ensure
      process&.kill
      process&.release
    end
  end

  def test_a_command_that_cannot_run_raises_and_leaves_no_pipe_open
    with_repo do |root|
      open_before = Dir.children("/dev/fd").size

      assert_raises(Errno::ENOENT) do
        BreakCheck::ServerProcess.new(root:, children: BreakCheck::Children.new(root)).spawn([{}, "/nonexistent/server"])
      end

      assert_equal open_before, Dir.children("/dev/fd").size
    end
  end
end
