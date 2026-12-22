# frozen_string_literal: true

require "fileutils"
require "open3"
require "optparse"
require "tmpdir"
require_relative "grammar"
require_relative "worker"
require_relative "lib/inputs"
require_relative "lib/report"
require_relative "lib/verdict"

module IELRDifferential
  ARTIFACTS = IELRWorker::ARTIFACTS
  REPORTS = "states,itemsets,lookaheads,solved,rules,terms,verbose,ielr"
  # Grammars whose artifacts are in memory at the same time.
  BATCH = 500

  def self.capture(checkout, grammar, directory, timeout:, counterexamples: false)
    FileUtils.mkdir_p(File.dirname(directory))
    Dir.mkdir(directory)
    File.binwrite(File.join(directory, "grammar.y"), grammar)
    IELRWorker.run_alone(checkout, directory, timeout, counterexamples ? "all" : REPORTS)
    IELRWorker.artifacts(checkout, directory)
  end

  def self.differences(baseline, candidate)
    ARTIFACTS.select do |name|
      baseline.fetch(name) != candidate.fetch(name) ||
        (name == "status" && [baseline[name], candidate[name]].any? { |status| status == "timeout\n" || status.start_with?("signal ") })
    end
  end

  def self.command!(*command)
    output, status = Open3.capture2e(*command)
    raise "#{command.first} failed: #{output}" unless status.success?
    output.strip
  end

  def self.export(repository, revision, directory)
    commit = command!("git", "-C", repository, "rev-parse", "--verify", "--end-of-options", "#{revision}^{commit}")
    Dir.mkdir(directory)
    archive = "#{directory}.tar"
    command!("git", "-C", repository, "archive", "--format=tar", "--output=#{archive}", commit)
    command!("tar", "-xf", File.basename(archive), "-C", File.basename(directory), chdir: File.dirname(directory))
    File.unlink(archive)
    commit
  end

  # WORKTREE is the tracked files as they are. A copy of the index is used, because
  # `git stash create` locks and refreshes the index.
  def self.resolve(repository, revision)
    return revision unless revision == "WORKTREE"
    index = File.expand_path(command!("git", "-C", repository, "rev-parse", "--git-path", "index"), repository)
    commit = Dir.mktmpdir("ielr-index-") do |directory|
      copy = File.join(directory, "index")
      FileUtils.cp(index, copy)
      # Without this, `git stash create` of Git 2.50 fails when only the time of a file changed.
      Open3.capture3({ "GIT_INDEX_FILE" => copy }, "git", "-C", repository, "update-index", "-q", "--refresh")
      output, error, status = Open3.capture3({ "GIT_INDEX_FILE" => copy }, "git", "-C", repository, "stash", "create")
      raise "git stash create failed: #{error}" unless status.success?
      output.strip
    end
    commit.empty? ? "HEAD" : commit
  end

  # Reports which both revisions support. The report on IELR came after 0.8.0.
  def self.reports(checkouts)
    supported = checkouts.all? do |checkout|
      path = File.join(checkout, "lib/lrama/option_parser.rb")
      !File.exist?(path) || File.read(path, encoding: "UTF-8") =~ /VALID_REPORTS = .*\bielr\b/
    end
    supported ? REPORTS : REPORTS.sub(",ielr", "")
  end

  def self.generate(checkout, inputs, directories, **options)
    IELRVerify::Inputs.write(inputs, directories)
    IELRWorker.generate(checkout, directories, **options).values
  end

  Options = Struct.new(:refs, :paths, :count, :seed, :timeout, :limit, :type, :allow, :counterexamples, :markdown, :json) do
    def passing
      IELRVerify::Verdict::PASSING + allow
    end
  end

  # => Options, or nil after the help
  def self.parse(argv)
    options = Options.new([], IELRVerify::Inputs.default_paths, 250, 0, 30, 20_000, "ielr", [], false)
    parser = OptionParser.new
    parser.banner = "Usage: ruby spec/ielr/differential.rb BASE [TARGET=HEAD] [options]"
    parser.on("--count=N", Integer, "Number of random seeds, with two grammars each (default: 250)") { |value| options.count = value }
    parser.on("--seed=N", Integer, "First random seed (default: 0)") { |value| options.seed = value }
    parser.on("--timeout=SECONDS", Float, "Time limit per grammar (default: 30)") { |value| options.timeout = value }
    parser.on("--counterexamples", "Compare only text, with time-dependent counterexamples (--report=all)") { options.counterexamples = true }
    parser.on("--grammar=PATH", "Also compare this grammar (repeatable)") { |path| options.paths += [File.expand_path(path)] }
    parser.on("--allow=VERDICT,...", Array, "Verdicts which pass: #{IELRVerify::Verdict::ALLOWABLE.join(', ')}") { |value| options.allow += value }
    parser.on("--type=TYPE", %w[ielr lalr], "Parser type: ielr or lalr (default: ielr)") { |value| options.type = value }
    parser.on("--limit=N", Integer, "Number of canonical LR(1) states to give up at (default: 20000)") { |value| options.limit = value }
    parser.on("--report-md=FILE", "Write a Markdown report") { |path| options.markdown = path }
    parser.on("--report-json=FILE", "Write a JSON report") { |path| options.json = path }
    parser.on("-h", "--help") { puts parser; return }
    options.refs = parser.parse(argv)
    raise ArgumentError, parser.banner unless (1..2).include?(options.refs.length)
    unless options.count >= 0 && options.timeout > 0 && options.timeout.finite? && options.limit > 0
      raise ArgumentError, "count must be nonnegative, and timeout and limit must be positive"
    end
    unknown = options.allow - IELRVerify::Verdict::ALLOWABLE
    raise ArgumentError, "--allow does not accept #{unknown.join(', ')}" unless unknown.empty?
    options
  end

  def self.main(argv, repository: File.expand_path("../..", __dir__))
    options = parse(argv) or return 0
    directory = Dir.mktmpdir("lrama-ielr-")
    checkouts = %w[baseline candidate].map { |name| File.join(directory, name) }
    commits = [options.refs[0], options.refs[1] || "HEAD"].zip(checkouts).map { |ref, checkout| export(repository, resolve(repository, ref), checkout) }
    puts "Comparing #{commits.join(' -> ')}"
    puts "Artifacts: #{directory}"
    report = IELRVerify::Report.new("lrama-ielr-differential", { base: commits[0], target: commits[1], type: options.type }, IELRVerify::Verdict::NAMES)
    mismatches = failures = 0
    sources = IELRVerify::Inputs.sources(options.paths, options.count, options.seed)
    sources.each_with_index.each_slice(BATCH) do |batch|
      generate_both(batch, checkouts, directory, options).each do |input, base, target|
        failures += 1 if differences(base, target).empty? && base.fetch("status") != "exit 0\n"
        passed = options.counterexamples ? same_text?(input, base, target) : same_parser?(report, input, base, target, checkouts, commits, options)
        mismatches += 1 unless passed
      end
    end
    unless options.counterexamples
      report.write(options.markdown, options.json)
      puts report.summary
    end
    puts "#{sources.length} grammars, #{mismatches} differences, #{failures} matching nonzero exits"
    failed = options.counterexamples ? mismatches > 0 : !(report.counts.keys - options.passing).empty?
    failed ? 1 : 0
  rescue OptionParser::ParseError, ArgumentError, RuntimeError, SystemCallError => error
    warn "error: #{error.message}"
    2
  end

  # => [[input, artifacts of the base, artifacts of the target], ...]
  def self.generate_both(batch, checkouts, directory, options)
    reports = options.counterexamples ? "all" : reports(checkouts)
    inputs = batch.map { |source, _| IELRVerify::Inputs.prepare(source, options.type) }
    directories = batch.map { |source, index| File.join(directory, source.path ? "fixture-#{index}-#{source.name}" : source.name) }
    results = checkouts.zip(%w[baseline candidate]).map do |checkout, side|
      generate(checkout, inputs, directories.map { |path| File.join(path, side) }, timeout: options.timeout, reports: reports)
    end
    inputs.zip(*results)
  end

  def self.same_text?(input, base, target)
    changed = differences(base, target)
    puts "DIFF #{input.name}: #{changed.join(', ')}" unless changed.empty?
    changed.empty?
  end

  def self.same_parser?(report, input, base, target, checkouts, commits, options)
    entry = compare(report, input, base, target, checkouts, commits, options)
    puts IELRVerify::Report.line(entry) unless entry.verdict == "IDENTICAL" || options.allow.include?(entry.verdict)
    IELRVerify::Verdict::PASSING.include?(entry.verdict)
  end

  # Adds the verdict on one grammar to the report, with details when it does not pass or
  # when the change fixed it.
  def self.compare(report, input, base_artifacts, target_artifacts, checkouts, commits, options)
    reference = IELRVerify::Verdict.reference(input, options.limit)
    base = IELRVerify::Verdict.judge(input, reference, base_artifacts)
    same = base_artifacts["parser.c"] && %w[parser.c status].all? { |name| base_artifacts[name] == target_artifacts[name] }
    target = same ? base.dup.tap { |side| side.artifacts = target_artifacts } : IELRVerify::Verdict.judge(input, reference, target_artifacts)
    verdict, difference = IELRVerify::Verdict.compare(input, base, target)
    states = [base, target].map { |side| side.tables && side.tables.state_count }
    entry = IELRVerify::Entry.new(input.name, verdict, *states, reference.is_a?(String) ? nil : reference.states.size, nil,
                                  target.witness || base.witness, target.reason || base.reason)
    return report.add(entry) if options.passing.include?(verdict) && verdict != "FIXED"
    report.add(entry) do
      sides = [["BASE", checkouts[0], base], ["TARGET", checkouts[1], target]]
      selection = input.path ? "--count=0 --grammar=#{input.path}" : "--count=1 --seed=#{input.seed}"
      command = "ruby spec/ielr/differential.rb #{commits.join(' ')} #{selection} --type=#{options.type} --limit=#{options.limit}"
      IELRVerify::Detail.new(input, reference, sides, difference, command).to_s
    end
  end
end

exit IELRDifferential.main(ARGV) if $PROGRAM_NAME == __FILE__
