require_relative "test_helper"

# The protocol test kit on the ExUnit server, over a copy of the fixture:
# its expected verdicts come from the fixture's cold runs.
class ExunitKitTest < Minitest::Test
  include ExunitHelper

  def test_the_exunit_server_passes_the_kit
    fresh_copy do |root|
      output, status = run_script(KIT, "--root", root, "--profile", "exunit", root:)

      assert_equal ["ok cold verdicts", "ok ready once", "ok own id", "ok same verdicts, file order",
        "ok same verdicts, reverse order", "ok back to start", "ok cold change", "ok stops on EOF"], output.lines(chomp: true)
      assert_equal 0, status.exitstatus, output
      refute children_left?(root), "a process is still tracked"
    end
  end
end
