defmodule BreakFixture.LateImplTest do
  use ExUnit.Case, async: true

  defmodule Point do
    defstruct x: 0
  end

  # Inspect is consolidated before test files load, so this warns and is
  # never dispatched to.
  defimpl Inspect, for: Point do
    def inspect(_point, _opts), do: "#Point<>"
  end

  test "a point still inspects as a struct" do
    assert inspect(%Point{}) == "%BreakFixture.LateImplTest.Point{x: 0}"
  end
end
