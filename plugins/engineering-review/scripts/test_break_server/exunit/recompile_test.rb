require_relative "test_helper"

# What a change makes the server compile beside the changed file: every
# dependent mix would recompile, after what it reads, and a compile cycle
# answered `cold`.
class RecompileTest < Minitest::Test
  include ExunitHelper

  # Setup reads Platforms.platforms/0 into a module attribute. Echo, which
  # compiles too, reads Caller, which calls Echo back at runtime: a file
  # never waits for itself.
  def test_a_module_read_at_compile_time_is_recompiled_after_it
    worker = server(compiled_copy)

    outcome = verdict(worker, fixture_break("platforms drop vercel", file: "breaks.json"), "exunit")

    assert_equal :caught, outcome.result, outcome.reason
    assert_equal ["test choices lists every platform (BreakFixture.SetupTest)"], outcome.tests_failed
    after = green(worker, ["test/setup_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  # Tally builds a %Counter{}, an export reference.
  def test_a_struct_user_is_recompiled_through_its_export_reference
    worker = server(compiled_copy)

    outcome = verdict(worker, fixture_break("counter starts at ten", file: "more_breaks.json"), "exunit")

    assert_equal :caught, outcome.result, outcome.reason
    assert_equal ["test a new tally counts from zero (BreakFixture.TallyTest)"], outcome.tests_failed
    after = green(worker, ["test/tally_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  # Report reads Listing at compile time, which calls Platforms at runtime.
  def test_a_reader_of_a_runtime_dependent_is_recompiled
    worker = server(compiled_copy)

    outcome = verdict(worker, fixture_break("platforms drop vercel for the report", file: "more_breaks.json"), "exunit")

    assert_equal :caught, outcome.result, outcome.reason
    assert_equal ["test the report lists every platform (BreakFixture.ReportTest)"], outcome.tests_failed
    after = green(worker, ["test/report_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  # Census sets its default from a %Counter{} at compile time, slowly, and
  # CensusView builds a %Census{}: CensusView compiles after Census.
  def test_a_struct_user_is_recompiled_after_the_struct_it_reads
    worker = server(compiled_copy)

    outcome = verdict(worker, fixture_break("counter starts at ten for the census", file: "more_breaks.json"), "exunit")

    assert_equal :caught, outcome.result, outcome.reason
    assert_equal ["test the census view counts from zero (BreakFixture.CensusTest)"], outcome.tests_failed
    after = green(worker, ["test/census_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  # SlowSetup reads Platforms at compile time, slowly; Relay calls SlowSetup
  # at runtime; Snapshot calls Relay at compile time, so it waits for
  # SlowSetup though it never names it.
  def test_a_reader_compiles_after_what_its_calls_reach_at_runtime
    worker = server(compiled_copy)
    brk = fixture_break("platforms drop vercel for the snapshot", file: "more_breaks.json")

    served = verdict(worker, brk, "exunit")
    cold = cold(brk)

    assert_equal :caught, cold.result, cold.reason
    assert_equal [cold.result, cold.tests_failed], [served.result, served.tests_failed]
    after = green(worker, ["test/snapshot_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  # Mirror calls Bounce at compile time; Bounce calls Mirror.Source, from
  # Mirror's own file, which calls the slow SlowSetup: mirror.ex waits for
  # SlowSetup through its own module.
  def test_a_reader_compiles_after_what_its_own_modules_call_at_runtime
    worker = server(compiled_copy)
    brk = fixture_break("platforms drop vercel for the mirror", file: "more_breaks.json")

    served = verdict(worker, brk, "exunit")
    cold = cold(brk)

    assert_equal :caught, cold.result, cold.reason
    assert_equal [cold.result, cold.tests_failed], [served.result, served.tests_failed]
    after = green(worker, ["test/mirror_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  # motto.ex and motto_banner.ex both read motto.txt, and MottoBanner reads
  # the slow Motto at compile time.
  def test_changed_files_compile_after_the_changed_files_they_read
    worker = server(compiled_copy)
    brk = fixture_break("motto grows", file: "more_breaks.json")

    served = verdict(worker, brk, "exunit")
    cold = cold(brk)

    assert_equal :caught, cold.result, cold.reason
    assert_equal [cold.result, cold.tests_failed], [served.result, served.tests_failed]
    after = green(worker, ["test/motto_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  # a.ex reads B1 at compile time, and b.ex reads A1; c.ex reads B1 but is
  # in no cycle.
  def test_a_compile_cycle_answers_cold
    worker = server(compiled_copy)

    run = broken_run(worker, fixture_break("base value grows", file: "cold_breaks.json"))

    assert_equal :cold, run.status, run.output
    assert_includes run.output, "compile cycle among lib/break_fixture/cycle/a.ex, lib/break_fixture/cycle/b.ex\n"
    refute_includes run.output, "Running ExUnit"
    after = green(worker, ["test/cycle_test.exs"])
    assert_equal :passed, after.status, after.output
  end

  # a.ex, compiled first, would read the B1 loaded before b.ex compiles.
  def test_a_changed_file_in_a_compile_cycle_answers_cold
    worker = server(compiled_copy)

    run = worker.run(["test/cycle_test.exs"], changed: ["lib/break_fixture/cycle/a.ex"])

    assert_equal :cold, run.status, run.output
    assert_includes run.output, "compile cycle among lib/break_fixture/cycle/a.ex, lib/break_fixture/cycle/b.ex\n"
    refute_includes run.output, "Running ExUnit"
  end
end
