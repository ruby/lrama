# frozen_string_literal: true

# Started by adapters/lrama.rb as `ruby -I LRAMA/lib lrama_worker.rb`. Reads one JSON
# request per line and runs Lrama in a child process for each of them, because loading the
# library takes longer than generating a small parser.
require "json"
require "stringio"
require "lrama"

# Lrama prints acc only with ties and layout tokens. This writes what it is without them.
module DumpAcceptable
  def validate!(logger)
    if pslr_defined? && respond_to?(:pslr_acceptable_tokens)
      sets = states.map { |s| send(:acceptable_tokens_for_pslr, s, nil, expand_ties: false, include_layout: false).to_a }
      File.write(ENV.fetch("PSLR_ACCEPTABLE"), JSON.generate(sets))
    end
    super
  end
end
Lrama::States.prepend(DumpAcceptable)

$stdout.sync = true
puts "ready"
while (line = $stdin.gets)
  request = JSON.parse(line)
  pid = fork do
    $stderr.reopen(request["stderr"], "w")
    $stdout.reopen(File::NULL)
    # An endless loop must not take all of the memory.
    Process.setrlimit(Process::RLIMIT_AS, 2 * 1024**3) rescue nil
    ENV["PSLR_ACCEPTABLE"] = request["acceptable"]
    begin
      Lrama::Command.new(request["arguments"]).run
    rescue SystemExit => e
      $stderr.flush
      exit!(e.status)
    rescue StandardError, SystemStackError, NoMemoryError => e
      $stderr.puts "#{e.class}: #{e.message}", e.backtrace.first(8)
      $stderr.flush
      exit!(70)
    end
    $stderr.flush
    exit!(0)
  end
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + request["timeout"]
  status = nil
  until (status = Process.wait2(pid, Process::WNOHANG))
    if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
      Process.kill("KILL", pid)
      Process.wait(pid)
      break
    end
    sleep 0.002
  end
  puts JSON.generate(status ? { "exit" => status[1].exitstatus, "signal" => status[1].termsig } : { "timeout" => true })
end
