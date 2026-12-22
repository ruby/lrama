# frozen_string_literal: true

require_relative "enumerator"
require_relative "simulator"

module IELRVerify
  # Looks for a sentence on which the parser really differs from the reference. A
  # violation of ProductCheck may be out of reach, because resolved conflicts can make
  # its state and token never meet. In that case nil is returned.
  class Witness
    def self.find(reference, parser, violations, maxlen: 6)
      new(reference, parser).find(violations, maxlen)
    end

    def initialize(reference, parser)
      @grammar = reference.grammar
      @reference = Simulator.new(ReferenceMachine.new(reference), @grammar)
      @parser = Simulator.new(parser, @grammar)
      @machines = [ReferenceMachine.new(reference), parser]
    end

    def find(violations, maxlen)
      violations.sort_by { |v| v.path.size }.each do |v|
        prefix = v.path.flat_map { |s| shortest[s] || [s] }
        completions(prefix, v.term).each { |s| return s unless Simulator.same?(@reference.parse(s), @parser.parse(s)) }
      end
      found = Enumerator.new(@grammar, @machines, maxlen).differences[1]
      found && found - ["$end"]
    end

    private

    # The prefix followed by the token and by up to three more tokens.
    def completions(prefix, term)
      return [prefix] if term == "$end"
      return [] unless @grammar.terms.include?(term)
      tails = [[]]
      list = []
      4.times do
        list.concat(tails.map { |t| prefix + [term] + t })
        break if tails.size > 300
        tails = tails.flat_map { |t| (@grammar.terms - ["$end", "error", "$undefined"]).map { |x| t + [x] } }
      end
      list
    end

    # { nonterminal => its shortest sentence }
    def shortest
      @shortest ||= begin
        best = {}
        loop do
          changed = false
          @grammar.productive_rules.each do |r|
            parts = r.rhs.map { |s| @grammar.nterms.include?(s) ? best[s] : [s] }
            next if parts.any?(&:nil?)
            sentence = parts.flatten
            next if best[r.lhs] && best[r.lhs].size <= sentence.size
            best[r.lhs] = sentence
            changed = true
          end
          break best unless changed
        end
      end
    end
  end
end
