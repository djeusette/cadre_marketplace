require "fileutils"
require "open3"
require_relative "scheduler"

module BreakCheck
  # A partition names a test database every worktree of a repository shares,
  # so its claim lives under the git common dir. A folder in no repository
  # keeps its claims under its own .breaks.
  module PartitionClaims
    # Holds each partition's flock for the block, or raises Refused naming
    # the first one another break check holds. The OS drops a flock when its
    # process dies: a killed run never keeps a partition.
    def self.claim(root, partitions, &block)
      return yield if partitions.empty?

      dir = directory(root)
      FileUtils.mkdir_p(dir)
      hold(dir, partitions.uniq, &block)
    end

    def self.hold(dir, partitions, &block)
      first, *rest = partitions
      path = File.join(dir, "#{first}.lock")
      File.open(path, File::RDWR | File::CREAT) do |file|
        raise Refused, "partition #{first} is held by another break check (#{path})" unless file.flock(File::LOCK_EX | File::LOCK_NB)

        rest.empty? ? yield : hold(dir, rest, &block)
      end
    end

    def self.directory(root)
      common = git_common_dir(root)
      common ? File.join(common, "break-check", "partitions") : File.join(root, ".breaks", "partitions")
    end

    # git answers `.git` in a repository's own root, so the answer is made
    # absolute against root.
    def self.git_common_dir(root)
      answer, status = Open3.capture2("git", "-C", root, "rev-parse", "--git-common-dir", err: File::NULL)
      File.expand_path(answer.chomp, root) if status.success?
    rescue SystemCallError
      nil
    end
  end
end
