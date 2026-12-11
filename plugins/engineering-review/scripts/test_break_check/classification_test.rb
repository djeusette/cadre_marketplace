require_relative "test_helper"
require_relative "../break_check/classification"
require_relative "../break_check/test_run"
require_relative "fake_profile"

class ClassificationTest < Minitest::Test
  FAILED_NAME = "  1) test big (ATest)\n"
  INFRA = "** (Postgrex.Error) FATAL 53300 (too_many_connections)\n"

  def test_a_timed_out_run_is_inconclusive
    outcome = classify(a_run(FAILED_NAME, :timed_out), timeout: 7)

    assert_equal [:inconclusive, "timed out after 7s"], [outcome.result, outcome.reason]
  end

  def test_a_timeout_wins_over_a_compile_error
    assert_equal :inconclusive, classify(a_run("== Compilation error in file lib/a.ex ==", :timed_out)).result
  end

  def test_a_compile_error_does_not_compile
    assert_equal :doesnt_compile, classify(a_run("== Compilation error in file lib/a.ex ==\n#{FAILED_NAME}", :failed)).result
  end

  def test_infrastructure_wins_over_failing_names
    assert_equal :infrastructure, classify(a_run(INFRA + FAILED_NAME, :failed))
  end

  def test_a_refusal_is_inconclusive_with_its_reason
    outcome = classify(a_run("Another mix test run is using this partition\n#{FAILED_NAME}", :failed))

    assert_equal [:inconclusive, "another test run"], [outcome.result, outcome.reason]
  end

  def test_a_failed_run_naming_tests_is_caught_with_the_names
    outcome = classify(a_run(FAILED_NAME + FAILED_NAME, :failed))

    assert_equal [:caught, ["test big (ATest)"]], [outcome.result, outcome.tests_failed]
  end

  def test_names_in_a_passing_run_are_not_caught
    assert_equal :not_caught, classify(a_run(FAILED_NAME, :passed)).result
  end

  def test_a_failure_without_names_is_inconclusive_with_the_tail
    outcome = classify(a_run("a\nb\nc\nd\n", :failed))

    assert_equal [:inconclusive, "failed with no test named: b c d "], [outcome.result, outcome.reason]
  end

  def test_a_cold_run_is_inconclusive
    assert_equal :inconclusive, classify(a_run("", :cold)).result
  end

  def test_the_break_comes_back_on_the_outcome
    assert_equal brk, classify(a_run(FAILED_NAME, :passed)).brk
  end

  def test_a_profile_without_an_infrastructure_pattern_never_reruns
    profile = FakeProfile.call.with(infrastructure: nil, refusal: nil)

    assert_equal :caught, BreakCheck::Classification.call(profile, brk, a_run(INFRA + FAILED_NAME, :failed)).result
  end

  def test_the_tail_is_the_last_twenty_lines
    output = (1..25).map { "line #{_1}\n" }.join

    assert_equal (6..25).map { "line #{_1}\n" }.join, BreakCheck::Classification.tail(output)
  end

  private

  def brk = BreakCheck::Break.new(name: "a break", file: "lib/a.ex", from: "a > 1", to: "a >= 1", tests: ["test/a_test.exs"])

  def a_run(output, status) = BreakCheck::TestRun.new(output:, status:)

  def classify(a_run, timeout: 10) = BreakCheck::Classification.call(FakeProfile.call(timeout:), brk, a_run)
end
