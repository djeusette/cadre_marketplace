require_relative "test_helper"
require_relative "executor_contract"
require_relative "fake_profile"

class ServerExecutorTest < Minitest::Test
  include RepoHelper
  include ExecutorContract

  # Every server a test starts is stopped, whatever the test did: one stop
  # that raises skips neither the others nor the groups `children` still
  # tracks, and its error is raised once they are stopped.
  def teardown
    errors = (@executors || []).filter_map do |executor|
      executor.stop
      nil
    rescue StandardError, Interrupt => error
      error
    end
    @children&.stop_all
    raise errors.first if errors.any?
  end

  # The message of every Interrupt these tests raise themselves, through
  # Children hooks and the interrupter.
  TEST_INTERRUPT = "break-check test"

  # Such an Interrupt that escapes the code it meant to interrupt fails its
  # test: Minitest would end the whole run with it, hiding every result. Any
  # other Interrupt, a Ctrl-C, ends the run as Minitest means it to.
  def capture_exceptions
    super do
      yield
    rescue Interrupt => error
      raise unless error.message == TEST_INTERRUPT

      raise Minitest::Assertion, "Interrupt escaped the code under test at #{error.backtrace&.first}"
    end
  end

  def test_an_interrupt_these_tests_raise_that_escapes_fails_its_test
    probe = ServerExecutorTest.new("probe")

    probe.capture_exceptions { raise Interrupt, TEST_INTERRUPT }

    assert_equal [Minitest::Assertion], probe.failures.map(&:class)
  end

  def test_any_other_interrupt_ends_the_run
    probe = ServerExecutorTest.new("probe")

    assert_raises(Interrupt) { probe.capture_exceptions { raise Interrupt } }
    assert_empty probe.failures
  end

  def test_a_server_executor_is_a_server_alive_once_started
    with_repo(fake_files("pass")) do
      executor = make_executor(timeout: 2)

      refute_predicate executor, :alive?
      assert_predicate executor.start, :alive?
      assert_predicate executor, :server?
    end
  end

  def test_a_server_is_in_breaks_child_while_it_runs
    with_repo(fake_files("pass")) do
      make_executor(timeout: 2).start

      assert_equal [File.read(".server_pid").to_i], children.pids
      assert_equal "#{File.read(".server_pid")}\n", File.read(".breaks/child")
    end
  end

  def test_the_server_runs_from_the_root
    with_repo(fake_files("pass")) do |root|
      executor = BreakCheck::ServerExecutor.new(profile: FakeProfile.call(server: true), root:, children:)
      (@executors ||= []) << executor

      Dir.chdir("lib") { executor.start }

      assert File.exist?(File.join(root, ".server_pid")), "the server did not start from the root"
    end
  end

  # One string is one program's path, never a shell line.
  def test_a_server_command_of_one_string_runs_without_a_shell
    with_repo(fake_files("pass")) do
      fields = FakeProfile.fields(server: true)
      fields["server"] = fields["server"].merge("command" => ["#{RbConfig.ruby} #{FakeProfile::FAKE_SERVER}"])
      executor = BreakCheck::ServerExecutor.new(profile: BreakCheck::Profiles.build("one", fields, partition: nil), root: Dir.pwd, children:)
      (@executors ||= []) << executor

      assert_raises(Errno::ENOENT) { executor.start }
      refute File.exist?(".server_pid"), "a shell ran the server"
    end
  end

  def test_a_ready_line_ending_in_crlf_is_read
    with_repo(fake_files("pass").merge(".server_mode" => "ready_crlf")) do
      assert_predicate make_executor(timeout: 2).start, :alive?
    end
  end

  def test_a_profile_without_refusal_or_infrastructure_reads_start_output_as_output
    with_repo(fake_files("pass").merge(".server_mode" => "infra")) do
      fields = FakeProfile.fields(server: true).except("refusal", "infrastructure")
      fields["server"] = fields["server"].merge("start_timeout" => 1)
      executor = BreakCheck::ServerExecutor.new(profile: BreakCheck::Profiles.build("bare", fields, partition: nil), root: Dir.pwd, children:)
      (@executors ||= []) << executor

      error = assert_raises(BreakCheck::NotStarted) { executor.start }

      assert_equal "not ready after 1s", error.message
    end
  end

  def test_stop_leaves_no_pipe_open
    with_repo(fake_files("pass")) do
      open_before = Dir.children("/dev/fd").size
      executor = make_executor(timeout: 2).start
      executor.run(["test/a_test.exs"], changed: [])

      executor.stop

      assert_equal open_before, Dir.children("/dev/fd").size, "a pipe end is still open"
    end
  end

  def test_a_dead_server_leaves_no_pipe_open
    with_repo(fake_files("die")) do
      open_before = Dir.children("/dev/fd").size
      executor = make_executor(timeout: 2).start

      executor.run(["test/a_test.exs"], changed: ["lib/a.ex"])

      assert_equal open_before, Dir.children("/dev/fd").size, "a pipe end is still open"
    end
  end

  def test_one_server_takes_many_requests
    with_repo(fake_files("pass")) do
      executor = make_executor(timeout: 2).start

      statuses = 3.times.map { executor.run(["test/a_test.exs"], changed: []).status }

      assert_equal [:passed] * 3, statuses
      assert_equal 1, File.readlines(".server_starts").size
    end
  end

  def test_a_refusal_before_ready_raises_refused
    with_repo(fake_files("pass").merge(".server_mode" => "refuse")) do
      executor = make_executor(timeout: 2)

      error = assert_raises(BreakCheck::Refused) { executor.start }

      assert_equal "Another mix test run is using this partition\n", error.message
      assert group_gone?(File.read(".server_pid").to_i), "the refusing server's group is still there"
      assert_empty children.pids
    end
  end

  def test_an_infrastructure_failure_before_ready_raises_not_started
    with_repo(fake_files("pass").merge(".server_mode" => "infra")) do
      executor = make_executor(timeout: 2)

      error = assert_raises(BreakCheck::NotStarted) { executor.start }

      assert_equal "infrastructure", error.message
      assert group_gone?(File.read(".server_pid").to_i), "the server's group is still there"
    end
  end

  def test_a_server_never_ready_raises_not_started_and_is_gone
    with_repo(fake_files("pass").merge(".server_mode" => "never_ready")) do
      executor = make_executor(timeout: 10, start_timeout: 1)

      error = assert_raises(BreakCheck::NotStarted) { executor.start }

      assert_equal "not ready after 1s", error.message
      assert group_gone?(File.read(".server_pid").to_i), "the server that never got ready is still there"
      assert_empty children.pids
      refute_predicate executor, :alive?
    end
  end

  def test_a_server_that_exits_before_ready_raises_not_started
    with_repo(fake_files("pass").merge(".server_mode" => "exit")) do
      executor = make_executor(timeout: 2)

      error = assert_raises(BreakCheck::NotStarted) { executor.start }

      assert_equal "exited with 3", error.message
      assert group_gone?(File.read(".server_pid").to_i), "the exited server was never reaped"
      assert_empty children.pids
    end
  end

  def test_a_server_killed_before_ready_names_the_signal
    with_repo(fake_files("pass").merge(".server_mode" => "crash")) do
      error = assert_raises(BreakCheck::NotStarted) { make_executor(timeout: 2).start }

      assert_equal "exited with signal 9", error.message
    end
  end

  def test_cold_status_comes_back_as_cold
    with_repo(fake_files("cold")) do
      run = make_executor(timeout: 2).start.run(["test/a_test.exs"], changed: ["lib/a.ex"])

      assert_equal :cold, run.status
    end
  end

  def test_a_server_dying_mid_request_is_died_and_not_alive
    with_repo(fake_files("die")) do
      executor = make_executor(timeout: 2).start

      run = executor.run(["test/a_test.exs"], changed: ["lib/a.ex"])

      assert_equal :died, run.status
      refute_predicate executor, :alive?
      assert group_gone?(File.read(".server_pid").to_i), "the dead server was never reaped"
      assert_empty children.pids
    end
  end

  def test_a_request_after_a_death_is_died
    with_repo(fake_files("die")) do
      executor = make_executor(timeout: 2).start
      executor.run(["test/a_test.exs"], changed: ["lib/a.ex"])

      assert_equal :died, executor.run(["test/a_test.exs"], changed: []).status
    end
  end

  def test_a_timed_out_server_is_not_alive
    with_repo(fake_files("hang")) do
      executor = make_executor(timeout: 1).start
      executor.run(["test/a_test.exs"], changed: ["lib/a.ex"])

      refute_predicate executor, :alive?
    end
  end

  def test_a_done_line_with_another_id_is_output
    with_repo(fake_files("pass").merge("test/spoof_test.exs" => "test")) do
      run = make_executor(timeout: 2).start.run(["test/spoof_test.exs"], changed: [])

      assert_equal :passed, run.status
      assert_includes run.output, "@@break-check done 00000000 0\n"
      assert_includes run.output, "0 failures"
    end
  end

  # Review Focus 1.
  def test_a_done_line_ending_in_crlf_is_read
    with_repo(fake_files("crlf")) do
      run = make_executor(timeout: 2).start.run(["test/a_test.exs"], changed: ["lib/a.ex"])

      assert_equal :passed, run.status
      assert_equal "Finished in 0.1 seconds\n3 tests, 0 failures\n", run.output
    end
  end

  # Review Focus 2.
  def test_ready_mid_request_is_output
    with_repo(fake_files("ready_again")) do
      run = make_executor(timeout: 2).start.run(["test/a_test.exs"], changed: ["lib/a.ex"])

      assert_equal :failed, run.status
      assert_includes run.output, "@@break-check ready\n"
      assert_includes run.output, "1) test big (ATest)"
    end
  end

  # Review Focus 4: the write meets a closed pipe, and is no exception.
  def test_a_server_gone_after_ready_makes_the_next_request_died
    with_repo(fake_files("pass").merge(".server_mode" => "exit_after_ready")) do
      executor = make_executor(timeout: 2).start
      wait_for { exited?(File.read(".server_pid").to_i) }

      run = executor.run(["test/a_test.exs"], changed: [])

      assert_equal :died, run.status
      refute_predicate executor, :alive?
      assert_empty children.pids
    end
  end

  # What a server printed before it died is kept, a crash message included.
  def test_a_server_gone_after_ready_keeps_what_it_printed
    with_repo(fake_files("pass").merge(".server_mode" => "crash_after_ready")) do
      executor = make_executor(timeout: 2).start
      wait_for { exited?(File.read(".server_pid").to_i) }

      run = executor.run(["test/a_test.exs"], changed: [])

      assert_equal :died, run.status
      assert_includes run.output, "** (EXIT) the server crashed\n"
    end
  end

  def test_a_request_bigger_than_a_pipe_is_answered
    with_repo(fake_files("pass")) do
      tests = ["test/a_test.exs", *Array.new(2_000) { "test/#{"x" * 100}_#{_1}_test.exs" }]

      run = make_executor(timeout: 2).start.run(tests, changed: [])

      assert_equal :passed, run.status
    end
  end

  # More than a pipe holds, to a server that reads nothing: the write is
  # bounded by the request's own timeout.
  def test_a_request_a_server_never_reads_times_out
    with_repo(fake_files("pass").merge(".server_mode" => "deaf")) do
      executor = make_executor(timeout: 1).start
      tests = ["test/a_test.exs", *Array.new(2_000) { "test/#{"x" * 100}_#{_1}_test.exs" }]

      request = Thread.new { executor.run(tests, changed: []) }

      assert request.join(10), "the request's write blocked past its timeout"
      assert_equal :timed_out, request.value.status
      assert group_gone?(File.read(".server_pid").to_i), "the deaf server's group is still there"
      assert_empty children.pids
    end
  end

  # A server that keeps reading, too slowly, frees room in the pipe on and
  # on: the write still ends at the deadline.
  def test_a_request_a_server_reads_too_slowly_times_out
    with_repo(fake_files("pass").merge(".server_mode" => "slow_reader")) do
      executor = make_executor(timeout: 1).start
      tests = ["test/a_test.exs", *Array.new(20_000) { "test/#{"x" * 100}_#{_1}_test.exs" }]

      request = Thread.new { executor.run(tests, changed: []) }

      assert request.join(10), "the request's write ran past its timeout"
      assert_equal :timed_out, request.value.status
      assert group_gone?(File.read(".server_pid").to_i), "the slow server's group is still there"
    end
  end

  # The deadline is checked before every write: here it passes while the
  # request is built, so none of it is sent.
  def test_a_request_past_its_deadline_is_never_sent
    with_repo(fake_files("pass").merge(".server_mode" => "record_stdin")) do
      executor = make_executor(timeout: 0.001).start
      tests = ["test/a_test.exs", *Array.new(20_000) { "test/#{"x" * 100}_#{_1}_test.exs" }]

      run = executor.run(tests, changed: [])

      assert_equal :timed_out, run.status
      refute File.exist?(".stdin"), "the request was written past its deadline"
    end
  end

  # An answer still queued when the deadline passes comes too late.
  def test_an_answer_queued_past_the_deadline_is_timed_out
    with_repo(fake_files("pass").merge(".server_mode" => "early_answer")) do
      executor = make_executor(timeout: 0.5).start
      tests = ["test/a_test.exs", *Array.new(20_000) { "test/#{"x" * 100}_#{_1}_test.exs" }]

      run = executor.run(tests, changed: [])

      assert_equal :timed_out, run.status
    end
  end

  # A process that left the group and keeps writing keeps the output from
  # ending: the run still ends at its timeout, with what was queued.
  def test_output_from_outside_the_group_cant_hold_a_run
    with_repo(fake_files("escape_flood")) do
      executor = make_executor(timeout: 1).start

      request = Thread.new { executor.run(["test/a_test.exs"], changed: ["lib/a.ex"]) }

      assert request.join(15), "the run never ended"
      assert_equal :timed_out, request.value.status
    ensure
      escaped = File.read(".escaped_pid").to_i if File.exist?(".escaped_pid")
      # An empty file reads as 0, and a KILL to 0 is to this test run's own group.
      Process.kill("KILL", escaped) if escaped&.positive?
    end
  end

  # Output that never stops can't hold a request past its timeout.
  def test_a_server_flooding_output_times_out
    with_repo(fake_files("flood")) do
      executor = make_executor(timeout: 1).start

      request = Thread.new { executor.run(["test/a_test.exs"], changed: ["lib/a.ex"]) }

      assert request.join(10), "the request ran past its timeout"
      assert_equal :timed_out, request.value.status
      assert group_gone?(File.read(".server_pid").to_i), "the flooding server's group is still there"
    end
  end

  def test_stop_kills_a_server_that_ignores_eof_after_5_seconds
    with_repo(fake_files("pass").merge(".server_mode" => "ignore_eof")) do
      executor = make_executor(timeout: 2).start
      pid = File.read(".server_pid").to_i

      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      executor.stop
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started

      assert_operator elapsed, :>=, 5, "stop killed the server before its 5 s"
      assert_operator elapsed, :<, 7, "stop waited past 5 s"
      assert group_gone?(pid), "the server that ignores EOF is still there"
      assert_empty children.pids
    end
  end

  # The caller's ensure (a swap's restore) runs only once the server is gone.
  def test_an_interrupted_request_stops_the_server_before_it_leaves
    with_repo(fake_files("hang")) do
      executor = make_executor(timeout: 60).start
      interrupter = interrupt_once { File.exist?(".hang-pid") }

      assert_raises(Interrupt) { interrupter.during { executor.run(["test/a_test.exs"], changed: ["lib/a.ex"]) } }

      assert group_gone?(File.read(".server_pid").to_i), "the interrupted server outlived the request"
      assert_empty children.pids
      refute_predicate executor, :alive?
    ensure
      interrupter&.stop
    end
  end

  def test_an_interrupted_start_stops_the_server_before_it_leaves
    with_repo(fake_files("pass").merge(".server_mode" => "never_ready")) do
      executor = make_executor(timeout: 10, start_timeout: 60)
      interrupter = interrupt_once { File.exist?(".server_pid") }

      assert_raises(Interrupt) { interrupter.during { executor.start } }

      assert group_gone?(File.read(".server_pid").to_i), "the interrupted server outlived its start"
      assert_empty children.pids
    ensure
      interrupter&.stop
    end
  end

  # A lock whose second synchronize, `during`'s disarm, first takes the
  # interrupt an interrupter sends as the block ends.
  class LateInterruptLock < Mutex
    def synchronize
      @calls = (@calls || 0) + 1
      Thread.current.raise(Interrupt, TEST_INTERRUPT) if @calls == 2
      super
    end
  end

  def test_an_interrupt_sent_as_the_block_ends_leaves_the_blocks_outcome
    assert_equal :done, Interrupter.new(LateInterruptLock.new, false).during { :done }
    assert_raises(BreakCheck::NotStarted) { Interrupter.new(LateInterruptLock.new, false).during { raise BreakCheck::NotStarted } }
  end

  # Children that raise Interrupt once, right after they reaped a group: the
  # moment an executor must already have forgotten its pid.
  class InterruptedAfterReap < BreakCheck::Children
    attr_reader :signalled

    def kill(pid) = interrupt_after(:kill, pid) { super }

    def stop(pid) = interrupt_after(:stop, pid) { super }

    private

    def interrupt_after(how, pid)
      (@signalled ||= []) << [how, pid]
      result = yield
      return result if @interrupted

      @interrupted = true
      raise Interrupt, TEST_INTERRUPT
    end
  end

  # Children interrupted once in their TERM grace: the group TERMed, not yet
  # KILLed or reaped.
  class InterruptedInGrace < BreakCheck::Children
    private

    def sleep(seconds)
      return super if @interrupted

      @interrupted = true
      raise Interrupt, TEST_INTERRUPT
    end
  end

  # Children interrupted once as a KILLed group is about to be reaped.
  class InterruptedBeforeReap < BreakCheck::Children
    private

    def reap(pid)
      return super if @interrupted

      @interrupted = true
      raise Interrupt, TEST_INTERRUPT
    end
  end

  # Children whose `add` is interrupted: the server is spawned, never tracked.
  class InterruptedBeforeTracking < BreakCheck::Children
    attr_reader :spawned

    def add(pid)
      @spawned = pid
      raise Interrupt, TEST_INTERRUPT
    end
  end

  # Children whose second `add` is interrupted: a restarted server spawned,
  # never tracked.
  class InterruptedOnSecondTracking < BreakCheck::Children
    attr_reader :spawned

    def add(pid)
      @adds = (@adds || 0) + 1
      return super if @adds == 1

      @spawned = pid
      raise Interrupt, TEST_INTERRUPT
    end
  end

  # Children interrupted once the server is tracked, and again as the spawn's
  # own cleanup starts to stop it: the server is still the executor's to stop.
  class InterruptedInSpawnCleanup < BreakCheck::Children
    attr_reader :spawned

    def add(pid)
      @spawned = pid
      super
      raise Interrupt, TEST_INTERRUPT
    end

    def stop(pid)
      return super if @interrupted

      @interrupted = true
      raise Interrupt, TEST_INTERRUPT
    end
  end

  def test_a_start_whose_own_cleanup_is_interrupted_still_stops_the_server
    with_repo(fake_files("pass")) do |root|
      children = InterruptedInSpawnCleanup.new(root)

      assert_raises(Interrupt) { server_over(children, timeout: 2).start }

      assert group_gone?(children.spawned), "the server outlived its interrupted start"
      assert_empty children.pids
    end
  end

  def test_a_restart_interrupted_before_the_server_is_tracked_stops_it
    with_repo(fake_files("pass")) do |root|
      children = InterruptedOnSecondTracking.new(root)
      executor = server_over(children, timeout: 2).start
      executor.stop

      assert_raises(Interrupt) { executor.start }

      assert group_gone?(children.spawned), "the restarted, untracked server outlived its start"
    end
  end

  def test_an_interrupt_in_a_timeouts_grace_still_reaps_the_server
    with_repo(fake_files("hang")) do |root|
      children = InterruptedInGrace.new(root)
      executor = server_over(children, timeout: 1).start

      assert_raises(Interrupt) { executor.run(["test/a_test.exs"], changed: ["lib/a.ex"]) }

      assert group_gone?(File.read(".server_pid").to_i), "the server interrupted in its grace was never reaped"
      assert_empty children.pids
    end
  end

  def test_an_interrupt_before_a_stops_reap_still_reaps_the_server
    with_repo(fake_files("pass")) do |root|
      children = InterruptedBeforeReap.new(root)
      executor = server_over(children, timeout: 2).start

      assert_raises(Interrupt) { executor.stop }

      assert group_gone?(File.read(".server_pid").to_i), "the server interrupted before its reap was never reaped"
      assert_empty children.pids
    end
  end

  def test_a_start_interrupted_before_the_server_is_tracked_stops_it
    with_repo(fake_files("pass")) do |root|
      children = InterruptedBeforeTracking.new(root)

      assert_raises(Interrupt) { server_over(children, timeout: 2).start }

      assert group_gone?(children.spawned), "the untracked server outlived its start"
    end
  end

  def test_an_interrupt_after_a_death_signals_the_reaped_server_no_more
    with_repo(fake_files("die")) do |root|
      children = InterruptedAfterReap.new(root)
      executor = server_over(children, timeout: 2).start

      assert_raises(Interrupt) { executor.run(["test/a_test.exs"], changed: ["lib/a.ex"]) }

      assert_equal [[:kill, File.read(".server_pid").to_i]], children.signalled
    end
  end

  def test_an_interrupt_after_a_timeout_signals_the_reaped_server_no_more
    with_repo(fake_files("hang")) do |root|
      children = InterruptedAfterReap.new(root)
      executor = server_over(children, timeout: 1).start

      assert_raises(Interrupt) { executor.run(["test/a_test.exs"], changed: ["lib/a.ex"]) }

      assert_equal [[:stop, File.read(".server_pid").to_i]], children.signalled
    end
  end

  def test_an_interrupt_after_an_exit_before_ready_signals_the_reaped_server_no_more
    with_repo(fake_files("pass").merge(".server_mode" => "exit")) do |root|
      children = InterruptedAfterReap.new(root)

      assert_raises(Interrupt) { server_over(children, timeout: 2).start }

      assert_equal [[:kill, File.read(".server_pid").to_i]], children.signalled
    end
  end

  def test_an_interrupt_after_a_stop_signals_the_reaped_server_no_more
    with_repo(fake_files("pass")) do |root|
      children = InterruptedAfterReap.new(root)
      executor = server_over(children, timeout: 2).start

      assert_raises(Interrupt) { executor.stop }

      assert_equal [[:kill, File.read(".server_pid").to_i]], children.signalled
    end
  end

  private

  def make_executor(timeout:, start_timeout: 5) = server_over(children, timeout:, start_timeout:)

  # A server executor over the fake server, tracking its group in `children`.
  def server_over(children, timeout:, start_timeout: 5)
    fields = FakeProfile.fields(server: true, timeout:)
    fields["server"] = fields["server"].merge("start_timeout" => start_timeout)
    profile = BreakCheck::Profiles.build("fake", fields, partition: nil)
    executor = BreakCheck::ServerExecutor.new(profile:, root: Dir.pwd, children:)
    (@executors ||= []) << executor
    executor
  end

  # Raises Interrupt into the test's thread once `ready` holds, and only while
  # that thread runs `during`'s block: a block that ends first, by a
  # regression's error, say, keeps its own outcome, so the test fails as a
  # test. The interrupter raises under the lock while armed; `during`
  # disarms under the lock with interrupts deferred, then drops one sent as
  # the block ended. `stop` kills the thread, never joins it.
  Interrupter = Struct.new(:lock, :armed, :thread) do
    def during
      Thread.handle_interrupt(Interrupt => :never) do
        lock.synchronize { self.armed = true }
        Thread.handle_interrupt(Interrupt => :immediate) { yield }
      ensure
        lock.synchronize { self.armed = false }
        drop_late_interrupt
      end
    end

    def stop = thread.kill

    private

    # Entering an :immediate block delivers an interrupt deferred until now.
    def drop_late_interrupt
      Thread.handle_interrupt(Interrupt => :immediate) { nil }
    rescue Interrupt => error
      raise unless error.message == TEST_INTERRUPT
    end
  end

  def interrupt_once(&ready)
    runner = Thread.current
    interrupter = Interrupter.new(Mutex.new, false)
    interrupter.thread = Thread.new do
      wait_for { interrupter.armed && ready.call }
      interrupter.lock.synchronize { runner.raise(Interrupt, TEST_INTERRUPT) if interrupter.armed }
    end
    interrupter
  end

  # An exited child is a zombie until it is reaped: kill(0) can't tell.
  def exited?(pid) = IO.popen(["ps", "-o", "stat=", "-p", pid.to_s], &:read).start_with?("Z")
end
