require_relative "breaks"

module BreakCheck
Outcome = Data.define(:brk, :result, :tests_failed, :reason) do
  def label = Outcome::LABELS.fetch(result)
end
Outcome::LABELS = {caught: "caught", not_caught: "NOT CAUGHT", doesnt_compile: "doesn't compile", inconclusive: "inconclusive"}.freeze

  # What a test run on a break says about it, in the contract's order
  # (Internals item 9). A rerun is :infrastructure, not an Outcome.
  module Classification
    TAIL = 20

    def self.call(profile, brk, run)
      output = run.output
      return outcome(brk, :inconclusive, reason: "timed out after #{profile.timeout}s") if run.status == :timed_out
      return outcome(brk, :doesnt_compile) if output.match?(profile.compile_error)
      return :infrastructure if profile.infrastructure && output.match?(profile.infrastructure)
      return outcome(brk, :inconclusive, reason: "another test run") if profile.refusal && output.match?(profile.refusal)

      names = names(profile, output)
      return outcome(brk, :caught, tests_failed: names) if names.any? && run.status == :failed
      return outcome(brk, :not_caught) if run.passed?

      outcome(brk, :inconclusive, reason: "failed with no test named: #{tail(output, 3).tr("\n", " ")}")
    end

    def self.names(profile, output) = output.scan(profile.failing_test).map(&:first).uniq

    def self.tail(output, lines = TAIL) = output.lines.last(lines).join

    def self.outcome(brk, result, tests_failed: [], reason: nil) = Outcome.new(brk:, result:, tests_failed:, reason:)
    private_class_method :outcome
  end
end
