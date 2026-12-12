require_relative "test_helper"

# breaks.json through the real runner, with the server and --cold, each in
# a copy of its own: the same verdicts and the same proofs.
class ExunitEndToEndTest < Minitest::Test
  include ExunitHelper

  # The server run loads the helper once at its start, then once for the
  # cold baseline before the break not caught runs again cold; the break
  # that doesn't compile fails before any load.
  def test_the_server_matches_cold_on_breaks_json
    assert_server_matches_cold("breaks.json", exit_code: 1,
      summary: "2 caught, 1 not caught, 1 doesn't compile, 0 inconclusive",
      ledger_names: ["add adds one", "platforms drop vercel"], helper_loads: [5, 3])
  end
end
