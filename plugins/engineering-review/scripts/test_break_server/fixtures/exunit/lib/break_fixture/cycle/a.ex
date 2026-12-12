defmodule BreakFixture.Cycle.A1 do
  @v BreakFixture.Cycle.Base.value()

  def value, do: @v
end

defmodule BreakFixture.Cycle.A2 do
  @v BreakFixture.Cycle.B1.value()

  def value, do: @v
end
