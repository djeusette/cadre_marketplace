defmodule BreakFixture.CensusTest do
  use ExUnit.Case, async: true

  test "the census view counts from zero" do
    assert BreakFixture.CensusView.count() == 0
  end
end
