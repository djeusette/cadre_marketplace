defmodule BreakFixture.TallyTest do
  use ExUnit.Case, async: true

  test "a new tally counts from zero" do
    assert BreakFixture.Tally.new().count == 0
  end
end
