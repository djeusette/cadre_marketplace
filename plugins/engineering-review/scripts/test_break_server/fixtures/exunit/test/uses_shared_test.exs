Code.require_file("shared/helper.exs", __DIR__)

defmodule BreakFixture.UsesSharedTest do
  use ExUnit.Case, async: true

  test "the shared helper gives three" do
    assert BreakFixture.SharedHelper.three() == 3
  end
end
