# frozen_string_literal: true

require_relative "cases"
require_relative "catalog"
require_relative "random_grammar"

module PslrConformance
  # Runs the checks on a generator and says which requirements hold.
  class Suite
    Entry = Struct.new(:name, :spec, :requirements, :results)
    # status is :pass, :fail, :unknown (some check had nothing to look at) or :excluded
    Verdict = Struct.new(:requirement, :status, :grammars, :reason)

    attr_reader :entries, :catalog

    # Requirements which only an exploratory parse can meet
    LAC = %w[ERR-05 ERR-06 ERR-07].freeze

    # `except` lists requirements which are out of scope for this generator on purpose.
    def initialize(adapter, catalog: Catalog.new, limit: 1500, except: [], lac: true)
      @adapter = adapter
      @catalog = catalog
      @limit = limit
      @lac = lac
      @except = lac ? except : except | LAC
      @entries = []
    end

    # => the entry, which is also kept
    def add(one, limit: @limit)
      canonical = Canonical.new(one.spec)
      product = @adapter.generate(one.spec)
      checker = Checker.new(one.spec, product, limit: limit, states: one.states, canonical: canonical, lac: @lac, inputs: one.golden.map(&:first))
      results = checker.results
      if product.status == :ok && checker.expected_verdict != :reject && !excluded_checks.include?(:canonical)
        results[:canonical] = without_merging(one.spec, canonical)
      end
      excluded_checks.each { |c| results.delete(c) }
      @entries << Entry.new(one.name, one.spec, one.requirements, results)
      yield @entries.last if block_given?
      @entries.last
    end

    def failures(entries = @entries)
      entries.flat_map { |e| e.results.values.grep(Array).flatten }
    end

    def verdicts
      @catalog.requirements.keys.map { |id| verdict(id) }
    end

    # A generator conforms when all requirements hold and no other grammar fails either. A
    # failure of a random grammar alone means that a requirement or a grammar is missing.
    def conforms?
      failures.empty? && verdicts.all? { |v| %i[pass excluded].include?(v.status) }
    end

    private

    # Checks which only requirements out of scope need
    def excluded_checks
      @excluded_checks ||= @catalog.checks.keys.map(&:to_sym) - (@catalog.requirements.keys - @except).flat_map { |id| @catalog.checks_of(id) }
    end

    def without_merging(spec, canonical)
      return "merging can not be switched off" unless @adapter.canonical?
      product = @adapter.generate(spec, canonical: true)
      return [Checker::Failure.new(:canonical, spec.name, "no tables without merging (#{product.status})")] unless product.status == :ok
      checker = Checker.new(spec, product, canonical: canonical, merged: false, lac: @lac, limit: @limit / 5)
      checker.failures.map { |f| Checker::Failure.new(:canonical, spec.name, "#{f.check}: #{f.message}") }
    end

    def verdict(id)
      mine = @entries.select { |e| e.requirements.include?(id) }
      return Verdict.new(id, :excluded, [], "out of scope for this generator") if @except.include?(id)
      results = mine.flat_map { |e| @catalog.checks_of(id).map { |c| e.results[c] } }
      failed = results.grep(Array).flatten
      return Verdict.new(id, :fail, mine.map(&:name), failed.first.message) if failed.any?
      # A check may be impossible for one grammar, but not for all of them.
      blind = @catalog.checks_of(id).reject { |c| mine.any? { |e| e.results[c].is_a?(Array) } }
      reason = blind.map { |c| "#{c}: #{mine.map { |e| e.results[c] }.compact.first || 'no grammar'}" }.join(", ")
      Verdict.new(id, mine.empty? || blind.any? ? :unknown : :pass, mine.map(&:name), reason)
    end
  end
end
