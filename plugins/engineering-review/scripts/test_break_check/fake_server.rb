# A stand-in for a break-check test server, for the runner's tests: the
# protocol in contract.md, answered through fake_tests.rb's `FakeTests.run`.
# How it starts comes from .server_mode (absent: normal); each request acts
# on its own file names, then on `mode=<word>` in lib/*.ex as fake_tests.rb
# reads it.
require "json"
require_relative "fake_tests"

$stdout.sync = true
$stderr.sync = true
File.write(".server_starts", "start\n", mode: "a")
File.write(".server_pid", Process.pid.to_s)
start = File.exist?(".server_mode") ? File.read(".server_mode").strip : "normal"

case start
when "never_ready" then sleep
when "refuse"
  puts "Another mix test run is using this partition"
  sleep
when "infra"
  $stderr.print FakeTests::INFRASTRUCTURE
  sleep
when "exit" then exit 3
when "crash" then Process.kill("KILL", Process.pid)
# Ready, then never reads a request.
when "deaf"
  puts "@@break-check ready"
  sleep
end

# EOF stops the server, even mid-request, unless it ignores EOF.
requests = Queue.new
Thread.new do
  $stdin.each_line { requests << JSON.parse(_1) }
  # A sleeping thread keeps the main one's wait for a request from reading
  # as a deadlock.
  start == "ignore_eof" ? sleep : exit!(0)
end

puts(start == "ready_crlf" ? "@@break-check ready\r" : "@@break-check ready")
exit 0 if start == "exit_after_ready"
if start == "crash_after_ready"
  puts "** (EXIT) the server crashed"
  exit 5
end

def done(id, status) = puts("@@break-check done #{id} #{status}")

# Per mode, what a server prints before its own answer, and the mode whose
# FakeTests output and status it answers with.
SERVER_MODES = {"server_misses" => ["", "pass"], "crlf" => ["", "pass"], "ready_again" => ["@@break-check ready\n", "fail"],
                "leak" => ["", "fail"]}.freeze

leaked = false
loop do
  request = requests.pop
  id, tests, changed = request.values_at("id", "tests", "changed")

  if tests.any? { _1.include?("spoof") }
    puts "@@break-check done 00000000 0"
    next if start == "wrong_id"
  end
  next done(id, "cold") if changed.any? { _1.include?("cold_change") }

  sleep 30 if tests.any? { _1.include?("slow") }

  # A leak's state outlives its request: every later one fails.
  mode = leaked ? "fail" : FakeTests.mode
  leaked ||= mode == "leak"
  case mode
  when "server_compile"
    print FakeTests::COMPILE
    done(id, 1)
  when "cold" then done(id, "cold")
  when "die" then exit 4
  else
    before, answer_as = SERVER_MODES.fetch(mode, ["", mode])
    output, status = FakeTests.run(answer_as, tests)
    print before, output
    mode == "crlf" ? print("@@break-check done #{id} #{status}\r\n") : done(id, status)
  end
end
