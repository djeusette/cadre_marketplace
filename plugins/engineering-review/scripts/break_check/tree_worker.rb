require_relative "worker"

module BreakCheck
  # The repository itself: a break swaps the file in place, through the
  # workspace's journal.
  class TreeWorker
    include Worker

    attr_reader :root, :executor

    def initialize(root:, executor:, workspace:)
      @root = root
      @executor = executor
      @workspace = workspace
    end

    def label = "tree"

    def prepare = @workspace.recover

    def swap(brk, &) = @workspace.swap(brk, &)

    def replace_executor(executor)
      @executor.stop
      @executor = executor
    end

    def run(tests, changed:) = @executor.run(tests, changed:)

    def hashes(paths) = BreakCheck.file_hashes(@root, paths)

    def close = @executor.stop
  end
end
