defmodule BreakFixture.Motto do
  @external_resource "lib/break_fixture/motto.txt"

  # Slow, so a file compiled beside it reads the Motto already loaded.
  Process.sleep(500)
  @text "lib/break_fixture/motto.txt" |> File.read!() |> String.trim()

  def text, do: @text
end
