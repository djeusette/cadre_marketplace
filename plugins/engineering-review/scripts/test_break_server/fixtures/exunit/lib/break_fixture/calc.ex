defmodule BreakFixture.Calc do
  def add(a, b), do: a + b

  def positive?(n), do: n > 0

  def double(n) do
    m = n * 2
    m
  end
end
