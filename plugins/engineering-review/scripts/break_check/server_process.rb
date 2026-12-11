module BreakCheck
  # The clock server deadlines are read on.
  def self.clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # A test server's process, in its own process group, from the root of the
  # tree it serves, and tracked in Children from its spawn until it is
  # reaped. Its stdout and stderr go to one pipe a thread drains line by
  # line, so a server printing more than a pipe holds never blocks, and a
  # wait for a line can time out. The line queue closes at the output's end.
  class ServerProcess
    attr_reader :pid, :stdin

    # Not spawned yet: a caller holds it before any process exists, so it can
    # stop the server whatever cuts a spawn short.
    def initialize(root:, children:)
      @root = root
      @children = children
    end

    # Spawns `command`, `[env, program, *args]`, and returns self. An
    # exception before it returns, an interrupt included, stops the server.
    # The server is tracked before anything else that can be interrupted.
    # Its pipe ends are closed here, not in an ensure: an exception raised in
    # an ensure skips the rescue.
    def spawn(command)
      env, program, *args = command
      server_stdin, @stdin = IO.pipe
      @output, server_output = IO.pipe(Encoding::UTF_8)
      # [program, program]: a command of one string never runs through the shell.
      @pid = Process.spawn(env, [program, program], *args, in: server_stdin, out: server_output, err: server_output, pgroup: true, chdir: @root)
      @children.add(@pid)
      server_stdin.close
      server_output.close
      @lines = Queue.new
      @reader = Thread.new do
        @output.each_line { @lines << _1.scrub }
        @lines.close
      end
      self
    rescue Exception
      server_stdin&.close
      server_output&.close
      @children.stop(@pid) if @pid
      release
      raise
    end

    def alive? = !@pid.nil?

    # Children forget a pid only once its group is reaped: a group they hold
    # may still be signalled, never one they let go.
    def unreaped? = @children.pids.include?(@pid)

    # The next line of output, or nil at its end or at the deadline.
    def next_line(deadline) = @lines.pop(timeout: deadline - BreakCheck.clock)

    def ended? = @lines.closed?

    # Waits up to `seconds` for the output's end.
    def wait_for_end(seconds) = @reader.join(seconds)

    # The output queued and not read yet. Only what is queued now: output
    # that never ends can't hold the caller.
    def queued = Array.new(@lines.size) { @lines.pop }.join

    # KILLs and reaps the group: the leader's status, or nil.
    def kill = @children.kill(@pid)

    # TERMs, then KILLs, and reaps the group.
    def stop = @children.stop(@pid)

    # Forgets the pid and closes the pipes. A group not reaped first stays
    # in Children, for their backstop.
    def release
      @pid = nil
      @stdin&.close
      @reader&.kill
      @output&.close
    end
  end
end
