require_relative "classification"
require_relative "executor"

module BreakCheck
  # Drives its workers through the breaks, chunk by chunk: the chunk's green
  # baseline, each break, and on a server the chunk's closing green run.
  # Only a server's caught is kept, once that closing run vouches for it;
  # its other verdicts that are not final rerun cold once the servers are
  # gone.
  class Scheduler
    # A server's verdicts the cold queue reruns.
    RERUN_COLD = %i[not_caught doesnt_compile].freeze

    # A server's answers to a green run that say nothing of the tests.
    SERVER_DEATHS = %i[died cold].freeze

    # A caught break and what its ledger line keeps, as they were right
    # after its restore.
    Proof = Data.define(:outcome, :line, :hashes)

    # The breaks grouped by their test files, first seen first, each group
    # cut into chunks of at most ⌈breaks ÷ jobs⌉; the largest come first.
    def self.chunks(breaks, jobs)
      size = (breaks.size / jobs.to_f).ceil
      chunks = breaks.group_by(&:tests).values.flat_map { _1.each_slice(size).to_a }
      chunks.each_with_index.sort_by { |chunk, index| [-chunk.size, index] }.map(&:first)
    end

    # `make_cold` and `make_server` give a worker a new executor, not
    # started; `make_server` is nil when the run has no server.
    def initialize(profile:, workers:, ledger:, out:, make_cold:, make_server:)
      @profile = profile
      raise ArgumentError, "a Scheduler drives one worker, got #{workers.size}" unless workers.size == 1

      @worker = workers.first
      @ledger = ledger
      @out = out
      @make_cold = make_cold
      @make_server = make_server
    end

    # The outcomes, in the breaks order.
    def call(breaks)
      @outcomes = {}
      @cold_queue = []
      # Not started yet: a server starts at the first chunk that needs it.
      @worker.replace_executor(@make_server.call(@worker)) if @make_server
      # One worker: one chunk per set of tests.
      Scheduler.chunks(breaks, 1).each { run_chunk(_1) }
      run_cold_queue
      breaks.map { @outcomes.fetch(_1) }
    end

    private

    def run_chunk(chunk)
      @worker.executor.start unless @worker.executor.alive?
      tests = chunk.first.tests
      baseline = @worker.run(tests, changed: [])
      return drop_server(chunk) if SERVER_DEATHS.include?(baseline.status)

      refuse(tests, baseline) unless baseline.passed?
      held = []
      chunk.each { run_break(_1, held) }
      close_chunk(tests, held) if @worker.executor.server?
    end

    # The cold queue runs once the servers are stopped, so no server's
    # state reaches its runs.
    def run_cold_queue
      @worker.replace_executor(@make_cold.call(@worker).start)
      Scheduler.chunks(@cold_queue, 1).each { run_chunk(_1) }
    end

    # A server's held proofs are kept only once a green run after them
    # passes: a red one means a break's state leaked into the server.
    def close_chunk(tests, held)
      if @worker.run(tests, changed: []).passed?
        held.each { keep(_1) }
      else
        drop_server(held.map { _1.outcome.brk })
      end
    end

    # The breaks go to the cold queue, and the server is replaced by one
    # that starts when the worker runs again.
    def drop_server(breaks)
      @cold_queue.concat(breaks)
      @worker.replace_executor(@make_server.call(@worker))
    end

    def refuse(tests, run)
      names = Classification.names(@profile, run.output)
      detail = names.any? ? names.join("\n") : Classification.tail(run.output)
      raise Refused, "the tests are not green before their breaks (#{@worker.label}: #{tests.join(", ")}):\n#{detail}"
    end

    # A server's caught goes to `held`, its Proof kept only once the
    # chunk's closing run passes; every other verdict is final or queued
    # cold.
    def run_break(brk, held)
      outcome = nil
      @worker.swap(brk) { outcome = verdict(brk) }
      server = @worker.executor.server?
      if outcome == :cold || (server && RERUN_COLD.include?(outcome.result))
        @cold_queue << brk
      elsif outcome.result != :caught
        final(outcome)
      elsif server
        held << proof(brk, outcome)
      else
        keep(proof(brk, outcome))
      end
    end

    # Taken right after the restore.
    def proof(brk, outcome) = Proof.new(outcome:, line: line(brk), hashes: @worker.hashes([brk.file, *brk.tests]))

    # The Outcome of the break's run, :cold when the server can't take it.
    def verdict(brk)
      outcome = attempt(brk)
      outcome = attempt(brk) if outcome == :infrastructure
      return outcome unless outcome == :infrastructure

      Outcome.new(brk:, result: :inconclusive, tests_failed: [], reason: "infrastructure failed twice")
    end

    def attempt(brk)
      run = @worker.run(brk.tests, changed: [brk.file])
      return :cold if run.status == :cold

      Classification.call(@profile, brk, run)
    end

    def line(brk) = Breaks.occurrences(BreakCheck.read(File.join(@worker.root, brk.file)), brk.from).first

    def keep(proof)
      outcome = proof.outcome
      @ledger.record(outcome.brk, line: proof.line, tests_failed: outcome.tests_failed, profile: @profile.name, hashes: proof.hashes)
      final(outcome)
    end

    def final(outcome)
      @outcomes[outcome.brk] = outcome
      print_outcome(outcome)
    end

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
