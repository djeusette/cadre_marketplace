defmodule BreakFixture.CycleTest do
  use ExUnit.Case, async: true

  alias BreakFixture.Cycle

  test "every cycle module takes the base value" do
    assert [Cycle.A1.value(), Cycle.A2.value(), Cycle.B1.value(), Cycle.C1.value()] == [1, 1, 1, 1]
  end
end
