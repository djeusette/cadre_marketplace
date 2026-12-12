require_relative "test_helper"

# The other half of more_breaks.json (see end_to_end_more_test.rb) through
# the real runner, with the server and --cold, each in a copy of its own:
# the same verdicts and the same proofs.
class ExunitEndToEndMoreRestTest < Minitest::Test
  include ExunitHelper

  # Every break caught: the server run loads the helper once, at its start.
  def test_the_server_matches_cold_on_the_rest_of_more_breaks_json
    assert_server_matches_cold("more_breaks.json", exit_code: 0,
      only: ["sample grows", "left sides grow", "counter starts at ten for the census", "motto grows",
        "platforms drop vercel for the mirror"],
      summary: "5 caught, 0 not caught, 0 doesn't compile, 0 inconclusive",
      ledger_names: ["counter starts at ten for the census", "left sides grow", "motto grows",
        "platforms drop vercel for the mirror", "sample grows"],
      helper_loads: [10, 1])
  end
end
