require_relative "test_helper"
require_relative "../break_check"
require_relative "fake_profile"

# On its own, so a break that makes every stop wait its 5 s grace runs one
# stop, not every test's.
class ServerExecutorStopTest < Minitest::Test
  include RepoHelper

  def test_stop_ends_a_server_that_stops_on_eof_without_waiting_its_grace
    with_repo("lib/a.ex" => "mode=pass\n", "test/a_test.exs" => "test") do |root|
      executor = BreakCheck::ServerExecutor.new(profile: FakeProfile.call(server: true), root:, children: BreakCheck::Children.new(root)).start
      pid = File.read(".server_pid").to_i

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      executor.stop
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_operator elapsed, :<, 3, "stop waited out its 5 s grace for a server that stops on EOF"
      assert group_gone?(pid), "the stopped server is still there"
      refute_predicate executor, :alive?
    ensure
      executor&.stop
    end
  end
end
