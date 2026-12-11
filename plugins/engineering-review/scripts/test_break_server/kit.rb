#!/usr/bin/env ruby
# The protocol test kit: checks that a break-check server speaks the
# protocol in ../../skills/break-check/contract.md faithfully, on a fixture
# tree of the server's own language. Its expected verdicts come from cold
# runs of the fixture's breaks, never written by hand.
#
#   ruby kit.rb --root DIR --profile NAME [--partition N]
#
# DIR/kit.json names the fixture's files, relative to DIR:
#   {"breaks": "<breaks file>", "spoof_test": "<a test printing '@@break-check done 00000000 0'>",
#    "slow_test": "<a test taking at least 3 s>", "cold_change": "<optional: a file the server must answer cold for>"}
#
# The fixture's tests never print `@@break-check ready`: the kit counts every
# ready line the server prints.
#
# Prints `ok <check>` or `FAIL <check>: <why>` per check; exits 0 only when
# every check passes, 2 when it could not run.
require "json"
require "optparse"
require "securerandom"
require_relative "../break_check/children"
require_relative "../break_check/classification"
require_relative "../break_check/cold_executor"
require_relative "../break_check/partition_claims"
require_relative "../break_check/profile"
require_relative "../break_check/server_executor"
require_relative "../break_check/server_process"
require_relative "../break_check/tree_worker"
require_relative "../break_check/workspace"

