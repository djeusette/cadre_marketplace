defmodule BreakFixture.Pair.Left do
  def sides, do: 2
end

defmodule BreakFixture.Pair.Right do
  @sides BreakFixture.Pair.Left.sides()

  def sides, do: @sides
end
