# frozen_string_literal: true

require_relative "coverage"
require_relative "model"
require_relative "suite"

module PslrConformance
  # Checks the checks: that no requirement was forgotten, that the reference is right, and
  # that every requirement has a check which notices when it does not hold.
  class Selftest
    Detection = Struct.new(:mutant, :requirement, :checks, :grammars)

    attr_reader :errors, :detections, :numbers

    def initialize(random: 100, patterns: 50, seed: 0, output: $stdout)
      @random = random
      @patterns = patterns
      @seed = seed
      @output = output
      @cases = Cases.all
      @catalog = Catalog.new
      @errors = []
      @numbers = {}
    end

    def run
      step("ledgers fit together") { ledgers }
      step("grammars reach all cases of the definitions") { coverage }
      step("reference agrees with handwritten results") { reference }
      step("two ways to compute the reference agree") { agreement }
      step("sample generator passes") { sample }
      step("checks notice the mutants") { mutants }
      step("checks without LAC allow late errors only after merging or %nonassoc") { without_lac }
      @errors.empty?
    end

    # The mutations which the code knows, as written in `mutated?(:name)` and in lists
    def self.known_mutations
      sources = %w[model table_machine].map { |n| File.read(File.join(__dir__, "#{n}.rb")) }.join
      names = sources.scan(/mutated\?\(:(\w+)\)/) + sources.scan(/@mutation [!=]= :(\w+)|mutation [!=]= :(\w+)/)
      lists = sources.scan(/%i\[([\w ]+)\]\.include\?\(@mutation\)/).flat_map { |(l)| l.split }
      halves = Model::WITHOUT_IDENTITY.keys + Model::WITHOUT_LENGTH.keys
      (names.flatten.compact + lists + halves.map(&:to_s)).uniq
    end

    private

    def step(name)
      before = @errors.size
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      detail = yield
      seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(1)
      new = @errors.drop(before)
      @output.puts "#{new.empty? ? 'pass' : 'FAIL'} #{name}: #{detail} (#{seconds}s)"
      new.first(20).each { |e| @output.puts "       #{e}" }
    end

    def ledgers
      @errors.concat(@catalog.gaps(@cases, Selftest.known_mutations))
      @numbers.update(clauses: @catalog.clauses.size, requirements: @catalog.requirements.size, checks: @catalog.checks.size,
                      grammars: @cases.size, mutants: @catalog.mutants.size)
      "#{@catalog.clauses.size} clauses, #{@catalog.requirements.size} requirements, #{@catalog.checks.size} checks, " \
        "#{@cases.size} grammars, #{@catalog.mutants.size} mutants"
    end

    def coverage
      found = Coverage.new(@cases)
      total = Coverage::ALL.values.flatten.size
      found.missing.each { |point| @errors << "no fixed grammar reaches: #{point}" }
      @numbers.update(points: total, golden: @cases.sum { |c| c.golden.size })
      "#{total - found.missing.size} of #{total}"
    end

    def reference
      @cases.each { |c| Cases.verify_reference(c).each { |e| @errors << "#{c.name}: #{e}" } }
      "#{@cases.sum { |c| c.golden.size }} inputs"
    end

    # The regexp engine of Ruby with a comparison of all matches, against the automaton
    # which keeps a finite state
    def agreement
      specs = @cases.map(&:spec) + (0...@patterns).map { |i| RandomGrammar.patterns(@seed + i) } + (0...@random).map { |i| RandomGrammar.generate(@seed + i) }
      count = 0
      specs.each do |spec|
        next if spec.tokens.any? { |t| Regex.nullable?(t.term) }
        names = spec.tokens.map(&:name)
        oracle = ScannerOracle.new(spec)
        decision = oracle.decision(names)
        Inputs.new(nil, spec: spec).short(300).drop(1).each do |input|
          count += 1
          one = oracle.select(input, names)
          two = follow(decision, input)
          @errors << "#{spec.name}: #{input.inspect} gives #{one.to_a.inspect} and #{two.to_a.inspect}" unless one.to_a == two.to_a
        end
      end
      "#{specs.size} grammars, #{count} inputs"
    end

    def follow(decision, input)
      state = ScannerOracle::Decision::START
      length = 0
      input.each_byte.with_index do |byte, i|
        step = decision.step(state, byte) or break
        state = step.state
        length = i + 1 if step.updated
      end
      case state[2]
      when :none then ScannerOracle::NONE
      when :conflict then ScannerOracle::CONFLICT
      else ScannerOracle::Selection.new(:match, state[2], length)
      end
    end

    def sample
      suite = Suite.new(Adapters::Sample.new, catalog: @catalog)
      @cases.each { |c| suite.add(c) }
      randoms = (0...@random).map { |i| RandomGrammar.generate(@seed + i) } + (0...@patterns).map { |i| RandomGrammar.patterns(@seed + i) }
      randoms.each { |spec| suite.add(Cases::Case.new(spec.name, spec, [], nil, nil, []), limit: 300) }
      suite.failures.each { |f| @errors << "#{f.grammar}: #{f.check}: #{f.message}" }
      suite.verdicts.reject { |v| v.status == :pass }.each { |v| @errors << "#{v.requirement} does not pass: #{v.reason}" }
      "#{suite.entries.size} grammars"
    end

    # The sample generator reduces by default in every state. Without LAC, its errors are
    # late in all grammars, but the checks may accept that only in some of them.
    def without_lac
      suite = Suite.new(Adapters::Sample.new(mutation: :no_lac), catalog: @catalog, lac: false)
      specs = (0...@random).map { |i| RandomGrammar.generate(@seed + i) }
      specs.each { |spec| suite.add(Cases::Case.new(spec.name, spec, [], nil, nil, []), limit: 300) }
      noticed, accepted = suite.entries.partition { |e| suite.failures([e]).any? }
      @errors << "late errors are never noticed" if noticed.empty?
      kinds = suite.failures.map(&:check).uniq - %i[error canonical]
      @errors << "other checks fail: #{kinds.join(', ')}" if kinds.any?
      "noticed in #{noticed.size} of #{noticed.size + accepted.size} grammars"
    end

    # For each requirement of a mutant, the grammars and checks of that requirement alone
    # must notice it.
    def mutants
      @detections = []
      @catalog.mutants.each do |id, mutant|
        needed = @cases.select { |c| (c.requirements & mutant["requirements"]).any? }
        suite = Suite.new(Adapters::Sample.new(mutation: id.to_sym), catalog: @catalog)
        needed.each { |c| suite.add(c) }
        mutant["requirements"].each do |requirement|
          mine = suite.entries.select { |e| e.requirements.include?(requirement) }
          found = suite.failures(mine).select { |f| @catalog.checks_of(requirement).include?(f.check) }
          @detections << Detection.new(id, requirement, found.map(&:check).uniq, found.map(&:grammar).uniq)
          @errors << "the checks of #{requirement} do not notice the mutant #{id} (#{mutant['text']})" if found.empty?
        end
      rescue StandardError => e
        @errors << "#{id}: #{e.class}: #{e.message} at #{e.backtrace[0]}"
      end
      noticed = @detections.count { |d| d.checks.any? }
      "#{noticed} of #{@detections.size} pairs of a requirement and a mutant"
    end
  end
end
