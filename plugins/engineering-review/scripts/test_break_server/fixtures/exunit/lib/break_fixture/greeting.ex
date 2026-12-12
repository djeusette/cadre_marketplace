defmodule BreakFixture.Greeting do
  @external_resource "lib/break_fixture/greeting.txt"
  @text "lib/break_fixture/greeting.txt" |> File.read!() |> String.trim()

  def greet, do: @text
end
