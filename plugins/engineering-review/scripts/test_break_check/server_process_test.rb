require_relative "test_helper"
require_relative "../break_check/children"
require_relative "../break_check/server_process"

class ServerProcessTest < Minitest::Test
  include RepoHelper

  def test_a_command_that_cannot_run_raises_and_leaves_no_pipe_open
    with_repo do |root|
      open_before = Dir.children("/dev/fd").size

      assert_raises(Errno::ENOENT) do
        BreakCheck::ServerProcess.new([{}, "/nonexistent/server"], root:, children: BreakCheck::Children.new(root))
      end

      assert_equal open_before, Dir.children("/dev/fd").size
    end
  end
end
