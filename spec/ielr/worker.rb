# frozen_string_literal: true

# Runs the lrama command of a checkout on many grammars. Starting Ruby takes much longer
# than generating a small parser, so that one process handles many grammars.
#
# usage: ruby worker.rb CHECKOUT ARGUMENTS... < directories with a grammar.y
#
# Only this program, mutation.rb and internal_spec.rb load lrama. The reference must not
# use the code which it judges.

require "etc"
require "fileutils"
require "rbconfig"
require "tempfile"

module IELRWorker
  ARTIFACTS = %w[parser.c parser.output stderr status].freeze
  # bundle exec must not make either revision load the working tree's library.
  ENVIRONMENT = { "RUBYOPT" => nil, "RUBYLIB" => nil, "BUNDLE_GEMFILE" => nil, "LRAMA_ISEQ_CACHE" => nil }.freeze
  # Starting a process does not pay off for fewer grammars.
  SMALLEST_SLICE = 25

  # Generates a parser in every directory, which must have a grammar.y.
  # => { directory => { artifact => content or nil } }
  def self.generate(checkout, directories, timeout:, reports: nil, jobs: Etc.nprocessors)
    in_threads(directories, jobs, SMALLEST_SLICE) { |slice| run_together(checkout, slice, timeout, reports) }
    # The worker stopped before it came to these. One of them is the reason.
    rest = directories.reject { |directory| finished?(directory) }
    in_threads(rest, jobs, 1) { |slice| slice.each { |directory| run_alone(checkout, directory, timeout, reports) } }
    directories.map { |directory| [directory, artifacts(checkout, directory)] }.to_h
  end

  # Runs exe/lrama for one grammar.
  def self.run_alone(checkout, directory, timeout, reports)
    ARTIFACTS.each { |name| FileUtils.rm_f(File.join(directory, name)) }
    pid = Process.spawn(ENVIRONMENT, RbConfig.ruby, File.join(checkout, "exe/lrama"), *arguments(reports), chdir: directory,
                        out: File.join(directory, "stdout"), err: File.join(directory, "stderr"))
    status = wait(pid) { |waiter| waiter.join(timeout) }
    result =
      if status.nil? then "timeout"
      elsif status.signaled? then "signal #{status.termsig}"
      else "exit #{status.exitstatus}"
      end
    File.binwrite(File.join(directory, "status"), "#{result}\n")
  end

  # The generated files without the paths of the checkout and the directory.
  def self.artifacts(checkout, directory)
    prefixes = {}
    { checkout => "<checkout>", directory => "<output>" }.each do |root, replacement|
      [File.expand_path(root), File.realpath(root)].each { |prefix| prefixes["#{prefix}/"] = "#{replacement}/" }
    end
    ARTIFACTS.each_with_object({}) do |name, artifacts|
      path = File.join(directory, name)
      content = File.file?(path) ? File.binread(path) : nil
      if content
        prefixes.sort_by { |prefix, _| -prefix.length }.each { |prefix, replacement| content = content.gsub(prefix, replacement) }
      end
      artifacts[name] = content
    end
  end

  def self.arguments(reports)
    options = reports ? ["--report=#{reports}", "--report-file=parser.output"] : []
    ["-o", "parser.c", *options, "grammar.y"]
  end

  # The status is written last.
  def self.finished?(directory)
    File.exist?(File.join(directory, "status"))
  end

  def self.in_threads(items, jobs, smallest, &block)
    size = [(items.size / jobs.to_f).ceil, smallest].max
    items.each_slice(size).map { |slice| Thread.new { block.call(slice) } }.each(&:value)
  end

  # Stops the process when one grammar takes longer than the timeout.
  def self.run_together(checkout, directories, timeout, reports)
    Tempfile.create("ielr-worker") do |list|
      list.write(directories.join("\n"))
      list.flush
      pid = Process.spawn(ENVIRONMENT, RbConfig.ruby, File.expand_path(__FILE__), File.expand_path(checkout), *arguments(reports),
                          in: list.path, out: File::NULL, err: File::NULL)
      wait(pid) do |waiter|
        done = 0
        progress = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        until waiter.join(0.02)
          now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
          while done < directories.size && finished?(directories[done])
            done += 1
            progress = now
          end
          break if now - progress > timeout
        end
      end
    end
  end

  # Returns the status of the process, or nil after killing it when it still runs after the block.
  def self.wait(pid)
    waiter = Process.detach(pid)
    yield waiter
    waiter.alive? ? nil : waiter.value
  ensure
    if waiter.alive?
      begin
        Process.kill("KILL", pid)
      rescue Errno::ESRCH
      end
      waiter.join
    end
  end

  private_class_method :arguments, :finished?, :in_threads, :run_together, :wait

  # In the child process.
  def self.main(checkout, *arguments)
    directories = STDIN.read.split("\n")
    load_library(checkout)
    directories.each do |directory|
      Dir.chdir(directory)
      STDOUT.reopen("stdout", "w")
      STDERR.reopen("stderr", "w")
      STDERR.sync = true
      status = run(arguments.map(&:dup))
      STDOUT.flush
      File.binwrite("status", "exit #{status}\n")
    end
  end

  # Not `require "lrama"`, which loads an installed gem when the checkout has no library.
  def self.load_library(checkout)
    $LOAD_PATH.unshift(File.join(checkout, "lib"))
    require File.join(checkout, "lib/lrama")
  end

  # Ends like exe/lrama.
  def self.run(arguments)
    Lrama::Command.new(arguments).run
    0
  rescue SystemExit => error
    error.status
  rescue StandardError, ScriptError, SystemStackError => error
    first, *rest = error.backtrace
    STDERR.puts "#{first}: #{error.message} (#{error.class})", rest.map { |line| "\tfrom #{line}" }
    1
  end
end

IELRWorker.main(*ARGV) if $PROGRAM_NAME == __FILE__
