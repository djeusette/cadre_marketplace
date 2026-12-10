require "json"
require "securerandom"
require_relative "classification"
require_relative "executor"

module BreakCheck
  # Runs tests on the profile's warm test server, over the protocol in
  # contract.md: one server process group, started once, taking one JSON
  # request per run on its stdin and answering with a done line naming the
  # request's id. A timeout or an interrupt stops the group.
  class ServerExecutor
    include Executor

    READY = "@@break-check ready"
    DONE = /\A@@break-check done (\h+) (0|1|cold)\r?\z/
    STATUSES = {"0" => :passed, "1" => :failed, "cold" => :cold}.freeze

    # How long a server may take to end once its stdin is closed.
    STOP_GRACE = 5

    def initialize(profile:, root:, children:)
      @profile = profile
      @root = root
      @children = children
    end

    def server? = true

    def alive? = !@pid.nil?

    def start
      guarded do
        spawn_server
        await_ready
        self
      end
    end

    # The timeout runs from before the request is written.
    def run(tests, changed:)
      guarded do
        id = SecureRandom.hex(8)
        deadline = clock + @profile.timeout
        send_request("#{JSON.generate({"id" => id, "tests" => tests, "changed" => changed})}\n", deadline)
        answer(id, deadline)
      rescue Errno::EPIPE, IOError
        died("")
      end
    end

    # Closes the server's stdin, its signal to end; its group is killed once
    # its output ends, or STOP_GRACE seconds later. The wait is on the output,
    # not the leader: a wait that reaps the leader frees its pid, and the group
    # KILL after it could reach a process that reused it.
    def stop
      guarded do
        if @pid
          @stdin.close
          @reader.join(STOP_GRACE)
          @children.kill(@pid)
        end
        release
      end
      nil
    end

    private

    # Runs the block; on any exception, an interrupt included, stops the
    # group before it leaves, so no caller's ensure runs with it alive. A
    # group already reaped is left alone: its pid may be another process's.
    def guarded
      yield
    rescue Exception
      @children.stop(@pid) if unreaped?
      release
      raise
    end

    # Spawned and not yet reaped: Children forgets a pid only once its group
    # is reaped, and a pid not tracked yet was never reaped.
    def unreaped? = @pid && (!@tracked || @children.pids.include?(@pid))

    # The server's stdout and stderr go to one pipe a thread drains line by
    # line, so a server printing more than a pipe holds never blocks, and a
    # wait for a line can time out. The queue closes at the output's end.
    def spawn_server
      env, program, *args = @profile.server.command.call
      server_stdin, @stdin = IO.pipe
      @output, server_output = IO.pipe(Encoding::UTF_8)
      @tracked = false
      # [program, program]: a command of one string never runs through the shell.
      @pid = Process.spawn(env, [program, program], *args, in: server_stdin, out: server_output, err: server_output, pgroup: true, chdir: @root)
      @children.add(@pid)
      @tracked = true
      @lines = Queue.new
      @reader = Thread.new do
        @output.each_line { @lines << _1.scrub }
        @lines.close
      end
    ensure
      server_stdin&.close
      server_output&.close
    end

    # A refusal or an infrastructure failure is read line by line, so a
    # server that prints one and waits is caught at once.
    def await_ready
      deadline = clock + @profile.server.start_timeout
      output = +""
      while (line = next_line(deadline))
        return if line.chomp == READY

        output << line
        raise Refused, Classification.tail(output) if @profile.refusal&.match?(line)
        raise NotStarted, "infrastructure" if @profile.infrastructure&.match?(line)
      end
      raise NotStarted, "not ready after #{@profile.server.start_timeout}s" unless @lines.closed?

      # The output ended: the server exited, or closed it and is killed now.
      status = @children.kill(@pid)
      release
      raise NotStarted, "exited with #{exit_reason(status)}"
    end

    # Writes without blocking past the deadline, so a server that stops or
    # slows reading its stdin can't hold a request: at the deadline it gives
    # up, and the answer it waits for times out.
    def send_request(request, deadline)
      until request.empty? || clock >= deadline
        written = @stdin.write_nonblock(request, exception: false)
        if written == :wait_writable
          return unless IO.select(nil, [@stdin], nil, [deadline - clock, 0].max)
        else
          request = request.byteslice(written..)
        end
      end
    end

    # Collects the request's output up to its own done line, until the
    # deadline: a line still queued then, the done line included, is late.
    def answer(id, deadline)
      output = +""
      while clock < deadline && (line = next_line(deadline))
        done = DONE.match(line.delete_suffix("\n"))
        return TestRun.new(output:, status: STATUSES.fetch(done[2])) if done && done[1] == id

        output << line
      end
      @lines.closed? ? died(output) : timed_out(output)
    end

    def timed_out(output)
      @children.stop(@pid)
      finish(output, :timed_out)
    end

    def died(output)
      @children.kill(@pid) if @pid
      finish(output, :died)
    end

    # The run, with what the server printed that was not read yet: a crash
    # message, say. Only what is queued now is taken, so output that never
    # ends (a process outside the group still writing) can't hold the run.
    def finish(output, status)
      @reader.join(STOP_GRACE)
      output += Array.new(@lines.size) { @lines.pop }.join
      release
      TestRun.new(output:, status:)
    end

    def release
      @pid = nil
      @stdin&.close
      @reader&.kill
      @output&.close
    end

    # The next line of output, or nil at its end or at the deadline.
    def next_line(deadline) = @lines.pop(timeout: deadline - clock)

    def exit_reason(status) = status.exitstatus || "signal #{status.termsig}"

    def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end
end
