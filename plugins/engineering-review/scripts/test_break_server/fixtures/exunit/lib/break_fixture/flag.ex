defmodule BreakFixture.Flag do
  def double(n) do
    if Application.get_env(:break_fixture, :fast, false) do
      n + n
    else
      n * 2
    end
  end
end
