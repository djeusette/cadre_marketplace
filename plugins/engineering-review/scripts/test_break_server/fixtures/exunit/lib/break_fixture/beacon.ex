defmodule BreakFixture.Beacon do
  defmacro signal, do: quote(do: BreakFixture.Lamp.light())
end

defmodule BreakFixture.Lamp do
  def light, do: :on
end
