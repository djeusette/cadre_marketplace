defmodule BreakFixture.PairTest do
  use ExUnit.Case, async: true

  test "both sides are two" do
    assert BreakFixture.Pair.Left.sides() == 2
    assert BreakFixture.Pair.Right.sides() == 2
  end
end
