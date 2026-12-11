require_relative "test_helper"
require_relative "fake_profile"
require_relative "../break_check/partition_claims"
require_relative "../test_break_server/kit"
require "stringio"

# What makes the protocol test kit refuse to run, exit 2, before any test.
class KitRefusalTest < Minitest::Test
  include RepoHelper

  KIT_JSON = JSON.generate({"breaks" => "breaks.json", "spoof_test" => "test/a_test.exs", "slow_test" => "test/a_test.exs"})

  def test_a_root_is_required
    assert_equal [2, "--root DIR is required\n"], kit("--profile", "fake")
  end

  def test_an_unknown_flag_is_refused
    assert_equal [2, "invalid option: --bogus\n"], kit("--bogus")
  end

  def test_a_partition_that_is_not_a_number_is_refused
    assert_equal [2, "invalid argument: --partition x\n"], kit("--root", ".", "--partition", "x")
  end

  def test_a_profile_without_a_server_is_refused
    with_repo(files(FakeProfile.fields)) do |root|
      assert_equal [2, "profile fake has no server\n"], kit("--root", root, "--profile", "fake")
    end
  end

  def test_a_kit_json_missing_a_key_is_refused
    with_repo(files.merge("kit.json" => JSON.generate({"breaks" => "breaks.json", "spoof_test" => "test/a_test.exs"}))) do |root|
      assert_equal [2, "kit.json: missing slow_test\n"], kit("--root", root, "--profile", "fake")
    end
  end

  def test_a_root_without_kit_json_is_refused
    with_repo(files.except("kit.json")) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal 2, code
      assert_match(/\Acannot read kit\.json: No such file or directory/, out)
    end
  end

  def test_a_kit_json_that_is_not_json_is_refused
    with_repo(files.merge("kit.json" => "{")) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal 2, code
      assert_match(/\Acannot read kit\.json: /, out)
    end
  end

  def test_a_break_whose_swap_misses_is_refused_before_any_test
    with_repo(files.merge("breaks.json" => JSON.generate([brk(from: "nowhere", to: "x").to_h]))) do |root|
      code, out = kit("--root", root, "--profile", "fake")

      assert_equal [2, "a break: from not found in lib/a.ex (0 occurrences)\n"], [code, out]
      refute File.exist?(".server_pid"), "a server started"
    end
  end

  def test_a_partition_another_break_check_holds_is_refused
    fields = FakeProfile.fields(server: true).merge("env" => {"MIX_TEST_PARTITION" => "{partition}"})
    with_repo(files(fields)) do |root|
      code, out = BreakCheck::PartitionClaims.claim(root, [3]) { kit("--root", root, "--profile", "fake", "--partition", "3") }

      assert_equal 2, code
      assert_match(/\Apartition 3 is held by another break check/, out)
      refute File.exist?(".server_pid"), "a server started"
    end
  end

  # A server command that does not exist raises, as it does in the runner.
  def test_a_server_command_that_does_not_exist_raises_and_leaves_no_process
    fields = FakeProfile.fields(server: true)
    fields["server"] = fields["server"].merge("command" => ["/nonexistent/server"])
    with_repo(files(fields)) do |root|
      assert_raises(Errno::ENOENT) { kit("--root", root, "--profile", "fake") }
      refute File.exist?(".breaks/child"), "a process is still tracked"
    end
  end

  def files(fields = FakeProfile.fields(server: true))
    {"lib/a.ex" => "mode=pass\nx = 1\n", "test/a_test.exs" => "test", "kit.json" => KIT_JSON,
     "breaks.json" => JSON.generate([brk(from: "x = 1", to: "x = 2").to_h]),
     ".break-check.json" => RepoHelper.settings({"fake" => fields})}
  end

  def kit(*argv)
    out = StringIO.new
    code = BreakServerKit.run(argv, out:)
    [code, out.string]
  end
end
