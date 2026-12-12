require_relative "test_helper"

# Half of more_breaks.json through the real runner, with the server and
# --cold, each in a copy of its own: the same verdicts and the same proofs.
# end_to_end_more_rest_test.rb runs the other half, so each file stays well
# under 60 s. A newer proof of the same swap in the same file replaces the
# older one in the ledger: the snapshot's replaces the report's.
class ExunitEndToEndMoreTest < Minitest::Test
  include ExunitHelper

  # The test file that doesn't compile loads the helper first: the server
  # run loads it at its start, for the cold baseline, and for that break.
  def test_the_server_matches_cold_on_half_of_more_breaks_json
    assert_server_matches_cold("more_breaks.json", exit_code: 1,
      only: ["twice becomes thrice", "counter starts at ten", "greeting grows",
        "platforms drop vercel for the report", "platforms drop vercel for the snapshot"],
      summary: "4 caught, 0 not caught, 1 doesn't compile, 0 inconclusive",
      ledger_names: ["counter starts at ten", "greeting grows", "platforms drop vercel for the snapshot"],
      helper_loads: [10, 3])
  end
end
