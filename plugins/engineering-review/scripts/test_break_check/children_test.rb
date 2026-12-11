require_relative "test_helper"
require_relative "../break_check"
require "rbconfig"

class ChildrenTest < Minitest::Test
  include RepoHelper

  def test_stop_all_with_nothing_tracked_stops_nothing
    with_repo do |root|
      assert_nil BreakCheck::Children.new(root).stop_all
      refute File.exist?(".breaks/child")
    end
  end

  def test_add_and_remove_keep_one_pid_per_line
    with_repo do |root|
      children = BreakCheck::Children.new(root)

      children.add(11)
      children.add(22)
      assert_equal "11\n22\n", File.read(".breaks/child")
      assert_equal [11, 22], children.pids

      children.remove(11)
      assert_equal "22\n", File.read(".breaks/child")

      children.remove(22)
      assert_empty children.pids
      refute File.exist?(".breaks/child")
    end
  end

  def test_stop_all_kills_and_reaps_each_tracked_group
    with_repo do |root|
      children = BreakCheck::Children.new(root)
      groups = 2.times.map { Process.spawn("sleep", "30", pgroup: true) }
      groups.each { children.add(_1) }

      children.stop_all

      groups.each { assert group_gone?(_1), "group #{_1} is still there" }
      assert_empty children.pids
      refute File.exist?(".breaks/child")
    ensure
      groups&.each { kill_group(_1) }
    end
  end

  def test_stop_all_sends_term_first_so_a_group_can_clean_up
    with_repo do |root|
      children = BreakCheck::Children.new(root)
      group = spawn_ruby('trap("TERM") { File.write("termed", ""); exit }')
      children.add(group)

      children.stop_all

      assert File.exist?("termed"), "the group never got TERM"
    ensure
      kill_group(group) if group
    end
  end

  def test_stop_all_kills_a_group_that_ignores_term
    with_repo do |root|
      children = BreakCheck::Children.new(root)
      group = spawn_ruby('trap("TERM", "IGNORE")')
      children.add(group)

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      children.stop_all
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_operator elapsed, :<, 10, "stop_all waited for the group to end by itself"
      assert group_gone?(group), "the group that ignores TERM is still there"
    ensure
      kill_group(group) if group
    end
  end

  def test_kill_stops_the_group_at_once_and_answers_the_leaders_status
    with_repo do |root|
      children = BreakCheck::Children.new(root)
      group = spawn_ruby('trap("TERM", "IGNORE")')
      children.add(group)

      status = children.kill(group)

      assert_equal Signal.list["KILL"], status.termsig
      assert group_gone?(group), "the killed group is still there"
      assert_empty children.pids
    ensure
      kill_group(group) if group
    end
  end

  # A pid that leads no group (ESRCH) and is not this process's child
  # (ECHILD), the way a pid already reaped answers. It is alive and the
  # test's own, so no reused pid is ever signalled.
  def test_stop_all_passes_over_a_pid_it_cannot_signal_or_reap
    with_repo do |root|
      children = BreakCheck::Children.new(root)
      leader = spawn_ruby(%q(File.write("grandchild", spawn("sleep", "30").to_s)))
      grandchild = File.read("grandchild").to_i
      children.add(grandchild)

      assert_nil children.stop_all
      assert_empty children.pids
    ensure
      kill_group(leader) if leader
    end
  end

  private

  # A Ruby process leading its own group: runs `setup`, says it is ready,
  # then sleeps.
  def spawn_ruby(setup)
    group = Process.spawn(RbConfig.ruby, "-e", "#{setup}; File.write(\"ready\", \"\"); sleep 30", pgroup: true)
    wait_for { File.exist?("ready") }
    group
  end

  def kill_group(group)
    Process.kill("-KILL", group)
    Process.wait(group)
  rescue Errno::ESRCH, Errno::EPERM, Errno::ECHILD
    nil
  end
end
