require "json"
require "securerandom"
require_relative "classification"
require_relative "executor"
require_relative "server_process"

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
      # Never nil: an unspawned server is not alive and holds nothing.
      @server = ServerProcess.new(root:, children:)
    end

    def server? = true

    def alive? = @server.alive?

    def start
      guarded do
        @server = ServerProcess.new(root: @root, children: @children)
        @server.spawn(@profile.server.command.call)
        await_ready
        self
      end
    end

    # The timeout runs from before the request is written.
    def run(tests, changed:)
      guarded do
        id = SecureRandom.hex(8)
        deadline = BreakCheck.clock + @profile.timeout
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
        if alive?
          @server.stdin.close
          @server.wait_for_end(STOP_GRACE)
          @server.kill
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
      @server.stop if @server.unreaped?
      release
      raise
    end

    # A refusal or an infrastructure failure is read line by line, so a
    # server that prints one and waits is caught at once.
    def await_ready
      deadline = BreakCheck.clock + @profile.server.start_timeout
      output = +""
      while (line = @server.next_line(deadline))
        return if line.chomp == READY

        output << line
        raise Refused, Classification.tail(output) if @profile.refusal&.match?(line)
        raise NotStarted, "infrastructure" if @profile.infrastructure&.match?(line)
      end
      raise NotStarted, "not ready after #{@profile.server.start_timeout}s" unless @server.ended?

      # The output ended: the server exited, or closed it and is killed now.
      status = @server.kill
      release
      raise NotStarted, "exited with #{exit_reason(status)}"
    end

    # Writes without blocking past the deadline, so a server that stops or
    # slows reading its stdin can't hold a request: at the deadline it gives
    # up, and the answer it waits for times out.
    def send_request(request, deadline)
      stdin = @server.stdin
      until request.empty? || BreakCheck.clock >= deadline
        written = stdin.write_nonblock(request, exception: false)
        if written == :wait_writable
          return unless IO.select(nil, [stdin], nil, [deadline - BreakCheck.clock, 0].max)
        else
          request = request.byteslice(written..)
        end
      end
    end

    # Collects the request's output up to its own done line, until the
    # deadline: a line still queued then, the done line included, is late.
    def answer(id, deadline)
      output = +""
      while BreakCheck.clock < deadline && (line = @server.next_line(deadline))
        done = DONE.match(line.delete_suffix("\n"))
        return TestRun.new(output:, status: STATUSES.fetch(done[2])) if done && done[1] == id

        output << line
      end
      @server.ended? ? died(output) : timed_out(output)
    end

    def timed_out(output)
      @server.stop
      finish(output, :timed_out)
    end

    def died(output)
      @server.kill if alive?
      finish(output, :died)
    end

    # The run, with what the server printed that was not read yet: a crash
    # message, say.
    def finish(output, status)
      @server.wait_for_end(STOP_GRACE)
      output += @server.queued
      release
      TestRun.new(output:, status:)
    end

    def release = @server.release

    def exit_reason(status) = status.exitstatus || "signal #{status.termsig}"
  end
end
