defmodule BreakFixture.QuietTest do
  use ExUnit.Case, async: true

  ExUnit.after_suite(fn _ -> IO.write("partial") end)

  test "passes" do
    assert true
  end
end
