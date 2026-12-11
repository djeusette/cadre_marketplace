defmodule BreakFixture.CalcTest do
  use ExUnit.Case, async: true

  alias BreakFixture.Calc

  test "add sums → total" do
    assert Calc.add(1, 2) == 3
  end

  test "positive? is true above zero and false below" do
    assert Calc.positive?(1)
    refute Calc.positive?(-1)
  end

  test "double doubles" do
    assert Calc.double(2) == 4
  end
end
