require "fileutils"

module BreakCheck
  # The process groups the runner started and has not reaped yet, one pid
  # per line in .breaks/child, so a run killed outright leaves them named.
  class Children
    GRACE = 0.5

    def initialize(root)
      @file = File.join(root, ".breaks", "child")
      @pids = []
    end

    def pids = @pids.dup

    def add(pid)
      @pids << pid
      save
    end

    def remove(pid)
      @pids.delete(pid)
      save
    end

    # Stops and reaps the group `pid` leads.
    def stop(pid)
      halt([pid])
      remove(pid)
    end

    # KILLs the group `pid` leads now, with no grace, and reaps it: the
    # leader's status, or nil when it was reaped already.
    def kill(pid)
      signal_group("KILL", pid)
      status = reap(pid)
      remove(pid)
      status
    end

    # Stops and reaps every tracked group.
    def stop_all
      return if @pids.empty?

      halt(@pids)
      @pids.clear
      save
    end

    private

    # TERM first so each group can clean up, KILL after a grace period, then
    # a wait: a group is gone only once its leader is reaped.
    def halt(pids)
      pids.each { signal_group("TERM", _1) }
      sleep GRACE
      pids.each { signal_group("KILL", _1) }
      pids.each { reap(_1) }
    end

    # macOS answers EPERM, not ESRCH, once only the group's zombie leader is left.
    def signal_group(signal, pid)
      Process.kill("-#{signal}", pid)
    rescue Errno::ESRCH, Errno::EPERM
      nil
    end

    def reap(pid)
      Process.wait2(pid).last
    rescue Errno::ECHILD
      nil
    end

    def save
      if @pids.empty?
        FileUtils.rm_f(@file)
      else
        FileUtils.mkdir_p(File.dirname(@file))
        # Written whole or not at all: a cut pid would name another group.
        File.write("#{@file}.tmp", @pids.map { "#{_1}\n" }.join)
        File.rename("#{@file}.tmp", @file)
      end
      nil
    end
  end
end
