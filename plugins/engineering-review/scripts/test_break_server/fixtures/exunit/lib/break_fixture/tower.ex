defmodule BreakFixture.Tower do
  require BreakFixture.Beacon

  def signal, do: BreakFixture.Beacon.signal()
end
