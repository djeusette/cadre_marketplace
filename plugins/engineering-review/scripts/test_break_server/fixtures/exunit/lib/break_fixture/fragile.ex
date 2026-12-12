defmodule BreakFixture.Fragile do
  @on_load :check

  # Fails to load, as a NIF whose library is missing, when the variable is set.
  def check, do: if(System.get_env("BREAK_FIXTURE_ON_LOAD_FAILS"), do: :error, else: :ok)
end
