require_relative "executor"

module BreakCheck
  # Runs the profile's command, a fresh process group per run, so a timeout
  # or an interrupt stops the run and everything it started. It never
  # answers :cold or :died.
  class ColdExecutor
    include Executor

    def initialize(profile:, root:, children:)
      @profile = profile
      @root = root
      @children = children
    end

    def start = self

    # `changed` is ignored: every run starts from nothing.
    def run(tests, changed:)
      env, program, *args = @profile.command.call(tests)
      reader, writer = IO.pipe(Encoding::UTF_8)
      # [program, program]: a command of one string never runs through the shell.
      pid = Process.spawn(env, [program, program], *args, out: writer, err: writer, pgroup: true, chdir: @root)
      @children.add(pid)
      writer.close
      # Read while the run goes, or a run that prints more than a pipe holds
      # never ends.
      output = Thread.new { reader.read.scrub }
      status = finish(pid, output)
      reaped = true
      TestRun.new(output: output.value, status:)
    rescue Exception
      # An interrupt stops the group here, tracked yet or not, before any
      # caller's ensure (a swap's restore) runs.
      @children.stop(pid) if pid && !reaped
      raise
    ensure
      writer&.close
      output&.kill
      reader&.close
    end

    def alive? = true

    def stop = nil

    private

    # Waits for the output's end; past the timeout, stops the group.
    def finish(pid, output)
      unless output.join(@profile.timeout)
        @children.stop(pid)
        return :timed_out
      end

      _, status = Process.wait2(pid)
      @children.remove(pid)
      status.success? ? :passed : :failed
    end
  end
end
