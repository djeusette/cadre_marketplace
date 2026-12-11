defmodule BreakFixture.Setup do
  @platforms BreakFixture.Platforms.platforms()

  def choices, do: @platforms
end
