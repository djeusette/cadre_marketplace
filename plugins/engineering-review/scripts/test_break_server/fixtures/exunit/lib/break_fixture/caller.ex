defmodule BreakFixture.Caller do
  def name, do: :caller

  def echo, do: BreakFixture.Echo.platforms()
end
