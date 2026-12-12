defmodule BreakFixture.FlagTest do
  use ExUnit.Case

  # Under seed 0 this test runs first, so it never sees :fast set, unless
  # something before this run left it set.
  test "a doubles" do
    assert BreakFixture.Flag.double(2) == 4
  end

  test "b switches to fast mode" do
    Application.put_env(:break_fixture, :fast, true)
    assert Application.get_env(:break_fixture, :fast)
  end
end
