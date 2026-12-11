require_relative "test_helper"
require_relative "../break_check"
require_relative "fake_profile"
require "stringio"

class SchedulerTest < Minitest::Test
  include RepoHelper

  FILES = {"lib/a.ex" => "mode=pass\n", "lib/b.ex" => "mode=pass\n", "test/a_test.exs" => "test"}.freeze

  def test_outcomes_come_back_in_the_breaks_order
    with_repo(FILES) do
      outcomes = schedule([mode_break("fail", file: "lib/b.ex"), mode_break("garbage")])

      assert_equal [:caught, :inconclusive], outcomes.map(&:result)
    end
  end

  def test_a_red_baseline_refuses_before_any_break_runs
    with_repo(FILES.merge("lib/a.ex" => "mode=fail\nx = 1\n")) do
      error = assert_raises(BreakCheck::Refused) { schedule([brk(from: "x = 1", to: "x = 2")]) }

      assert_equal "the tests are not green before any break:\ntest big (ATest)", error.message
      refute_includes File.read("lib/a.ex"), "x = 2"
    end
  end

  def test_a_red_baseline_without_names_shows_the_output_tail
    with_repo(FILES.merge("lib/a.ex" => "mode=garbage\nx = 1\n")) do
      error = assert_raises(BreakCheck::Refused) { schedule([brk(from: "x = 1", to: "x = 2")]) }

      assert_equal "the tests are not green before any break:\nsomething exploded\n", error.message
    end
  end

  def test_every_baseline_runs_before_the_first_break
    files = FILES.merge("test/b_test.exs" => "test", "lib/b.ex" => "mode=pass alone_fails\n")
    with_repo(files) do |root|
      breaks = [mode_break("fail"), mode_break("fail", file: "lib/b.ex", from: "mode=pass").with(tests: ["test/b_test.exs"])]

      assert_raises(BreakCheck::Refused) { schedule(breaks) }
      assert_empty BreakCheck::Ledger.new(root).entries
    end
  end

  def test_an_infrastructure_failure_is_rerun_once_then_inconclusive
    with_repo(FILES) do |root|
      outcomes = schedule([mode_break("infra_and_fail")])

      assert_equal [[:inconclusive, "infrastructure failed twice"]], outcomes.map { [_1.result, _1.reason] }
      assert_empty BreakCheck::Ledger.new(root).entries
    end
  end

  def test_a_caught_break_is_recorded_and_its_line_printed
    with_repo(FILES) do |root|
      out = StringIO.new
      schedule([mode_break("fail")], out:)

      assert_equal "caught  mode fail  ← test big (ATest)\n", out.string
      assert_equal ["mode fail"], BreakCheck::Ledger.new(root).entries.map { _1["name"] }
    end
  end

  def test_each_kind_of_outcome_prints_its_line
    with_repo(FILES.merge("lib/a.ex" => "mode=pass\nx = 1\n")) do
      out = StringIO.new
      schedule([brk(from: "x = 1", to: "x = 2"), mode_break("garbage", file: "lib/b.ex")], out:)

      assert_equal "NOT CAUGHT  a break\ninconclusive  mode garbage  (failed with no test named: something exploded )\n", out.string
    end
  end

  def test_an_infrastructure_failure_that_clears_on_the_rerun_is_caught
    with_repo(FILES) do
      assert_equal [:caught], schedule([mode_break("infra_once")]).map(&:result)
      assert_equal "2", File.read(".attempts")
    end
  end

  def test_a_test_set_shared_by_breaks_has_one_baseline
    with_repo(FILES.merge("lib/a.ex" => "mode=pass\nx = 1\ny = 1\n")) do
      schedule([brk(name: "x", from: "x = 1", to: "x = 2"), brk(name: "y", from: "y = 1", to: "y = 2")])

      assert_equal 3, File.read(".runs").lines.size
    end
  end

  def test_a_scheduler_refuses_more_than_one_worker
    error = assert_raises(ArgumentError) { BreakCheck::Scheduler.new(profile: FakeProfile.call, workers: [:a, :b], ledger: nil, out: nil) }

    assert_equal "a Scheduler drives one worker, got 2", error.message
  end

  private

  def schedule(breaks, out: StringIO.new)
    profile = FakeProfile.call
    root = Dir.pwd
    children = BreakCheck::Children.new(root)
    executor = BreakCheck::ColdExecutor.new(profile:, root:, children:).start
    worker = BreakCheck::TreeWorker.new(root:, executor:, workspace: BreakCheck::Workspace.new(root, out:))
    BreakCheck::Scheduler.new(profile:, workers: [worker], ledger: BreakCheck::Ledger.new(root), out:).call(breaks)
  ensure
    children&.stop_all
  end
end
