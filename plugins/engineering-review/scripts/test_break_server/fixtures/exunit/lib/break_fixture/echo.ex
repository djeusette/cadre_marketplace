defmodule BreakFixture.Echo do
  @name BreakFixture.Caller.name()

  def name, do: @name

  def platforms, do: BreakFixture.Platforms.platforms()
end
