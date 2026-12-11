require_relative "breaks"

module BreakCheck
  # Where a break happens. Every worker includes this module and answers:
  #
  # - `root` → the directory whose files it breaks and runs tests in.
  # - `label` → its name in messages.
  # - `prepare` → the files it put back, once a break a killed run left in
  #   it is undone.
  # - `swap(brk) { … }` → the block's value, run while the file holds the
  #   break; the file is put back when the block returns or raises.
  # - `executor` → the executor its test runs go through.
  # - `replace_executor(executor)` → executor, once the old one is stopped.
  # - `run(tests, changed:)` → a TestRun, through its executor.
  # - `hashes(paths)` → `{path => sha256}` of the files as this worker
  #   holds them, nil for a file that is not there.
  # - `close` → nil, once its executor is stopped.
  #
  # A worker's partition is its executor's business: the profile is built
  # with it.
  #
  # The contract tests in test_break_check/worker_contract.rb hold every
  # worker to this.
  module Worker
  end
end
