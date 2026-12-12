defmodule BreakFixture.MacrosTest do
  use ExUnit.Case, async: true

  import BreakFixture.Macros

  test "twice doubles" do
    assert twice(2) == 4
  end
end
