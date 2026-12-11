defmodule BreakFixture.TowerTest do
  use ExUnit.Case, async: true

  test "the tower signals" do
    assert BreakFixture.Tower.signal() == :on
  end
end
