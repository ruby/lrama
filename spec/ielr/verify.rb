# frozen_string_literal: true

require_relative "differential"
require_relative "lib/corpus"

module IELRVerification
  STATUSES = %w[failed violated unproved proved].freeze

  def self.main(argv, repository: File.expand_path("../..", __dir__))
    count = nil
    seed = 0
    timeout = 30
    limit = 20_000
    type = "ielr"
    revision = "WORKTREE"
    bison = update = false
    markdown = json = nil
    options = OptionParser.new do |parser|
      parser.banner = "Usage: ruby spec/ielr/verify.rb [options] [GRAMMAR...]"
      parser.on("--rev=REV", "Revision to check (default: WORKTREE)") { |value| revision = value }
      parser.on("--count=N", Integer, "Number of random seeds, with two grammars each (default: 250, or 0 with GRAMMAR)") { |value| count = value }
      parser.on("--seed=N", Integer, "First random seed (default: 0)") { |value| seed = value }
      parser.on("--timeout=SECONDS", Float, "Time limit per grammar (default: 30)") { |value| timeout = value }
      parser.on("--type=TYPE", %w[ielr lalr], "Parser type: ielr or lalr (default: ielr)") { |value| type = value }
      parser.on("--limit=N", Integer, "Number of canonical LR(1) states to give up at (default: 20000)") { |value| limit = value }
      parser.on("--bison", "Show the number of states and the result of Bison, too") { bison = true }
      parser.on("--report-md=FILE", "Write a Markdown report") { |path| markdown = path }
      parser.on("--report-json=FILE", "Write a JSON report") { |path| json = path }
      parser.on("--update-corpus", "Write the results of the corpus to corpus.yml") { update = true }
      parser.on("-h", "--help") { puts parser; return 0 }
    end
    paths = options.parse(argv).map { |path| File.expand_path(path) }
    given = !paths.empty?
    count ||= given ? 0 : 250
    paths = IELRVerify::Inputs.default_paths unless given
    unless count >= 0 && timeout > 0 && timeout.finite? && limit > 0
      raise ArgumentError, "count must be nonnegative, and timeout and limit must be positive"
    end

    violated = false
    Dir.mktmpdir("lrama-ielr-") do |directory|
      checkout = File.join(directory, "checkout")
      commit = IELRDifferential.export(repository, IELRDifferential.resolve(repository, revision), checkout)
      if update
        File.write(IELRVerify::Corpus::PATH, IELRVerify::Corpus.to_yaml(IELRVerify::Corpus.measure(checkout, limit: limit, timeout: timeout)))
        return 0
      end
      puts "Checking #{commit}"
      report = IELRVerify::Report.new("lrama-ielr-verification", { revision: commit, type: type, seeds: "#{seed}...#{seed + count}" }, STATUSES)
      sources = IELRVerify::Inputs.sources(paths, count, seed)
      sources.each_slice(IELRDifferential::BATCH).with_index do |batch, number|
        inputs = batch.map { |source| IELRVerify::Inputs.prepare(source, type) }
        outputs = File.join(directory, "batch-#{number}")
        results = IELRDifferential.generate(checkout, inputs, inputs.map { |input| File.join(outputs, input.name) }, timeout: timeout)
        inputs.zip(results) do |input, artifacts|
          entry = check(report, input, artifacts, checkout: checkout, commit: commit, limit: limit, type: type, bison: bison)
          puts IELRVerify::Report.line(entry) if entry.verdict != "proved" || bison || (given && input.path)
        end
        FileUtils.rm_rf(outputs)
      end
      report.write(markdown, json)
      puts report.summary
      violated = report.counts.key?("violated") || report.counts.key?("failed")
    end
    violated ? 1 : 0
  rescue OptionParser::ParseError, ArgumentError, RuntimeError, SystemCallError => error
    warn "error: #{error.message}"
    2
  end

  def self.check(report, input, artifacts, checkout:, commit:, limit:, type:, bison:)
    reference = IELRVerify::Verdict.reference(input, limit)
    side = IELRVerify::Verdict.judge(input, reference, artifacts)
    entry = IELRVerify::Entry.new(input.name, side.status.to_s, nil, side.tables && side.tables.state_count,
                                  reference.is_a?(String) ? nil : reference.states.size, bison ? bison(input, reference) : nil,
                                  side.witness, side.reason)
    return report.add(entry) if %i[proved unproved].include?(side.status)
    report.add(entry) do
      selection = input.path || "--count=1 --seed=#{input.seed}"
      command = "ruby spec/ielr/verify.rb --rev=#{commit} #{selection} --type=#{type} --limit=#{limit}"
      IELRVerify::Detail.new(input, reference, [["Lrama", checkout, side]], nil, command).to_s
    end
  end

  # The verdict on Bison is only information, because Bison can differ and be correct.
  def self.bison(input, reference)
    # Bison runs only for grammars which GrammarReader knows, because some directives write files.
    return "-(unsupported)" unless input.grammar
    Dir.mktmpdir("ielr-bison-") do |directory|
      File.binwrite(File.join(directory, "grammar.y"), input.text)
      output, status = Open3.capture2e({ "LC_ALL" => "C" }, "bison", "-Wnone", "-o", "parser.c", "grammar.y", chdir: directory)
      path = File.join(directory, "parser.c")
      artifacts = { "parser.c" => File.file?(path) ? File.binread(path) : nil, "stderr" => output, "status" => "exit #{status.exitstatus}\n" }
      side = IELRVerify::Verdict.judge(input, reference, artifacts)
      "#{side.tables ? side.tables.state_count : '-'}(#{side.status})"
    end
  rescue Errno::ENOENT
    "-(not installed)"
  end
end

exit IELRVerification.main(ARGV) if $PROGRAM_NAME == __FILE__
