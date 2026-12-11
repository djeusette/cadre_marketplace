# Redefines a module mix built, as it was: mix test warns that it does.
defmodule BreakFixture.Counter do
  defstruct count: 0
end

defmodule BreakFixture.RedefineCounterTest do
  use ExUnit.Case, async: true

  test "a counter counts from zero" do
    assert %BreakFixture.Counter{}.count == 0
  end
end
