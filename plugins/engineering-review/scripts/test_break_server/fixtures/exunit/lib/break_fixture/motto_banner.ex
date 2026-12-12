defmodule BreakFixture.MottoBanner do
  @external_resource "lib/break_fixture/motto.txt"
  @text String.upcase(BreakFixture.Motto.text())

  def text, do: @text
end
