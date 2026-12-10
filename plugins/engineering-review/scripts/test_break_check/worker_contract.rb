require_relative "test_helper"
require "digest"
require_relative "../break_check"

# What every worker must do, run against each one. The including class
# defines `make_worker`, a worker over the current repo, whose files are
# `lib/a.ex` holding "mode=pass\n" and `test/a_test.exs`.
module WorkerContract
  def test_contract_swap_puts_the_break_in_and_takes_it_out
    with_repo(contract_files) do
      worker = make_worker
      inside = nil
      worker.swap(mode_break("fail")) { inside = File.read(File.join(worker.root, "lib/a.ex")) }

      assert_equal "mode=fail\n", inside
      assert_equal "mode=pass\n", File.read(File.join(worker.root, "lib/a.ex"))
    end
  end

  def test_contract_a_swap_that_raises_restores
    with_repo(contract_files) do
      worker = make_worker

      assert_raises(RuntimeError) { worker.swap(mode_break("fail")) { raise "boom" } }

      assert_equal "mode=pass\n", File.read(File.join(worker.root, "lib/a.ex"))
      assert_empty Dir[File.join(worker.root, ".breaks/journal/*.json")]
    end
  end

  def test_contract_a_killed_runs_break_is_undone_by_prepare
    with_repo(contract_files) do
      worker = make_worker
      write(File.join(worker.root, ".breaks/journal/1.json"),
        JSON.generate(path: "lib/a.ex", content: "mode=pass\n", broken: Digest::SHA256.hexdigest("mode=garbage\n")))
      File.write(File.join(worker.root, "lib/a.ex"), "mode=garbage\n")

      assert_equal ["lib/a.ex"], worker.prepare
      assert_equal "mode=pass\n", File.read(File.join(worker.root, "lib/a.ex"))
    end
  end

  def test_contract_hashes_are_the_files_this_worker_holds
    with_repo(contract_files) do
      worker = make_worker

      assert_equal({"lib/a.ex" => Digest::SHA256.file(File.join(worker.root, "lib/a.ex")).hexdigest},
        worker.hashes(["lib/a.ex"]))
    end
  end

  private

  def contract_files = {"lib/a.ex" => "mode=pass\n", "test/a_test.exs" => "test"}
end
