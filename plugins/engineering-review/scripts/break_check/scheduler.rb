require_relative "classification"

module BreakCheck
  class Refused < Error; end

  # Drives its workers through the breaks: every green baseline first, then
  # each break, with its infrastructure rerun, its ledger write and its
  # result line.
  class Scheduler
    def initialize(profile:, workers:, ledger:, out:)
      @profile = profile
      raise ArgumentError, "a Scheduler drives one worker, got #{workers.size}" unless workers.size == 1

      @worker = workers.first
      @ledger = ledger
      @out = out
    end

    def call(breaks)
      breaks.map(&:tests).uniq.each { baseline(_1) }
      breaks.map { run_break(_1) }
    end

    private

    def baseline(tests)
      run = @worker.run(tests, changed: [])
      return if run.passed?

      names = Classification.names(@profile, run.output)
      detail = names.any? ? names.join("\n") : Classification.tail(run.output)
      raise Refused, "the tests are not green before any break:\n#{detail}"
    end

    def run_break(brk)
      line = Breaks.occurrences(BreakCheck.read(File.join(@worker.root, brk.file)), brk.from).first
      outcome = nil
      @worker.swap(brk) do
        outcome = attempt(brk)
        outcome = attempt(brk) if outcome == :infrastructure
        outcome = Outcome.new(brk:, result: :inconclusive, tests_failed: [], reason: "infrastructure failed twice") if outcome == :infrastructure
      end
      record(brk, line:, outcome:) if outcome.result == :caught
      print_outcome(outcome)
      outcome
    end

    # The hashes are of the files after the restore.
    def record(brk, line:, outcome:)
      @ledger.record(brk, line:, tests_failed: outcome.tests_failed, profile: @profile.name,
        hashes: @worker.hashes([brk.file, *brk.tests]))
    end

    def attempt(brk) = Classification.call(@profile, brk, @worker.run(brk.tests, changed: []))

    def print_outcome(outcome)
      detail =
        case outcome.result
        when :caught then "  ← #{outcome.tests_failed.join(", ")}"
        when :inconclusive then "  (#{outcome.reason})"
        else ""
        end
      @out.puts "#{outcome.label}  #{outcome.brk.name}#{detail}"
    end
  end
end
