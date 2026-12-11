require_relative "test_helper"
require "rbconfig"

# The real CLI on a tiny Minitest repository, copied from
# test_break_server/fixtures/minitest.
class EndToEndTest < Minitest::Test
  RUNNER = File.expand_path("../break_check.rb", __dir__)
  FIXTURE = File.expand_path("../test_break_server/fixtures/minitest", __dir__)

  def test_a_minitest_repo_gets_one_proof_of_its_three_breaks
    Dir.mktmpdir("break_check_e2e") do |root|
      FileUtils.cp_r("#{FIXTURE}/.", root)

      out, status = Open3.capture2e(RbConfig.ruby, RUNNER, "breaks.json", chdir: root)

      assert_equal 1, status.exitstatus, out
      assert_includes out, "1 caught, 1 not caught, 1 doesn't compile, 0 inconclusive"
      assert_equal 1, File.readlines(File.join(root, ".breaks/ledger.jsonl")).size
    end
  end
end
