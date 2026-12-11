defmodule BreakFixture.SnapshotTest do
  use ExUnit.Case, async: true

  test "the snapshot lists every platform" do
    assert BreakFixture.Snapshot.choices() == [:fly, :vercel]
  end
end
