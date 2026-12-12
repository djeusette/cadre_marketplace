defmodule BreakFixture.Shape do
  @derive {Inspect, only: [:a]}
  defstruct a: 1, b: 2

  def area(%__MODULE__{a: a, b: b}), do: a * b
end
