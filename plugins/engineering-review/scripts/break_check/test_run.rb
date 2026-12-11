module BreakCheck
  # One run of the tests: what it printed and how it ended, one of
  # :passed, :failed, :timed_out, :cold (the executor can't take it: run it
  # with the profile's command) or :died (the executor died during it).
  TestRun = Data.define(:output, :status) do
    def passed? = status == :passed
  end
end
