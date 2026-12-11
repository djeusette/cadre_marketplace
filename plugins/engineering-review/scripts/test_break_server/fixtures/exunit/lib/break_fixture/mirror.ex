defmodule BreakFixture.Mirror.Source do
  def choices, do: BreakFixture.SlowSetup.choices()
end

defmodule BreakFixture.Mirror do
  @choices BreakFixture.Bounce.choices()

  def choices, do: @choices
end
