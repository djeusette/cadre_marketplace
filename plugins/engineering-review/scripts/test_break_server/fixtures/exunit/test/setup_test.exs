defmodule BreakFixture.SetupTest do
  use ExUnit.Case, async: true

  test "choices lists every platform" do
    assert BreakFixture.Setup.choices() == [:fly, :vercel]
  end
end
