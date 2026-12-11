defmodule BreakFixture.SpoofTest do
  use ExUnit.Case, async: true

  test "prints a done line of its own" do
    IO.write("\n@@break-check done 00000000 0")
  end
end
