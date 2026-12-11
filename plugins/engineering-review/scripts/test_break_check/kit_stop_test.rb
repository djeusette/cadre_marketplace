require_relative "test_helper"
require_relative "fake_profile"
require_relative "../test_break_server/kit"
require "stringio"

# How the protocol test kit judges a server's group gone after EOF, alone
# in its file: a kit that never sees a group gone waits out its 5 s twice
# per run, which every test of kit_test.rb would add up.
class KitStopTest < Minitest::Test
  include RepoHelper

  # Its group outlives the EOF by a second, within the 5 s it has: the kit
  # waits for it, and a zombie leader is gone.
  def test_a_server_that_takes_a_second_to_stop_after_eof_stops_on_eof
    files = {"lib/a.ex" => "mode=pass\n", "test/a_test.exs" => "test", "test/spoof_test.exs" => "test",
             "test/slow_test.exs" => "test", ".server_mode" => "slow_stop",
             "kit.json" => JSON.generate({"breaks" => "breaks.json", "spoof_test" => "test/spoof_test.exs", "slow_test" => "test/slow_test.exs"}),
             "breaks.json" => JSON.generate([mode_break("fail").to_h]),
             ".break-check.json" => RepoHelper.settings({"fake" => FakeProfile.fields(server: true, timeout: 8)})}
    with_repo(files) do |root|
      out = StringIO.new
      code = BreakServerKit.run(["--root", root, "--profile", "fake"], out:)

      assert_equal [0, "ok stops on EOF"], [code, out.string.lines(chomp: true).last]
      refute File.exist?(".breaks/child"), "a process is still tracked"
    end
  end
end
