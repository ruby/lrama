# frozen_string_literal: true

require_relative "c_tables"
require_relative "isomorphism"
require_relative "product_check"
require_relative "reference"
require_relative "witness"

module IELRVerify
  # Whether one version generates a correct parser: :proved, :violated, :unproved or :failed.
  Side = Struct.new(:status, :artifacts, :tables, :reason, :witness, :violation) do
    def broken?
      %i[failed violated].include?(status)
    end

    # How often a timeout or a signal happens depends on the machine.
    def inconclusive?
      artifacts["status"] == "timeout\n" || artifacts["status"].start_with?("signal ")
    end
  end

  module Verdict
    NAMES = %w[REGRESSION STILL_BROKEN CHANGED_UNPROVED CHANGED_PROVED RENUMBERED FIXED TEXT_ONLY MATCHED_FAILURE IDENTICAL].freeze
    PASSING = %w[IDENTICAL MATCHED_FAILURE].freeze
    ALLOWABLE = %w[CHANGED_PROVED RENUMBERED FIXED TEXT_ONLY].freeze

    # Canonical LR(1) of the grammar, or the reason why there is none.
    def self.reference(input, limit)
      return input.error unless input.grammar
      return "unit rules are eliminated" if input.grammar.unit_rules_eliminated?
      Reference.new(input.grammar, limit: limit)
    rescue Reference::TooLarge => error
      error.message
    end

    def self.judge(input, reference, artifacts)
      unless artifacts["status"] == "exit 0\n" && artifacts["parser.c"]
        return Side.new(:failed, artifacts, nil, "#{artifacts['status'].strip}: #{artifacts['stderr'].to_s.lines.first}".strip)
      end
      return Side.new(:unproved, artifacts, nil, reference) unless input.grammar
      tables = CTables.new(artifacts["parser.c"], input.grammar)
      return Side.new(:unproved, artifacts, tables, reference) if reference.is_a?(String)
      check = ProductCheck.new(reference, tables)
      unless check.equivalent?
        witness = Witness.find(reference, tables, check.violations)
        return Side.new(:violated, artifacts, tables, describe(witness), witness, check.violations.min_by { |v| v.path.size })
      end
      if input.grammar.cyclic? || input.grammar.hidden_left_recursion?
        return Side.new(:unproved, artifacts, tables, "reductions may not end (cycle or hidden left recursion)")
      end
      Side.new(:proved, artifacts, tables)
    rescue CTables::Broken => error
      Side.new(:failed, artifacts, nil, "broken tables: #{error.message}")
    end

    def self.describe(witness)
      return "no witness found" unless witness
      "witness: #{witness.empty? ? '(empty input)' : witness.join(' ')}"
    end

    # The first condition which holds decides.
    # => [verdict, first difference of the automata if they are not isomorphic]
    def self.compare(input, base, target)
      return [compare_broken(base, target), nil] if base.broken? || target.broken?
      return ["IDENTICAL", nil] if base.artifacts == target.artifacts
      return ["CHANGED_UNPROVED", nil] unless input.grammar
      isomorphism = Isomorphism.new(input.grammar, base.tables, target.tables)
      return [isomorphism.renumbered? ? "RENUMBERED" : "TEXT_ONLY", nil] if isomorphism.same?
      [target.status == :proved ? "CHANGED_PROVED" : "CHANGED_UNPROVED", isomorphism.difference]
    end

    def self.compare_broken(base, target)
      statuses = [base.status, target.status]
      return both_failed(base, target) if statuses == [:failed, :failed]
      return "STILL_BROKEN" if statuses == [:violated, :violated]
      return "REGRESSION" if target.broken?
      target.status == :proved ? "FIXED" : "CHANGED_UNPROVED"
    end
    private_class_method :compare_broken

    # Two timeouts or signals do not count as the same result. Without any parser only the
    # messages can differ. A changed parser whose tables can not be read must not pass,
    # because nobody knows what the change does.
    def self.both_failed(base, target)
      return "REGRESSION" if base.inconclusive? || target.inconclusive?
      return "MATCHED_FAILURE" if base.artifacts == target.artifacts
      [base, target].any? { |side| side.artifacts["status"] == "exit 0\n" } ? "STILL_BROKEN" : "TEXT_ONLY"
    end
    private_class_method :both_failed
  end
end
