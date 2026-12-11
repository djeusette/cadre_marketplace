require_relative "test_helper"
require_relative "../break_check"

class PartitionClaimsTest < Minitest::Test
  include RepoHelper

  HOLD = 'require "fileutils"; FileUtils.mkdir_p(File.dirname(ARGV[0])); ' \
    'f = File.open(ARGV[0], File::RDWR | File::CREAT); f.flock(File::LOCK_EX); puts "held"; $stdout.flush; sleep'.freeze
  TRY = 'exit(File.open(ARGV[0], File::RDWR | File::CREAT).flock(File::LOCK_EX | File::LOCK_NB) ? 1 : 0)'.freeze

  def test_a_free_partition_is_claimed_for_the_block
    with_repo do |root|
      lock = File.join(root, ".breaks", "partitions", "3.lock")

      BreakCheck::PartitionClaims.claim(root, [3]) do
        assert system("ruby", "-e", TRY, lock), "a child took the claimed partition"
      end

      refute system("ruby", "-e", TRY, lock), "the claim outlived the block"
    end
  end

  def test_every_partition_is_held_for_the_block
    with_repo do |root|
      BreakCheck::PartitionClaims.claim(root, [3, 4]) do
        [3, 4].each { |n| assert system("ruby", "-e", TRY, File.join(root, ".breaks", "partitions", "#{n}.lock")) }
      end
    end
  end

  def test_a_held_partition_refuses_naming_it
    with_repo do |root|
      lock = File.join(root, ".breaks", "partitions", "7.lock")
      held_by_child(lock) do
        error = assert_raises(BreakCheck::Refused) { BreakCheck::PartitionClaims.claim(root, [7]) { flunk "ran" } }

        assert_equal "partition 7 is held by another break check (#{lock})", error.message
      end
    end
  end

  def test_a_refused_claim_releases_the_partitions_taken_before_it
    with_repo do |root|
      held_by_child(File.join(root, ".breaks", "partitions", "8.lock")) do
        assert_raises(BreakCheck::Refused) { BreakCheck::PartitionClaims.claim(root, [2, 8]) { flunk "ran" } }

        refute system("ruby", "-e", TRY, File.join(root, ".breaks", "partitions", "2.lock"))
      end
    end
  end

  def test_a_partition_named_twice_is_claimed_once
    with_repo do |root|
      assert_equal :ran, BreakCheck::PartitionClaims.claim(root, [3, 3]) { :ran }
    end
  end

  def test_a_claim_is_released_when_the_block_raises
    with_repo do |root|
      assert_raises(RuntimeError) { BreakCheck::PartitionClaims.claim(root, [3]) { raise "boom" } }

      refute system("ruby", "-e", TRY, File.join(root, ".breaks", "partitions", "3.lock"))
    end
  end

  def test_no_partition_claims_nothing
    with_repo do |root|
      assert_equal :ran, BreakCheck::PartitionClaims.claim(root, []) { :ran }
      refute File.exist?(File.join(root, ".breaks", "partitions"))
    end
  end

  def test_two_worktrees_of_one_repo_share_the_claim
    with_git_repo("a" => "1") do |root|
      other = "#{root}-other"
      git("worktree", "add", "-q", other)
      begin
        common = File.join(File.realpath(root), ".git", "break-check", "partitions")
        held_by_child(File.join(common, "1.lock")) do
          error = assert_raises(BreakCheck::Refused) { BreakCheck::PartitionClaims.claim(other, [1]) { flunk "ran" } }

          assert_equal "partition 1 is held by another break check (#{File.join(common, "1.lock")})", error.message
        end
      ensure
        FileUtils.rm_rf(other)
      end
    end
  end

  def test_a_repo_claims_under_its_git_dir_not_under_breaks
    with_git_repo("a" => "1") do |root|
      BreakCheck::PartitionClaims.claim(root, [1]) {}

      assert File.exist?(File.join(root, ".git", "break-check", "partitions", "1.lock"))
      refute File.exist?(File.join(root, ".breaks"))
    end
  end

  def test_a_relative_git_answer_is_made_absolute_against_root
    with_git_repo("a" => "1") do |root|
      Dir.mktmpdir("elsewhere") do |elsewhere|
        Dir.chdir(elsewhere) { BreakCheck::PartitionClaims.claim(root, [1]) {} }

        assert File.exist?(File.join(root, ".git", "break-check", "partitions", "1.lock"))
        assert_empty Dir.children(elsewhere)
      end
    end
  end

  def test_a_folder_outside_git_claims_under_breaks
    with_repo do |root|
      BreakCheck::PartitionClaims.claim(root, [1]) {}

      assert File.exist?(File.join(root, ".breaks", "partitions", "1.lock"))
    end
  end

  def test_a_machine_without_git_claims_under_breaks
    with_repo do |root|
      Dir.mktmpdir("nogit") do |empty|
        path = ENV.fetch("PATH")
        ENV["PATH"] = empty
        begin
          BreakCheck::PartitionClaims.claim(root, [1]) {}
        ensure
          ENV["PATH"] = path
        end
      end

      assert File.exist?(File.join(root, ".breaks", "partitions", "1.lock"))
    end
  end

  private

  # A child process that holds the flock on `lock` until the block ends.
  def held_by_child(lock)
    IO.popen(["ruby", "-e", HOLD, lock]) do |child|
      assert_equal "held\n", child.gets
      yield
    ensure
      Process.kill("KILL", child.pid)
    end
  end
end
