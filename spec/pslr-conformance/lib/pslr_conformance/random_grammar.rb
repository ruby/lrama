# frozen_string_literal: true

require_relative "exploration"

module PslrConformance
  # Random grammars with lexical declarations. The same seed always gives the same text.
  #
  # Tokens overlap often, because they come from a small pool over three letters. What may
  # follow a nonterminal often depends on what was read before it, so that merging states
  # matters. When a conflict is left, a rule which decides it is usually added, because
  # most grammars would be rejected otherwise.
  module RandomGrammar
    PATTERNS = %w[a b c aa ab ba bc abc aab a+ b+ [ab]+ [a-c]+ (ab)+ a*b ab? a(b|c) (a|b)c a(ba)* [ab]c* a.c [^a]b].freeze
    NAMES = %w[A B C D E F G].freeze
    ASSOCIATIVITY = %w[%left %right %nonassoc %precedence].freeze

    def self.generate(seed)
      random = Random.new(seed)
      loop do
        spec = attempt(random, seed) or next
        return spec
      end
    end

    # The grammar with a name such as `random-12` or `patterns-12`, as reports show it
    def self.named(name)
      kind, seed = name.match(/\A(random|patterns)-(\d+)\z/)&.captures
      raise ArgumentError, "a random grammar is named like random-12 or patterns-12" unless kind
      kind == "random" ? generate(Integer(seed, 10)) : patterns(Integer(seed, 10))
    end

    def self.attempt(random, seed)
      names = NAMES.first(3 + random.rand(5))
      lines = names.map { |n| "%token-pattern #{n} /#{PATTERNS.sample(random: random)}/" }
      layout = random.rand < 0.2
      lines << "%token-pattern YYLAYOUT_#{%w[X Y].sample(random: random)} /#{%w[_+ _ _(_|a)* c].sample(random: random)}/" if layout
      every = names + (layout ? [lines.last[/YYLAYOUT\w*/]] : [])
      sets = random.rand < 0.15 ? ["%symbol-set some #{names.sample(2, random: random).join(' ')}"] : []
      operands = every + (sets.empty? ? [] : %w[some])
      lines += sets
      random.rand(3).times { lines << rule(random, operands) }
      if random.rand < 0.3
        (1 + random.rand(2)).times { lines << "%lex-#{%w[tie tie no-tie].sample(random: random)} #{operands.sample(2, random: random).join(' ')}" }
      end
      lines << "%lex-no-tie yyall yyall" if random.rand < 0.1
      if random.rand < 0.4
        names.sample(1 + random.rand(3), random: random).each { |t| lines << "#{ASSOCIATIVITY.sample(random: random)} #{t}" }
      end
      grammar = rules(random, names)
      text = ->(extra) { [*lines, *extra, "%%", *grammar].join("\n") + "\n" }
      decide(random, text, "random-#{seed}")
    rescue Spec::Error, Canonical::TooLarge
      nil
    end

    def self.rule(random, operands)
      left, right = operands.sample(2, random: random)
      right = left if random.rand < 0.1
      operator = left == right ? %w[-s -~].sample(random: random) : Spec::OPERATORS.sample(random: random)
      "%lex-prec #{left} #{operator} #{right}"
    end

    # Adds rules for the conflicts which are left, up to a limit.
    def self.decide(random, text, name)
      extra = []
      give_up = random.rand < 0.15
      loop do
        spec = Spec.new(text.call(extra), name: name)
        rules = LexicalRules.new(spec)
        return if !useful?(spec) || open?(rules)
        canonical = Canonical.new(spec, limit: 250)
        return if canonical.endless? || canonical.stuck?
        conflict = Exploration.new(canonical).reading.keys.map(&:first).uniq.lazy.flat_map { |c| canonical.decision(c).conflicts }.first
        return spec if conflict.nil? || give_up
        rule = Array.new(8) { decision(random, conflict) }.find do |line|
          LexicalRules.new(Spec.new(text.call(extra + [line]))).contradictions.empty?
        end
        return spec if rule.nil? || extra.size > 12
        extra << rule
      end
    end

    # Whether the dissertation leaves the meaning of a declaration open
    def self.open?(rules)
      rules.self_pairs_from_sets.any? || rules.tie_disagreement? || rules.no_tie_contradicted?
    end

    def self.decision(random, conflict)
      pairs = conflict.current.combination(2).map { |a, b| [a, b, %w[<~ <- << <s]] } +
              conflict.shorter.product(conflict.current).reject { |a, b| a == b }.map { |a, b| [a, b, %w[-~ -~ -~ -< -s]] }
      left, right, operators = pairs.sample(random: random) || [conflict.current[0], conflict.current[0], %w[-~]]
      left, right = right, left if random.rand < 0.5
      "%lex-prec #{left} #{operators.sample(random: random)} #{right}"
    end

    def self.rules(random, names)
      nterms = Array.new(1 + random.rand(4)) { |i| "n#{i}" }
      start =
        if random.rand < 0.7
          x, y = [nterms.sample(random: random), nterms.sample(random: random)]
          t = Array.new(6) { names.sample(random: random) }
          list = ["#{t[0]} #{x} #{t[1]}", "#{t[2]} #{x} #{t[3]}", "#{t[2]} #{y} #{t[4]}", "#{t[0]} #{y} #{t[5]}"]
          list.first(2 + random.rand(3)).uniq
        else
          Array.new(1 + random.rand(3)) { rhs(random, names, nterms, 1 + random.rand(4)) }.uniq
        end
      ["s: #{start.join(' | ')};"] + nterms.map do |n|
        list = Array.new(1 + random.rand(3)) do
          body = rhs(random, names, nterms, random.rand(4))
          body = "%empty" if body.empty?
          random.rand < 0.1 ? "#{body} %prec #{names.sample(random: random)}" : body
        end
        "#{n}: #{list.uniq.join(' | ')};"
      end
    end

    def self.rhs(random, names, nterms, length)
      Array.new(length) { random.rand < 0.6 ? names.sample(random: random) : nterms.sample(random: random) }.join(" ")
    end

    # Three random patterns in one state, where rules decide every conflict. It checks the
    # reading of patterns more than the rest.
    def self.patterns(seed)
      random = Random.new(seed)
      loop do
        sources = Array.new(3) { |i| pattern(random, 3, NAMES.first(i)) }
        text = sources.each_with_index.map { |s, i| "%token-pattern #{NAMES[i]} /#{s}/\n" }.join +
               "%lex-prec yyall -~ yyall\n%lex-prec A <- B\n%lex-prec A <- C\n%lex-prec B <- C\n%%\ns: t | s t;\nt: A | B | C;\n"
        spec = Spec.new(text, name: "patterns-#{seed}")
        next if spec.tokens.any? { |t| Regex.nullable?(t.term) || t.term == Regex::EMPTY }
        begin
          Dfa.new(spec.tokens.map(&:term), limit: 40)
        rescue Dfa::TooLarge
          next
        end
        return spec
      end
    end

    ATOMS = ["a", "b", "c", "\\n", "\\t", "\\/", "\\*", "\\.", "\\[", "-", ".", "\\d", "\\w", "\\s", "\"", "'", "#", " ",
             "[a-c]", "[^a]", "[^a-c\\n]", "[\\]\\\\]", "[ab.*]", "[\\d_]", "[^\\w]", "[a-]", "[\\s,]"].freeze

    def self.pattern(random, depth, references)
      Array.new(1 + random.rand(2)) do
        Array.new(1 + random.rand(3)) do
          atom =
            if depth > 0 && random.rand < 0.3 then "(#{pattern(random, depth - 1, references)})"
            elsif references.any? && random.rand < 0.08 then "{#{references.sample(random: random)}}"
            else ATOMS.sample(random: random)
            end
          random.rand < 0.3 ? atom + %w[* + ?].sample(random: random) : atom
        end.join
      end.join("|")
    end

    # Every nonterminal derives a sentence and is used.
    def self.useful?(spec)
      productive = {}
      loop do
        size = productive.size
        spec.rules.each { |r| productive[r.lhs] = true if r.rhs.all? { |s| spec.terminal?(s) || productive[s] } }
        break if productive.size == size
      end
      reached = ["$accept"]
      reached.each { |n| spec.rules.each { |r| r.rhs.each { |s| reached << s unless spec.terminal?(s) || reached.include?(s) } if r.lhs == n } }
      (spec.nonterminals - productive.keys).empty? && (spec.nonterminals - reached).empty?
    end
  end
end