module BreakServerKit
  KIT = "kit.json"
  REQUIRED = %w[breaks spoof_test slow_test].freeze

  # How long a server may take to end once its stdin is closed.
  GRACE = BreakCheck::ServerExecutor::STOP_GRACE

  # Returns the exit code.
  def self.run(argv, out: $stdout)
    options = parse(argv)
    Kit.new(**options, out:).call ? 0 : 1
  rescue BreakCheck::Error, OptionParser::ParseError => error
    out.puts error.message
    2
  end

  def self.parse(argv)
    options = {}
    OptionParser.new("Usage: ruby kit.rb --root DIR --profile NAME [--partition N]") do |parser|
      parser.on("--root DIR") { options[:root] = _1 }
      parser.on("--profile NAME") { options[:profile] = _1 }
      parser.on("--partition N", Integer) { options[:partition] = _1 }
    end.parse(argv)
    raise BreakCheck::Usage, "--root DIR is required" unless options[:root]

    options
  end

  def self.read_kit(root)
    kit = JSON.parse(BreakCheck.read(File.join(root, KIT)))
    missing = REQUIRED - kit.keys
    raise BreakCheck::Usage, "#{KIT}: missing #{missing.join(", ")}" if missing.any?

    kit
  rescue SystemCallError, JSON::ParserError => error
    raise BreakCheck::Usage, "cannot read #{KIT}: #{error.message.lines.first.strip}"
  end

  # The checks, in order, on one server profile. It takes the workspace lock
  # and the partition claim as the runner does, and leaves no process behind
  # on any way out.
  class Kit
    def initialize(root:, profile:, out:, partition: nil)
      @root = root
      @out = out
      @profile = BreakCheck::Profiles.load(root, name: profile, partition:)
      raise BreakCheck::Usage, "profile #{@profile.name} has no server" unless @profile.server

      kit = BreakServerKit.read_kit(root)
      @breaks = BreakCheck::Breaks.load(File.join(root, kit["breaks"]))
      @spoof_test, @slow_test, @cold_change = kit.values_at("spoof_test", "slow_test", "cold_change")
      @children = BreakCheck::Children.new(root)
      @workspace = BreakCheck::Workspace.new(root, out:)
      @failed = false
    end

    # True when every check passed. Ruby's own INT and TERM handlers raise,
    # so an interrupt runs the ensure on the way out too.
    def call
      @workspace.lock_and_recover do
        problems = BreakCheck::Breaks.problems(@breaks, root: @root)
        raise BreakCheck::Refused, problems.join("\n") if problems.any?

        BreakCheck::PartitionClaims.claim(@root, [@profile.partition].compact) { checks }
      ensure
        @worker&.close
        @children.stop_all
      end
      !@failed
    end

    private

    def checks
      @worker = BreakCheck::TreeWorker.new(root: @root, executor: cold_executor, workspace: @workspace)
      expected = cold_verdicts
      eof_between = protocol_checks
      server_checks(expected)
      cold_change if @cold_change
      # One server of the tree at a time, as in the runner: one holding a
      # partition's database may refuse a second.
      @worker.executor.stop
      report("stops on EOF", eof_between + eof_mid_request)
    end

    # Check 1: each break's verdict and failing names, run cold, on tests
    # green before their breaks.
    def cold_verdicts
      red = @breaks.map(&:tests).uniq.reject { cold_run(_1, changed: []).passed? }
      verdicts = @breaks.to_h { |brk| [brk, verdict(brk, @worker.swap(brk) { cold_run(brk.tests, changed: [brk.file]) })] }
      unsure = verdicts.values.select { _1.result == :inconclusive }
      report("cold verdicts", red.map { "#{_1.join(", ")} not green before their breaks" } + unsure.map { "#{_1.brk.name} #{describe(_1)}" })
      verdicts
    end

    # Every expected verdict comes from these runs: a command that can't
    # run leaves the kit unable to.
    def cold_run(tests, changed:)
      @worker.run(tests, changed:)
    rescue SystemCallError => error
      raise BreakCheck::Refused, "cannot run the tests: #{error.message}"
    end

    # Checks 2 and 3 on one raw server: ready once, before any done line, and
    # the spoof test's requests ending with their own ids. It runs twice: a
    # ready line printed after a request's done line comes before the next
    # done line. Its stdin is closed after them: the problems of stopping on
    # EOF between requests.
    def protocol_checks
      raw = RawServer.new(@profile.server, @root, @children)
      raw.await_ready
      first = raw.request([@spoof_test], timeout: @profile.timeout)
      own = raw.request([@spoof_test], timeout: @profile.timeout)
      gone = raw.close_and_wait
      kinds = raw.protocol_lines
      report("ready once", (kinds.rindex(:ready) == 0) ? [] : ["its ready and done lines came as: #{kinds.join(", ")}"])
      report("own id", [*first, *own].uniq)
      gone ? [] : ["between requests, its group was still there #{GRACE} s after EOF"]
    rescue BreakCheck::NotStarted => error
      ["ready once", "own id"].each { report(_1, [not_started(error)]) }
      ["between requests, #{not_started(error)}"]
    ensure
      raw&.stop
    end

    # Checks 4 and 5: the breaks through a fresh ServerExecutor in the file's
    # order and in reverse, each followed by a green request.
    def server_checks(expected)
      passes = {"file order" => @breaks, "reverse order" => @breaks.reverse}.transform_values { server_pass(_1, expected) }
      passes.each { |order, pass| report("same verdicts, #{order}", pass[:mismatches]) }
      report("back to start", passes.values.flat_map { _1[:leaks] }.uniq)
    end

    def server_pass(breaks, expected)
      start_server
      breaks.each_with_object({mismatches: [], leaks: []}) do |brk, pass|
        got = broken_verdict(brk)
        pass[:mismatches] << "#{brk.name}: cold #{describe(expected[brk])}, server #{describe(got)}" unless same?(got, expected[brk])
        pass[:leaks] << "not green after #{brk.name}" unless @worker.run(brk.tests, changed: []).passed?
      end
    rescue BreakCheck::NotStarted => error
      {mismatches: [not_started(error)], leaks: [not_started(error)]}
    end

    # Check 6: a request naming the cold change is answered cold. It names
    # the slow test, not the spoof test, which a server failing own id never
    # answers.
    def cold_change
      start_server
      run = @worker.run([@slow_test], changed: [@cold_change])
      report("cold change", (run.status == :cold) ? [] : ["answered #{run.status}, not cold"])
    rescue BreakCheck::NotStarted => error
      report("cold change", [not_started(error)])
    end

    # Check 7, mid-request: stdin closed 0.5 s into the slow test's request.
    def eof_mid_request
      raw = RawServer.new(@profile.server, @root, @children)
      raw.await_ready
      raw.send_request([@slow_test])
      sleep 0.5
      raw.close_and_wait ? [] : ["mid-request, its group was still there #{GRACE} s after EOF"]
    rescue BreakCheck::NotStarted => error
      ["mid-request, #{not_started(error)}"]
    ensure
      raw&.stop
    end

    def broken_verdict(brk) = verdict(brk, @worker.swap(brk) { @worker.run(brk.tests, changed: [brk.file]) })

    # A rerun is no verdict: the kit reads it as inconclusive.
    def verdict(brk, run)
      outcome = BreakCheck::Classification.call(@profile, brk, run)
      return outcome unless outcome == :infrastructure

      BreakCheck::Outcome.new(brk:, result: :inconclusive, tests_failed: [], reason: "infrastructure")
    end

    def same?(one, other) = [one.result, one.tests_failed.sort] == [other.result, other.tests_failed.sort]

    def describe(outcome)
      return "#{outcome.label} (#{outcome.reason})" if outcome.reason
      return outcome.label if outcome.tests_failed.empty?

      "#{outcome.label} ← #{outcome.tests_failed.join(", ")}"
    end

    # The worker's server stops before the new one starts. A command that
    # can't run is a server that didn't start, as the runner reads it.
    def start_server
      @worker.replace_executor(BreakCheck::ServerExecutor.new(profile: @profile, root: @root, children: @children))
      @worker.executor.start
    rescue SystemCallError => error
      raise BreakCheck::NotStarted, error.message
    end

    def cold_executor = BreakCheck::ColdExecutor.new(profile: @profile, root: @root, children: @children).start

    def not_started(error) = "server didn't start (#{error.message})"

    def report(check, problems)
      if problems.empty?
        @out.puts "ok #{check}"
      else
        @failed = true
        @out.puts "FAIL #{check}: #{problems.join("; ")}"
      end
    end
  end

  # A server process read line by line, without the ServerExecutor between:
  # every line it prints is kept, and its stdin can close at any moment.
  class RawServer
    READY = BreakCheck::ServerExecutor::READY
    DONE = BreakCheck::ServerExecutor::DONE

    # Spawns the server. A command that can't run is a server that didn't
    # start, as the runner reads it.
    def initialize(settings, root, children)
      @settings = settings
      @seen = []
      @server = BreakCheck::ServerProcess.new(root:, children:).spawn(settings.command.call)
    rescue SystemCallError => error
      raise BreakCheck::NotStarted, error.message
    end

    def await_ready
      deadline = BreakCheck.clock + @settings.start_timeout
      while (line = next_line(deadline))
        return self if line.chomp == READY
      end
      raise BreakCheck::NotStarted, "no ready line within #{@settings.start_timeout}s"
    end

    # Nil once the request's own done line came within `timeout` seconds,
    # else what went wrong.
    def request(tests, timeout:)
      id = send_request(tests)
      return "it stopped reading its stdin" unless id

      deadline = BreakCheck.clock + timeout
      while (line = next_line(deadline))
        done = DONE.match(line.delete_suffix("\n"))
        return if done && done[1] == id
      end
      "no done line with its own id within #{timeout}s"
    end

    # The request's id, or nil when the server no longer reads its stdin.
    def send_request(tests)
      id = SecureRandom.hex(8)
      @server.stdin.write("#{JSON.generate({"id" => id, "tests" => tests, "changed" => []})}\n")
      id
    rescue Errno::EPIPE
      nil
    end

    # Closes its stdin; true once no live process is left in its group
    # within GRACE seconds. Its leader is never reaped here, so its pid
    # still names this group when `stop` kills it.
    def close_and_wait
      @server.stdin.close
      deadline = BreakCheck.clock + GRACE
      while group_alive?
        return false if BreakCheck.clock >= deadline

        sleep 0.1
      end
      true
    end

    # :ready and :done, in the order its ready and done lines came.
    def protocol_lines
      @seen.filter_map do |line|
        if line.chomp == READY
          :ready
        elsif DONE.match?(line.delete_suffix("\n"))
          :done
        end
      end
    end

    # Kills and reaps its group, and closes its pipes.
    def stop
      @server.kill
      @server.release
    end

    private

    # A zombie is gone, not yet reaped.
    def group_alive?
      IO.popen(["ps", "-A", "-o", "pgid=,stat="], &:read).lines.any? do |line|
        pgid, stat = line.split
        pgid.to_i == @server.pid && !stat.start_with?("Z")
      end
    end

    def next_line(deadline)
      line = @server.next_line(deadline)
      @seen << line if line
      line
    end
  end
end

if $PROGRAM_NAME == __FILE__
  $stdout.sync = true
  exit BreakServerKit.run(ARGV)
end
