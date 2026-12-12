# Redefines a module mix built from its own source, so it stays as it was:
# mix test warns that it does.
Code.compile_file("lib/break_fixture/counter.ex")

defmodule BreakFixture.RedefineCounterTest do
  use ExUnit.Case, async: true

  test "a counter counts from zero" do
    assert %BreakFixture.Counter{}.count == 0
  end
end
