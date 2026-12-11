defmodule BreakFixture.FixturesTest do
  use ExUnit.Case, async: true

  test "sample is three" do
    assert BreakFixture.Fixtures.sample() == 3
  end
end
