require_relative "test_helper"

# The first half of more_breaks.json through the real runner, with the
# server and --cold, each in a copy of its own: the same verdicts and the
# same proofs. end_to_end_ordering_test.rb runs the other half, so each
# file stays under 60 s.
class ExunitEndToEndMoreTest < Minitest::Test
  include ExunitHelper

  BREAKS = ["twice becomes thrice", "counter starts at ten", "greeting grows", "sample grows", "left sides grow"].freeze

  def test_the_server_matches_cold_on_the_first_half_of_more_breaks_json
    fresh_copy do |cold_root|
      fresh_copy do |served_root|
        cold, cold_status = run_script(RUNNER, breaks_subset(cold_root, "more_breaks.json", BREAKS), "--cold", root: cold_root)
        served, served_status = run_script(RUNNER, breaks_subset(served_root, "more_breaks.json", BREAKS), root: served_root)

        assert_equal [1, "4 caught, 0 not caught, 1 doesn't compile, 0 inconclusive"], [cold_status.exitstatus, summary(cold)], cold
        assert_equal [cold_status.exitstatus, summary(cold)], [served_status.exitstatus, summary(served)], served
        refute_includes served, "server didn't start"
        assert_equal ["counter starts at ten", "greeting grows", "left sides grow", "sample grows"], ledger(cold_root).map { _1["name"] }
        assert_equal ledger(cold_root), ledger(served_root)
        refute children_left?(cold_root) || children_left?(served_root), "a process is still tracked"
      end
    end
  end
end
