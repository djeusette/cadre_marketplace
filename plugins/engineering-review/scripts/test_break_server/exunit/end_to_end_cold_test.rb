require_relative "test_helper"

# cold_breaks.json, a cycle's base module changed, through the real runner,
# with the server and --cold, each in a copy of its own: the same verdicts
# and the same proofs.
class ExunitEndToEndColdTest < Minitest::Test
  include ExunitHelper

  def test_the_server_matches_cold_on_cold_breaks_json
    fresh_copy do |cold_root|
      fresh_copy do |served_root|
        cold, cold_status = run_script(RUNNER, "cold_breaks.json", "--cold", root: cold_root)
        served, served_status = run_script(RUNNER, "cold_breaks.json", root: served_root)

        assert_equal [0, "1 caught, 0 not caught, 0 doesn't compile, 0 inconclusive"], [cold_status.exitstatus, summary(cold)], cold
        assert_equal [cold_status.exitstatus, summary(cold)], [served_status.exitstatus, summary(served)], served
        refute_includes served, "server didn't start"
        assert_equal ["base value grows"], ledger(cold_root).map { _1["name"] }
        assert_equal ledger(cold_root), ledger(served_root)
        refute children_left?(cold_root) || children_left?(served_root), "a process is still tracked"
      end
    end
  end
end
