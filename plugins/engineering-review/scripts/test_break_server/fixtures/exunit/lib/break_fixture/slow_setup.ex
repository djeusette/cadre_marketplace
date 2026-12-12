defmodule BreakFixture.SlowSetup do
  # Slow, so a file compiled beside it reads the SlowSetup already loaded.
  Process.sleep(500)
  @platforms BreakFixture.Platforms.platforms()

  def choices, do: @platforms
end
