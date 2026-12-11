defmodule BreakFixture.Cycle.B1 do
  @v BreakFixture.Cycle.A1.value()

  def value, do: @v
end
