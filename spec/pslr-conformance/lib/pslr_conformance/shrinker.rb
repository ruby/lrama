# frozen_string_literal: true

require_relative "random_grammar"

module PslrConformance
  # Makes a grammar smaller while the block still says that the problem is there.
  class Shrinker
    def initialize(spec, &problem)
      @name = spec.name
      @problem = problem
      @head, body = spec.text.gsub(%r{^//.*\n}, "").split(/^%%\n/, 2)
      @declarations = @head.lines.map(&:chomp).reject(&:empty?)
      @rules = body.split(";").map(&:strip).reject(&:empty?).map do |rule|
        lhs, rhs = rule.split(":", 2)
        [lhs.strip, rhs.split("|").map(&:strip)]
      end
    end

    # => [Spec, number of grammars tried]
    def run
      count = 0
      parts = [@declarations, @rules]
      loop do
        smaller = candidates(parts).find do |candidate|
          count += 1
          spec = build(candidate)
          spec && @problem.call(spec)
        end
        return [build(parts), count] unless smaller
        parts = smaller
      end
    end

    private

    def candidates(parts)
      declarations, rules = parts
      without = ->(list, i) { list[0...i] + list[(i + 1)..-1] }
      Enumerator.new do |yielder|
        rules.each_index { |i| yielder << [declarations, without.call(rules, i)] if i > 0 }
        rules.each_with_index do |(lhs, alternatives), i|
          alternatives.each_index do |j|
            yielder << [declarations, rules.dup.tap { |r| r[i] = [lhs, without.call(alternatives, j)] }] if alternatives.size > 1
          end
        end
        declarations.each_index { |i| yielder << [without.call(declarations, i), rules] }
        rules.each_with_index do |(lhs, alternatives), i|
          alternatives.each_with_index do |alternative, j|
            next if alternative == "%empty" # It can not get smaller.
            symbols = alternative.split
            symbols.each_index do |k|
              shorter = without.call(symbols, k)
              shorter = ["%empty"] if shorter.empty?
              yielder << [declarations, rules.dup.tap { |r| r[i] = [lhs, alternatives.dup.tap { |a| a[j] = shorter.join(" ") }] }]
            end
          end
        end
      end
    end

    # nil when the text is no grammar any more
    def build(parts)
      text = "#{parts[0].join("\n")}\n%%\n#{parts[1].map { |lhs, list| "#{lhs}: #{list.join(' | ')};" }.join("\n")}\n"
      spec = Spec.new(text, name: @name)
      return unless RandomGrammar.useful?(spec)
      canonical = Canonical.new(spec, limit: 500)
      canonical.endless? || canonical.stuck? ? nil : spec
    rescue Spec::Error, Regex::Error, Canonical::TooLarge, NoMethodError
      nil
    end
  end
end
