defmodule BreakFixture.ReloadCounterTest do
  use ExUnit.Case

  # The other counter is loaded under a file name, as from a beam: only its
  # md5 says it isn't the one mix built.
  test "finds the counter mix built, then loads another" do
    assert struct(BreakFixture.Counter).count == 0

    previous = Code.compiler_options(ignore_module_conflict: true)

    [{BreakFixture.Counter, binary}] =
      Code.compile_string("defmodule BreakFixture.Counter, do: defstruct(count: 5)")

    Code.compiler_options(previous)

    :code.purge(BreakFixture.Counter)
    beam = ~c"elsewhere/Elixir.BreakFixture.Counter.beam"
    {:module, BreakFixture.Counter} = :code.load_binary(BreakFixture.Counter, beam, binary)
    assert struct(BreakFixture.Counter).count == 5
  end
end
