defmodule BreakFixture.ShapeTest do
  use ExUnit.Case, async: true

  test "area multiplies the sides" do
    assert BreakFixture.Shape.area(%BreakFixture.Shape{}) == 2
  end
end
