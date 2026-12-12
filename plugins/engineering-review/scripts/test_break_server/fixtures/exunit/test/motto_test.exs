defmodule BreakFixture.MottoTest do
  use ExUnit.Case, async: true

  test "the banner shouts the motto" do
    assert BreakFixture.MottoBanner.text() == "KEEP GOING"
  end
end
