# frozen_string_literal: true

# usage: ruby spec/ielr/mutation.rb [--jobs=N] [--list] [FILE...] > result.tsv
# Changes one operator or condition of the IELR code at a time, and shows which check
# detects it. A line is: stage, file:line, change, occurrence in the line, code. The stage is
# "none" for changes which no check detects. It exits with 1 when such a change is not in
# equivalent_mutations.yml, or when a change in that file is detected. CI does not run it.
# Run it after a large change of the checks or of the IELR code.
require "digest"
require "ripper"
require "stringio"
require "timeout"
require "yaml"
require_relative "differential"

module IELRMutation
  ROOT = IELRVerify::Inputs::ROOT
  FILES = %w[lib/lrama/states.rb lib/lrama/state.rb lib/lrama/state/inadequacy_annotation.rb lib/lrama/states/lookaheads.rb
             lib/lrama/states/splitter.rb lib/lrama/states/splitter/*.rb].freeze
  SWAPS = [%w[& |], %w[== !=], %w[&& ||], %w[< <=], %w[> >=], %w[if unless], %w[any? all?], %w[true false]].flat_map { |a, b| [[a, b], [b, a]] }.to_h.freeze
  # Changes which can not alter a result, with the reason. The reasons hold only for the
  # file whose digest is there, so that they expire when the file changes.
  EQUIVALENT = File.join(__dir__, "equivalent_mutations.yml")
  # Random seeds, the first seed and arguments. A changed parser usually differs for one of
  # the first grammars. The snapshot shows more of the automaton than the other files, but
  # writing it can also hide an error in what runs after it, so that the last stage has none.
  FULL = ["--report=#{IELRDifferential::REPORTS}", "--report-file=parser.output", "--graph-snapshot=snapshot.json"].freeze
  STAGES = { "fixtures" => [0, 0, FULL], "random" => [300, 0, FULL], "more" => [2000, 300, []] }.freeze
  SPECS = %w[spec/ielr/internal_spec.rb spec/lrama/states_spec.rb spec/lrama/states spec/lrama/conflict_counts_spec.rb].freeze
  # A change can make a loop endless.
  TIMEOUT = 5
  Mutant = Struct.new(:path, :line, :change, :code, :source, :occurrence) do
    def id
      [line, change, occurrence]
    end
  end

  # Every syntactically correct program which differs from the source at one place.
  def self.mutants(path)
    source = File.read(File.join(ROOT, path), encoding: "UTF-8")
    lines = source.lines
    parameters = false
    previous = nil
    changes = []
    Ripper.lex(source).each do |(number, column), type, token|
      next if type == :on_sp
      # The bars around the parameters of a block are no operators.
      if token == "|" && (parameters || ["{", "do"].include?(previous))
        parameters = !parameters
      elsif SWAPS.key?(token) && %i[on_op on_kw on_ident].include?(type)
        code = lines[number - 1]
        changed = code.byteslice(0, column) + SWAPS[token] + code.byteslice((column + token.bytesize)..-1)
        changes << [number, "#{token} -> #{SWAPS[token]}", changed]
      end
      previous = token
    end
    lines.each_with_index { |code, i| changes << [i + 1, "delete", "\n"] if code =~ /^\s*(next|break|return)\b.* (if|unless) / }
    seen = Hash.new(0)
    changes.each_with_index.sort_by { |(number, *), index| [number, index] }.map do |(number, change, code), _|
      text = (lines[0...(number - 1)] + [code] + lines[number..-1]).join
      next unless Ripper.sexp(text)
      Mutant.new(path, number, change, lines[number - 1].strip, text, (seen[[number, change]] += 1) - 1)
    end.compact
  end

  def self.inputs(count, seed)
    paths = count.zero? ? IELRVerify::Inputs.default_paths : []
    sources = IELRVerify::Inputs.sources(paths, count, seed).reject { |source| source.name.start_with?("seed-") }
    sources.map { |source| IELRVerify::Inputs.prepare(source, "ielr") }
  end

  def self.write(inputs, directory)
    inputs.map { |input| File.join(directory, input.name) }.tap { |paths| IELRVerify::Inputs.write(inputs, paths) }
  end

  # Yields a digest of the generated files for each grammar.
  def self.generate(directories, arguments)
    return enum_for(:generate, directories, arguments) unless block_given?
    names = IELRWorker::ARTIFACTS + ["snapshot.json"]
    directories.each do |directory|
      Dir.chdir(directory)
      names.each { |name| FileUtils.rm_f(name) }
      STDERR.reopen("stderr", "w")
      STDERR.sync = true
      status = Timeout.timeout(TIMEOUT) { IELRWorker.run(["-o", "parser.c", *arguments, "grammar.y"]) } rescue "timeout"
      yield Digest::SHA256.digest(names.map { |name| File.file?(name) ? File.binread(name) : "none" }.join("\0") + status.to_s)
    end
  end

  # Runs the block in a child process, where changes of the library do no harm. Starting
  # Ruby for every change takes longer, and macOS checks every program which starts.
  def self.isolate
    reader, writer = IO.pipe
    pid = fork do
      reader.close
      STDOUT.reopen(File::NULL)
      STDERR.reopen(File::NULL)
      Marshal.dump(yield, writer.binmode)
      writer.close
      exit!(0)
    end
    writer.close
    output = Thread.new { reader.binmode.read }
    limit(pid, output)
    result = output.value
    Process.wait(pid)
    result.empty? ? nil : Marshal.load(result)
  ensure
    reader.close
  end

  # Kills the process when it takes too long or too much memory. A change can make a loop
  # endless, and such a loop can fill the memory of the computer within seconds. macOS does
  # not enforce a limit of the memory by setrlimit.
  def self.limit(pid, output, seconds: 180, kilobytes: 1_000_000)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    until output.join(0.2)
      used = IO.popen(["ps", "-o", "rss=", "-p", pid.to_s], &:read).to_i
      next if used < kilobytes && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
      Process.kill("KILL", pid)
      break
    end
  end

  # The results without a change, which each job needs in directories of its own.
  def self.checks(grammars, directory)
    grammars.map do |name, inputs, arguments|
      directories = write(inputs, File.join(directory, name))
      [name, directories, isolate { generate(directories, arguments).to_a }, arguments]
    end
  end

  # The first stage which detects the change, or "none".
  def self.stage(mutant, checks)
    apply = -> { eval(mutant.source, TOPLEVEL_BINDING, File.join(ROOT, mutant.path)) if mutant }
    differs = lambda do |(_, directories, digests, arguments)|
      isolate do
        apply.call
        generate(directories, arguments).each_with_index.all? { |digest, index| digest == digests[index] }
      end != true
    end
    found = checks.first(2).find(&differs)
    return found[0] if found
    passed = isolate do
      apply.call
      Dir.chdir(ROOT)
      RSpec::Core::Runner.run(["--fail-fast", "--options", File::NULL, "--require", "./spec/spec_helper", *SPECS], StringIO.new, StringIO.new)
    end
    return "specs" if passed != 0
    differs.call(checks.last) ? checks.last[0] : "none"
  end

  def self.equivalent(files)
    known = File.file?(EQUIVALENT) ? YAML.safe_load(File.read(EQUIVALENT)) : {}
    files.map do |path|
      entry = known[path]
      expired = entry && entry["digest"] != digest(path)
      warn "#{path} changed. Review its reasons in #{File.basename(EQUIVALENT)} and set digest: #{digest(path)}" if expired
      [path, entry && !expired ? entry["mutations"].flat_map { |reason, ids| ids.map { |id| [id, reason] } }.to_h : {}]
    end.to_h
  end

  def self.digest(path)
    Digest::SHA256.file(File.join(ROOT, path)).hexdigest[0, 16]
  end

  def self.main(argv)
    jobs = [Etc.nprocessors / 3, 1].max
    list = false
    files = OptionParser.new do |parser|
      parser.on("--jobs=N", Integer) { |value| jobs = value }
      parser.on("--list") { list = true }
    end.parse(argv)
    abort "error: --jobs must be positive" unless jobs > 0
    files = FILES.flat_map { |pattern| Dir[File.join(ROOT, pattern)].sort }.map { |path| path.sub("#{ROOT}/", "") } if files.empty?
    all = files.flat_map { |path| mutants(path) }
    return all.each { |mutant| puts [mutant.path + ":#{mutant.line}", mutant.change, mutant.occurrence, mutant.code].join("\t") } if list

    equivalent = equivalent(files)
    IELRWorker.load_library(ROOT)
    require "rspec/core"
    # Reopened classes warn about their constants.
    $VERBOSE = nil
    # The mutants need the files which are loaded on demand.
    Lrama::Reporter.name
    Lrama::States::Splitter.constants.each { |name| Lrama::States::Splitter.const_get(name) }
    results = Dir.mktmpdir("ielr-mutation-") do |directory|
      grammars = STAGES.map { |name, (count, seed, arguments)| [name, inputs(count, seed), arguments] }
      raise "a check fails without a change" if stage(nil, checks(grammars, File.join(directory, "unchanged"))) != "none"
      queue, writer = IO.pipe
      all.each_index { |index| writer.write([index].pack("N")) }
      writer.close
      children = Array.new([jobs, all.size].min) do |job|
        reader, output = IO.pipe
        pid = fork do
          checks = checks(grammars, File.join(directory, job.to_s))
          while (index = queue.read(4))
            mutant = all[index.unpack("N").first]
            stage = stage(mutant, checks)
            output.puts([index.unpack("N").first, stage].join(" "))
            $stdout.write([stage, "#{mutant.path}:#{mutant.line}", mutant.change, mutant.occurrence, mutant.code].join("\t") + "\n")
            $stdout.flush
          end
          output.close
          exit!(0)
        end
        output.close
        [pid, reader]
      end
      lines = children.map { |_, reader| Thread.new { reader.read } }.flat_map { |thread| thread.value.lines }
      raise "a job failed" unless children.map { |pid, _| Process.wait2(pid)[1].success? }.all?
      lines.map(&:split).map { |index, stage| [all[index.to_i], stage] }
    end
    summarize(results, equivalent)
  end

  # => whether every change is detected or known to be equivalent
  def self.summarize(results, equivalent)
    known, open = results.partition { |mutant, _| equivalent[mutant.path].key?(mutant.id) }
    missed = open.select { |_, stage| stage == "none" }
    wrong = known.reject { |_, stage| stage == "none" }
    missed.each { |mutant, _| STDERR.puts "not detected: #{mutant.path}:#{mutant.line} #{mutant.change} (#{mutant.occurrence})" }
    wrong.each { |mutant, stage| STDERR.puts "not equivalent, detected by #{stage}: #{mutant.path}:#{mutant.line} #{mutant.change} (#{mutant.occurrence})" }
    stages = results.group_by(&:last).map { |stage, list| "#{stage} #{list.size}" }.join(", ")
    STDERR.puts "#{results.size} changes (#{stages}), #{known.size} equivalent, #{open.size - missed.size} of #{open.size} others detected (#{(100.0 * (open.size - missed.size) / [open.size, 1].max).round(1)}%)"
    missed.empty? && wrong.empty?
  end
end

exit(IELRMutation.main(ARGV) ? 0 : 1) if $PROGRAM_NAME == __FILE__
