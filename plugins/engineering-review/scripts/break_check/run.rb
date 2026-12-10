require_relative "breaks"
require_relative "children"
require_relative "cold_executor"
require_relative "ledger"
require_relative "profile"
require_relative "tree_worker"
require_relative "workspace"

module BreakCheck
  class Refused < Error; end

  Outcome = Data.define(:brk, :result, :tests_failed, :reason)

  # Runs breaks one at a time, each on a set of tests that ran green first,
  # exactly as the break runs them, and records a break as caught only when
  # the run fails and names a failing test.
  class Run
    LABELS = {caught: "caught", not_caught: "NOT CAUGHT", doesnt_compile: "doesn't compile", inconclusive: "inconclusive"}.freeze
    TAIL = 20

    def initialize(profile:, out: $stdout)
      @profile = profile
      @out = out
      @root = Dir.pwd
      @workspace = Workspace.new(@root, out:)
      @ledger = Ledger.new(@root)
      @children = Children.new(@root)
      executor = ColdExecutor.new(profile:, root: @root, children: @children).start
      @worker = TreeWorker.new(root: @root, executor:, workspace: @workspace)
    end

    def call(breaks)
      with_traps do
        @workspace.lock_and_recover do
          problems = Breaks.problems(breaks, root: @root) + @ledger.name_conflicts(breaks)
          raise Refused, problems.join("\n") if problems.any?

          proofs = breaks.to_h { [_1, @ledger.proof(_1)] }
          to_run = breaks.reject { proofs[_1] }
          to_run.map(&:tests).uniq.each { baseline(_1) }
          breaks.map { |brk| proofs[brk] ? proven(brk, proofs[brk]) : run_break(brk) }.tap { summary(_1) }
        ensure
          # A backstop for any group an executor left: stopped while the lock
          # is still held.
          @children.stop_all
        end
      end
    end

    private

    def proven(brk, proof)
      @out.puts "proven  #{brk.name}  (fresh in the ledger)"
      Outcome.new(brk:, result: :caught, tests_failed: proof["tests_failed"], reason: nil)
    end

    def baseline(tests)
      run = @worker.run(tests, changed: [])
      return if run.passed?

      names = names(run.output)
      detail = names.any? ? names.join("\n") : tail(run.output)
      raise Refused, "the tests are not green before any break:\n#{detail}"
    end

    def run_break(brk)
      line = Breaks.occurrences(BreakCheck.read(File.join(@root, brk.file)), brk.from).first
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

    def attempt(brk) = classify(brk, @worker.run(brk.tests, changed: []))

    def classify(brk, run)
      output = run.output
      return Outcome.new(brk:, result: :inconclusive, tests_failed: [], reason: "timed out after #{@profile.timeout}s") if run.status == :timed_out
      return Outcome.new(brk:, result: :doesnt_compile, tests_failed: [], reason: nil) if output.match?(@profile.compile_error)
      return :infrastructure if @profile.infrastructure && output.match?(@profile.infrastructure)
      return Outcome.new(brk:, result: :inconclusive, tests_failed: [], reason: "another test run") if @profile.refusal && output.match?(@profile.refusal)

      names = names(output)
      return Outcome.new(brk:, result: :caught, tests_failed: names, reason: nil) if names.any? && run.status == :failed
      return Outcome.new(brk:, result: :not_caught, tests_failed: [], reason: nil) if run.passed?

      Outcome.new(brk:, result: :inconclusive, tests_failed: [], reason: "failed with no test named: #{tail(output, 3).tr("\n", " ")}")
    end

    def names(output) = output.scan(@profile.failing_test).map(&:first).uniq

    def tail(output, lines = TAIL) = output.lines.last(lines).join

    # A handler only raises: a trap context can't stop and reap the test
    # run, so the ensure on the way out does.
    def with_traps
      previous = %w[INT TERM].to_h do |signal|
        [signal, trap(signal) { raise SignalException, signal }]
      end
      yield
    ensure
      previous&.each { |signal, handler| trap(signal, handler) }
    end

    def print_outcome(outcome)
      label = LABELS.fetch(outcome.result)
      detail =
        case outcome.result
        when :caught then "  ← #{outcome.tests_failed.join(", ")}"
        when :inconclusive then "  (#{outcome.reason})"
        else ""
        end
      @out.puts "#{label}  #{outcome.brk.name}#{detail}"
    end

    def summary(outcomes)
      counts = LABELS.keys.to_h { |result| [result, outcomes.count { _1.result == result }] }
      @out.puts "#{counts[:caught]} caught, #{counts[:not_caught]} not caught, " \
        "#{counts[:doesnt_compile]} doesn't compile, #{counts[:inconclusive]} inconclusive"
    end
  end
end
