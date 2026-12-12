defmodule BreakFixture.MirrorTest do
  use ExUnit.Case, async: true

  test "the mirror lists every platform" do
    assert BreakFixture.Mirror.choices() == [:fly, :vercel]
  end
end
