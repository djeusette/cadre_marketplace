require_relative "breaks"
require_relative "test_run"

module BreakCheck
  # An executor that could not get ready; the message is the reason.
  class NotStarted < Error; end

  # The tests refuse to run, a partition is held elsewhere, or the tests are
  # not green before their breaks: the command stops, exit 2.
  class Refused < Error; end

  # How a test run happens. Every executor includes this module and answers:
  #
  # - `start` → self, ready to take runs; raises NotStarted with the reason,
  #   or Refused when the tests refuse to run.
  # - `run(tests, changed:)` → a TestRun of the test files `tests`, with
  #   `changed` the files that differ from the last run.
  # - `alive?` → whether it can take another run.
  # - `stop` → nil, once every process it started is stopped and reaped.
  #
  # The contract tests in test_break_check/executor_contract.rb hold every
  # executor to this.
  module Executor
    def server? = false
  end
end
