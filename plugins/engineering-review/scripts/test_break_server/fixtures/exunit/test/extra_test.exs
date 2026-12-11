defmodule BreakFixture.ExtraTest do
  use ExUnit.Case, async: true

  test "no extra module" do
    refute Code.ensure_loaded?(BreakFixture.Extra)
  end
end
