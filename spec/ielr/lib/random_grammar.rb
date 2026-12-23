# frozen_string_literal: true

require_relative "grammar_reader"

module IELRVerify
  # Random grammars in the syntax which Bison and Lrama share. The same seed always gives
  # the same grammar. Useless symbols, cycles and hidden left recursion are generated again.
  module RandomGrammar
    TERMS = %w[a b c d e].freeze

    def self.generate(seed)
      rng = Random.new(seed)
      loop do
        text = attempt(rng)
        grammar = GrammarReader.read(text)
        return text if grammar.useful? && !grammar.cyclic? && !grammar.hidden_left_recursion?
      end
    end

    def self.attempt(rng)
      nts = Array.new(2 + rng.rand(5)) { |i| "n#{i}" }
      terms = TERMS.first(3 + rng.rand(3))
      lines = ["%token #{TERMS.join(' ')}"]
      if rng.rand < 0.5
        terms.shuffle(random: rng).first(1 + rng.rand(3)).each do |t|
          lines << "#{%w[%left %right %nonassoc %precedence][rng.rand(4)]} #{t}"
        end
      end
      lines << "%%"
      if rng.rand < 0.6 # what follows the same nonterminals depends on the first token
        x = nts.sample(random: rng)
        y = nts.sample(random: rng)
        t = terms.shuffle(random: rng)
        lines << "s: #{t[0]} #{x} #{t[1]} | #{t[0]} #{y} #{t[2]} | #{t[1]} #{x} #{t[2]} | #{t[1]} #{y} #{t[1]};"
      else
        lines << "s: " + Array.new(1 + rng.rand(3)) { rhs(rng, terms, nts, 1 + rng.rand(4)) }.join(" | ") + ";"
      end
      nts.each do |nt|
        alternatives = Array.new(1 + rng.rand(3)) do
          body = rhs(rng, terms, nts, rng.rand(4))
          body = "%empty" if body.empty?
          body += " %prec #{terms.sample(random: rng)}" if rng.rand < 0.15
          body
        end
        lines << "#{nt}: #{alternatives.join(' | ')};"
      end
      lines.join("\n") + "\n"
    end

    def self.rhs(rng, terms, nts, length)
      Array.new(length) { rng.rand < 0.5 ? terms.sample(random: rng) : nts.sample(random: rng) }.join(" ")
    end
  end
end
