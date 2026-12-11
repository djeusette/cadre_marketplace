require_relative "test_helper"

# A request with a change: the changed file compiled, the tests run on it,
# and a change the server can't map answered `cold`.
class RequestTest < Minitest::Test
  include ExunitHelper

  BANNER = "== Compilation error in file".freeze

  def test_a_caught_break_answers_one_naming_its_test
    outcome = verdict(server(compiled_copy), fixture_break("add adds one", file: "breaks.json"), "exunit")

    assert_equal :caught, outcome.result, outcome.reason
    assert_equal ["test add sums → total (BreakFixture.CalcTest)"], outcome.tests_failed
  end

  def test_a_break_no_test_sees_answers_zero
    outcome = verdict(server(compiled_copy), fixture_break("zero is positive", file: "breaks.json"), "exunit")

    assert_equal :not_caught, outcome.result, outcome.reason
  end

  def test_a_break_that_doesnt_compile_answers_one_with_mixs_banner
    worker = server(compiled_copy)

    outcome, run = classified(worker, fixture_break("add loses its parenthesis", file: "breaks.json"))

    assert_equal :doesnt_compile, outcome.result, run.output
    assert_equal :failed, run.status
    assert_equal 1, run.output.scan("#{BANNER} lib/break_fixture/calc.ex").size, run.output
    refute_includes run.output, "Running ExUnit"
    after = green(worker, ["test/calc_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  def test_a_test_file_that_doesnt_compile_answers_one_and_runs_nothing_after
    worker = server(compiled_copy)
    brk = fixture_break("twice becomes thrice", file: "more_breaks.json").with(tests: ["test/calc_test.exs", "test/macros_test.exs"])

    outcome, run = classified(worker, brk)

    assert_equal :doesnt_compile, outcome.result, run.output
    assert_equal :failed, run.status
    assert_includes run.output, "#{BANNER} test/macros_test.exs"
    refute_includes run.output, "Result:"
    after = green(worker, ["test/macros_test.exs"])
    assert_equal :passed, after.status, after.output
    assert_includes after.output, "Result: 1 passed"
  end

  # A test file that fails only once the marker test is queued in ExUnit's
  # server: the parallel compiler stops the files still compiling, not those
  # already done. Their tests neither run nor stay queued: a module still
  # queued once the request deleted it crashes a module runner in the next
  # run, which logs it. The helper includes the marker test's tag, which
  # would win over any exclusion.
  def test_a_test_file_that_fails_late_leaves_no_test_queued
    fresh_copy do |root|
      File.write(File.join(root, "test/test_helper.exs"), "ExUnit.configure(include: [:marked])\n", mode: "a")
      File.write(File.join(root, "test/marker_test.exs"), <<~EXS)
        defmodule BreakFixture.MarkerTest do
          use ExUnit.Case, async: true

          @moduletag :marked

          test "leaves a marker", do: File.write!("marker", "ran")
        end
      EXS
      File.write(File.join(root, "test/late_error_test.exs"), <<~EXS)
        queued? = fn -> inspect(:sys.get_state(ExUnit.Server)) =~ "BreakFixture.MarkerTest" end
        Stream.repeatedly(fn -> Process.sleep(10) end) |> Enum.find(fn _ -> queued?.() end)
        raise "fails late"
      EXS
      worker = server(root)

      failed = green(worker, ["test/marker_test.exs", "test/late_error_test.exs"])
      after = green(worker, ["test/macros_test.exs"])
      # Catches a crash the runner logs after the done line.
      later = green(worker, ["test/macros_test.exs"])

      assert_equal :failed, failed.status, failed.output
      assert_includes failed.output, "#{BANNER} test/late_error_test.exs"
      refute_path_exists File.join(root, "marker")
      assert_equal :passed, after.status, after.output
      assert_includes after.output, "Result: 1 passed"
      refute_includes after.output + later.output, "BreakFixture.MarkerTest"
    end
  end

  def test_a_break_in_test_support_is_compiled
    worker = server(compiled_copy)

    outcome = verdict(worker, fixture_break("sample grows", file: "more_breaks.json"), "exunit")

    assert_equal :caught, outcome.result, outcome.reason
    after = green(worker, ["test/fixtures_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  def test_an_external_resource_recompiles_its_module
    worker = server(compiled_copy)

    outcome = verdict(worker, fixture_break("greeting grows", file: "more_breaks.json"), "exunit")

    assert_equal :caught, outcome.result, outcome.reason
    assert_equal ["test greets (BreakFixture.GreetingTest)"], outcome.tests_failed
    after = green(worker, ["test/greeting_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  def test_both_modules_of_a_file_are_put_back
    worker = server(compiled_copy)

    outcome = verdict(worker, fixture_break("left sides grow", file: "more_breaks.json"), "exunit")

    assert_equal :caught, outcome.result, outcome.reason
    after = green(worker, ["test/pair_test.exs", "test/calc_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  def test_a_file_mix_does_not_compile_answers_cold
    worker = server(compiled_copy)

    ["README.md", "test/calc_test.exs", "mix.exs"].each do |path|
      run = worker.run(["test/calc_test.exs"], changed: [path])

      assert_equal :cold, run.status, "#{path}: #{run.output}"
      assert_includes run.output, "#{path} is not a source mix compiles"
      refute_includes run.output, "Running ExUnit", path
    end
  end

  # The server prints what cold prints, so it leaves stdio's encoding as
  # `mix test` leaves it: Latin-1 under LANG=C, where → reads \x{2192}.
  def test_a_non_ascii_name_reads_as_cold_names_it_under_lang_c
    lang_c = {"LANG" => "C", "LC_ALL" => "C"}
    brk = fixture_break("add adds one", file: "breaks.json")

    served = verdict(server(compiled_copy, env: lang_c), brk, "exunit")
    cold = cold(brk, env: lang_c)

    assert_equal :caught, served.result, served.reason
    assert_equal :caught, cold.result, cold.reason
    assert_equal ["test add sums \\x{2192} total (BreakFixture.CalcTest)"], cold.tests_failed
    assert_equal cold.tests_failed, served.tests_failed
  end

  private

  # The Outcome of the break's run, and the run, for a test that reads both.
  def classified(worker, brk)
    run = broken_run(worker, brk)
    [BreakCheck::Classification.call(load_profile(worker.root, "exunit", {}), brk, run), run]
  end
end
