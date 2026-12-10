require_relative "test_helper"
require_relative "worker_contract"
require_relative "fake_profile"

class TreeWorkerTest < Minitest::Test
  include RepoHelper
  include WorkerContract

  # An executor that notes it was stopped and what it was asked to run.
  class NotedExecutor
    include BreakCheck::Executor

    attr_reader :runs, :stops

    def initialize
      @runs = []
      @stops = 0
    end

    def run(tests, changed:)
      @runs << [tests, changed]
      :a_run
    end

    def stop
      @stops += 1
      nil
    end
  end

  def test_the_label_is_tree
    with_repo(contract_files) { assert_equal "tree", make_worker.label }
  end

  def test_a_run_goes_through_the_executor
    with_repo(contract_files) do
      executor = NotedExecutor.new
      worker = make_worker(executor:)

      assert_equal :a_run, worker.run(["test/a_test.exs"], changed: ["lib/a.ex"])
      assert_equal [[["test/a_test.exs"], ["lib/a.ex"]]], executor.runs
    end
  end

  def test_replace_executor_stops_the_old_one_and_holds_the_new_one
    with_repo(contract_files) do
      old = NotedExecutor.new
      new = NotedExecutor.new
      worker = make_worker(executor: old)

      worker.replace_executor(new)
      worker.run(["test/a_test.exs"], changed: [])

      assert_equal 1, old.stops
      assert_equal 0, new.stops
      assert_empty old.runs
      assert_equal 1, new.runs.size
      assert_same new, worker.executor
    end
  end

  def test_close_stops_the_executor
    with_repo(contract_files) do
      executor = NotedExecutor.new

      assert_nil make_worker(executor:).close
      assert_equal 1, executor.stops
    end
  end

  def test_a_file_that_is_not_there_hashes_to_nil
    with_repo(contract_files) { assert_equal({"lib/none.ex" => nil}, make_worker.hashes(["lib/none.ex"])) }
  end

  private

  def make_worker(executor: nil)
    root = Dir.pwd
    executor ||= BreakCheck::ColdExecutor.new(profile: FakeProfile.call, root:, children: BreakCheck::Children.new(root))
    BreakCheck::TreeWorker.new(root:, executor:, workspace: BreakCheck::Workspace.new(root, out: StringIO.new))
  end
end
