# frozen_string_literal: true

require_relative "differential"
require_relative "lib/shrinker"

module IELRShrink
  def self.main(argv, repository: File.expand_path("../..", __dir__))
    base = nil
    revision = "WORKTREE"
    property = nil
    type = "ielr"
    limit = 20_000
    timeout = 30
    options = OptionParser.new do |parser|
      parser.banner = "Usage: ruby spec/ielr/shrink.rb GRAMMAR --until=violated|changed [options]"
      parser.on("--until=PROPERTY", %w[violated changed], "violated: --rev generates a wrong parser",
                "changed: the parsers of --base and --rev are not isomorphic") { |value| property = value }
      parser.on("--base=REV", "Revision before the change") { |value| base = value }
      parser.on("--rev=REV", "Revision to check (default: WORKTREE)") { |value| revision = value }
      parser.on("--type=TYPE", %w[ielr lalr], "Parser type: ielr or lalr (default: ielr)") { |value| type = value }
      parser.on("--limit=N", Integer, "Number of canonical LR(1) states to give up at (default: 20000)") { |value| limit = value }
      parser.on("--timeout=SECONDS", Float, "Time limit per grammar (default: 30)") { |value| timeout = value }
      parser.on("-h", "--help") { puts parser; return 0 }
    end
    paths = options.parse(argv)
    raise ArgumentError, options.banner unless paths.size == 1 && property
    raise ArgumentError, "--until=changed needs --base" if property == "changed" && base.nil?

    Dir.mktmpdir("lrama-ielr-") do |directory|
      revisions = property == "changed" ? [base, revision] : [revision]
      checkouts = revisions.each_with_index.map do |name, index|
        File.join(directory, "checkout-#{index}").tap { |path| IELRDifferential.export(repository, IELRDifferential.resolve(repository, name), path) }
      end
      source = IELRVerify::Inputs.prepare(IELRVerify::Inputs.sources([File.expand_path(paths[0])], 0, 0)[0], type)
      raise ArgumentError, source.error unless source.grammar
      round = 0
      puts(IELRVerify::Shrinker.shrink(source.text) do |texts|
        round += 1
        warn "round #{round}: #{texts.size} candidates"
        inputs = texts.map { |text| IELRVerify::Inputs.prepare(IELRVerify::Input.new("candidate", nil, nil, text), type) }
        outputs = File.join(directory, "round-#{round}")
        results = checkouts.each_with_index.map do |checkout, side|
          directories = inputs.each_index.map { |index| File.join(outputs, "#{side}-#{index}") }
          IELRDifferential.generate(checkout, inputs, directories, timeout: timeout)
        end
        FileUtils.rm_rf(outputs)
        inputs.each_index.find { |index| holds?(inputs[index], results.map { |artifacts| artifacts[index] }, limit) }
      end)
    end
    0
  rescue OptionParser::ParseError, ArgumentError, RuntimeError, SystemCallError => error
    warn "error: #{error.message}"
    2
  end

  # Violated with one version, and changed with two.
  def self.holds?(input, artifacts, limit)
    reference = IELRVerify::Verdict.reference(input, limit)
    sides = artifacts.map { |files| IELRVerify::Verdict.judge(input, reference, files) }
    return sides[0].status == :violated if sides.size == 1
    sides.all?(&:tables) && !IELRVerify::Isomorphism.new(input.grammar, *sides.map(&:tables)).same?
  end
end

exit IELRShrink.main(ARGV) if $PROGRAM_NAME == __FILE__
