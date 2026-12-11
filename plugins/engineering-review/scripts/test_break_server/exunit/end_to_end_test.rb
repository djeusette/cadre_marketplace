require_relative "test_helper"

# breaks.json through the real runner, with the server and --cold, each in
# a copy of its own: the same verdicts and the same proofs.
class ExunitEndToEndTest < Minitest::Test
  include ExunitHelper

  def test_the_server_matches_cold_on_breaks_json
    fresh_copy do |cold_root|
      fresh_copy do |served_root|
        cold, cold_status = run_script(RUNNER, "breaks.json", "--cold", root: cold_root)
        served, served_status = run_script(RUNNER, "breaks.json", root: served_root)

        assert_equal [1, "2 caught, 1 not caught, 1 doesn't compile, 0 inconclusive"], [cold_status.exitstatus, summary(cold)], cold
        assert_equal [cold_status.exitstatus, summary(cold)], [served_status.exitstatus, summary(served)], served
        refute_includes served, "server didn't start"
        assert_equal ["add adds one", "platforms drop vercel"], ledger(cold_root).map { _1["name"] }
        assert_equal ledger(cold_root), ledger(served_root)
        refute children_left?(cold_root) || children_left?(served_root), "a process is still tracked"
      end
    end
  end
end
