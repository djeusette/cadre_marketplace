defmodule BreakFixture.GreetingTest do
  use ExUnit.Case, async: true

  test "greets" do
    assert BreakFixture.Greeting.greet() == "Hello"
  end
end
