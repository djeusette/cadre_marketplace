require_relative "test_helper"
require_relative "../break_check"
require_relative "fake_profile"

# The fakes the runner's tests stand on: a cold run of fake_tests.rb and a
# request to fake_server.rb agree for every mode both act on, so a verdict
# compared through them is the runner's, not the fakes'.
class FakeTestsTest < Minitest::Test
  include RepoHelper

  SHARED_MODES = %w[pass fail fail_utf8 big compile count_ledger crlf ready_again].freeze

  def test_a_cold_run_and_a_server_agree_for_every_shared_mode
    SHARED_MODES.each do |mode|
      with_repo("lib/a.ex" => "mode=#{mode}\n", "test/a_test.exs" => "test") do |root|
        children = BreakCheck::Children.new(root)
        cold = BreakCheck::ColdExecutor.new(profile: FakeProfile.call, root:, children:).run(["test/a_test.exs"], changed: [])
        server = BreakCheck::ServerExecutor.new(profile: FakeProfile.call(server: true), root:, children:).start
        begin
          served = server.run(["test/a_test.exs"], changed: [])
        ensure
          server.stop
        end

        assert_equal [cold.status, cold.output], [served.status, served.output.gsub(/^@@break-check .*\n/, "")], "mode #{mode}"
      end
    end
  end

  def test_a_server_that_exited_unreaped_is_a_zombie
    with_repo("lib/a.ex" => "mode=pass\n", "test/a_test.exs" => "test") do |root|
      zombie = Process.spawn(RbConfig.ruby, "-e", "exit")
      wait_for { IO.popen(["ps", "-o", "stat=", "-p", zombie.to_s], &:read).start_with?("Z") }
      File.write(".server_pid", zombie.to_s)

      BreakCheck::ColdExecutor.new(profile: FakeProfile.call, root:, children: BreakCheck::Children.new(root)).run(["test/a_test.exs"], changed: [])

      assert_equal "pass server_alive=zombie\n", File.read(".cold_log")
    ensure
      Process.wait(zombie) if zombie
    end
  end

  def test_a_server_that_exited_and_was_reaped_is_gone
    with_repo("lib/a.ex" => "mode=pass\n", "test/a_test.exs" => "test") do |root|
      gone = Process.spawn(RbConfig.ruby, "-e", "exit")
      Process.wait(gone)
      File.write(".server_pid", gone.to_s)

      BreakCheck::ColdExecutor.new(profile: FakeProfile.call, root:, children: BreakCheck::Children.new(root)).run(["test/a_test.exs"], changed: [])

      assert_equal "pass server_alive=false\n", File.read(".cold_log")
    end
  end

  # A test, the kit or the CLI spawns every fake server: one whose parent
  # has been gone for its grace was left by a failed test or a broken stop,
  # and ends.
  def test_a_server_whose_parent_is_gone_ends_after_its_grace
    with_repo(".server_mode" => "never_ready") do
      server = orphan_server("FAKE_SERVER_ORPHAN_GRACE" => "0.5")

      wait_for(seconds: 10) { group_gone?(server) }
    ensure
      Process.kill("KILL", -server) if server&.positive? && !group_gone?(server)
    end
  end

  # Within its grace an orphan lives on, so a test that kills a server's
  # parent still sees whether the runner stopped it.
  def test_an_orphaned_server_lives_through_its_grace
    with_repo(".server_mode" => "never_ready") do
      server = orphan_server({})
      sleep 1

      refute group_gone?(server), "the orphan ended before its grace"
    ensure
      Process.kill("KILL", -server) if server&.positive? && !group_gone?(server)
    end
  end

  def test_a_running_server_is_alive
    with_repo("lib/a.ex" => "mode=pass\n", "test/a_test.exs" => "test") do |root|
      server = Process.spawn("sleep", "30")
      File.write(".server_pid", server.to_s)

      BreakCheck::ColdExecutor.new(profile: FakeProfile.call, root:, children: BreakCheck::Children.new(root)).run(["test/a_test.exs"], changed: [])

      assert_equal "pass server_alive=true\n", File.read(".cold_log")
    ensure
      if server
        Process.kill("KILL", server)
        Process.wait(server)
      end
    end
  end
  private

  # A fake server in its own group, whose parent has exited once the server
  # started; `env` reaches the server.
  def orphan_server(env)
    spawner = "pid = Process.spawn(*ARGV, pgroup: true, out: File::NULL); sleep 0.05 until File.exist?(\".server_starts\"); puts pid"
    IO.popen([env, RbConfig.ruby, "-e", spawner, RbConfig.ruby, FakeProfile::FAKE_SERVER], &:read).to_i
  end
end
