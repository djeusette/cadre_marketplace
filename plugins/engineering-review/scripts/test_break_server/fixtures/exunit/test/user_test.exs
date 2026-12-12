defmodule BreakFixture.UserTest do
  use ExUnit.Case, async: true

  test "total adds one and two" do
    assert BreakFixture.User.total() == 3
  end
end
