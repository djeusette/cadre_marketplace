defmodule BreakFixture.Census do
  # Slow, so a file compiled beside it reads the Census already loaded.
  Process.sleep(500)

  defstruct count: %BreakFixture.Counter{}.count
end
