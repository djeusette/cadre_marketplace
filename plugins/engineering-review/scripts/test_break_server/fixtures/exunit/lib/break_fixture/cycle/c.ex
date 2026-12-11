defmodule BreakFixture.Cycle.C1 do
  @v BreakFixture.Cycle.B1.value()

  def value, do: @v
end
