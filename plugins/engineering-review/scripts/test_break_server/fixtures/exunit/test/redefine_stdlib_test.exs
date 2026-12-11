defmodule BreakFixture.RedefineStdlibTest do
  use ExUnit.Case

  # Date.Range comes from Elixir's own beam, not from this project's.
  test "finds Date.Range as Elixir built it, then redefines it" do
    Code.ensure_loaded!(Date.Range)
    refute function_exported?(Date.Range, :redefined?, 0)

    previous = Code.compiler_options(ignore_module_conflict: true)
    Module.create(Date.Range, quote(do: def(redefined?, do: true)), Macro.Env.location(__ENV__))
    Code.compiler_options(previous)

    assert function_exported?(Date.Range, :redefined?, 0)
  end
end
