# frozen_string_literal: true

require_relative "grammar_reader"

module IELRVerify
  # Removes alternatives, symbols and precedence one at a time while a property still holds.
  # The block gets grammars and returns the index of the first one which has the property.
  # It gets many at once, because starting Lrama takes longer than generating a parser.
  class Shrinker
    PREDEFINED = %w[error YYEOF YYUNDEF].freeze

    Source = Struct.new(:decls, :rules) do # rules: [[lhs, [symbols, prec]], ...]
      def to_y
        used = rules.flat_map { |_, (rhs, prec)| rhs + [prec] }.compact.uniq
        nts = rules.map(&:first).uniq
        lines = []
        terms = (used - nts).reject { |t| t.start_with?("'") || PREDEFINED.include?(t) }
        lines << "%token #{terms.join(' ')}" unless terms.empty?
        decls.each { |assoc, toks| lines << "#{assoc} #{toks.join(' ')}" unless toks.empty? }
        lines << "%%"
        nts.each do |n|
          alts = rules.select { |l, _| l == n }.map { |_, (rhs, prec)| (rhs.empty? ? "%empty" : rhs.join(" ")) + (prec ? " %prec #{prec}" : "") }
          lines << "#{n}: #{alts.join(' | ')};"
        end
        lines.join("\n") + "\n"
      end
    end

    def self.shrink(grammar_text, &still)
      source = parse(grammar_text)
      raise ArgumentError, "the property does not hold for the input" unless still.call([source.to_y])
      loop do
        smaller = candidates(source).select { |c| valid?(c) }
        index = smaller.empty? ? nil : still.call(smaller.map(&:to_y))
        return source.to_y unless index
        source = smaller[index]
      end
    end

    def self.parse(text)
      g = GrammarReader.read(text)
      assoc = { left: "%left", right: "%right", nonassoc: "%nonassoc", precedence: "%precedence" }
      decls = g.precedence.group_by { |_, (level, kind)| [level, kind] }.sort_by { |(l, _), _| l }
               .map { |(_, kind), toks| [assoc[kind], toks.map(&:first)] }
      rules = g.rules.drop(1).map do |r|
        implicit = r.rhs.reverse.find { |s| g.terms.include?(s) }
        prec = r.prec == implicit ? nil : r.prec
        [writable(r.lhs), [r.rhs.map { |s| writable(s) }, prec && writable(prec)]]
      end
      Source.new(decls, rules)
    end

    # Names of midrule actions and predefined tokens can not be written in a grammar.
    def self.writable(symbol)
      { "$end" => "YYEOF", "$undefined" => "YYUNDEF" }.fetch(symbol) { symbol.sub(/\A\$@/, "midrule") }
    end

    def self.candidates(s)
      list = s.rules.each_index.map { |i| Source.new(s.decls, s.rules[0...i] + s.rules[(i + 1)..-1]) }
      s.rules.each_with_index do |(lhs, (rhs, prec)), i|
        list << Source.new(s.decls, replace(s.rules, i, [lhs, [rhs, nil]])) if prec
        rhs.each_index { |k| list << Source.new(s.decls, replace(s.rules, i, [lhs, [rhs[0...k] + rhs[(k + 1)..-1], prec]])) }
      end
      s.decls.each_with_index { |(a, toks), i| toks.each { |t| list << Source.new(replace(s.decls, i, [a, toks - [t]]), s.rules) } }
      # inline a nonterminal with one alternative
      s.rules.group_by(&:first).each do |n, alts|
        next if alts.size > 1 || n == s.rules[0][0] || alts[0][1][0].include?(n)
        body = alts[0][1][0]
        list << Source.new(s.decls, (s.rules - alts).map { |l, (r, p)| [l, [r.flat_map { |x| x == n ? body : [x] }, p]] })
      end
      list
    end

    def self.replace(array, index, value)
      array.each_with_index.map { |x, i| i == index ? value : x }
    end

    def self.valid?(source)
      return false if source.rules.empty?
      g = GrammarReader.read(source.to_y)
      g.useful? && !g.cyclic? && !g.hidden_left_recursion?
    rescue ArgumentError
      false
    end
  end
end
