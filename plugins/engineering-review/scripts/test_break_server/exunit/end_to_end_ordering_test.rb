require_relative "test_helper"

# The second half of more_breaks.json, the breaks whose tests read a
# changed module through others compiled in order, through the real runner,
# with the server and --cold, each in a copy of its own: the same verdicts
# and the same proofs. A newer proof of the same swap in the same file
# replaces the older one in the ledger: the three breaks of platforms.ex
# leave the mirror's.
class ExunitEndToEndOrderingTest < Minitest::Test
  include ExunitHelper

  BREAKS = ["platforms drop vercel for the report", "counter starts at ten for the census",
    "platforms drop vercel for the snapshot", "motto grows", "platforms drop vercel for the mirror"].freeze

  def test_the_server_matches_cold_on_the_second_half_of_more_breaks_json
    fresh_copy do |cold_root|
      fresh_copy do |served_root|
        cold, cold_status = run_script(RUNNER, breaks_subset(cold_root, "more_breaks.json", BREAKS), "--cold", root: cold_root)
        served, served_status = run_script(RUNNER, breaks_subset(served_root, "more_breaks.json", BREAKS), root: served_root)

        assert_equal [0, "5 caught, 0 not caught, 0 doesn't compile, 0 inconclusive"], [cold_status.exitstatus, summary(cold)], cold
        assert_equal [cold_status.exitstatus, summary(cold)], [served_status.exitstatus, summary(served)], served
        refute_includes served, "server didn't start"
        assert_equal ["counter starts at ten for the census", "motto grows", "platforms drop vercel for the mirror"],
          ledger(cold_root).map { _1["name"] }
        assert_equal ledger(cold_root), ledger(served_root)
        refute children_left?(cold_root) || children_left?(served_root), "a process is still tracked"
      end
    end
  end
end
