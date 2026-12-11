if System.get_env("BREAK_FIXTURE_SLOW_HELPER") do
  IO.puts("helper loading")
  Process.sleep(10_000)
end

ExUnit.start()
