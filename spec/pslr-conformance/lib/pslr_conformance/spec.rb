# frozen_string_literal: true

require_relative "regex"

module PslrConformance
  # `source` is nil for a token which was declared without a pattern.
  Token = Struct.new(:name, :source, :term) do
    def layout?
      name.start_with?("YYLAYOUT")
    end
  end

  Rule = Struct.new(:index, :lhs, :rhs, :prec) do
    def to_s
      "#{lhs}: #{rhs.empty? ? '%empty' : rhs.join(' ')}"
    end
  end

  # A grammar with lexical declarations, read from the common subset of the notation of
  # the dissertation and of Lrama. It never uses the front end of the generator under
  # test. Rule 0 is always `$accept: START $end`.
  class Spec
    class Error < StandardError; end

    END_TOKEN = "$end"
    OPERATORS = %w[<~ <- -~ << -< <s -s].freeze
    ASSOCIATIVITY = { "%left" => :left, "%right" => :right, "%nonassoc" => :nonassoc, "%precedence" => :precedence }.freeze

    LEXEME = %r{
      (?<space>\s+|//[^\n]*|/\*.*?\*/) | (?<mark>%%) | (?<directive>%[a-z][a-z-]*) |
      (?<operator><~|<-|-~|<<|-<|<s\b|-s\b) | (?<char>'(?:\\.|[^'\\])') | (?<string>"(?:\\.|[^"\\])*") |
      (?<name>[A-Za-z_][\w.]*) | (?<punct>[:|;])
    }mx
    PATTERN = %r{/((?:\\.|\[(?:\\.|[^\]\\])*\]|[^/\\\n])+)/}

    attr_reader :name, :text, :notes, :tokens, :nonterminals, :rules, :precedence, :prec_declarations,
                :symbol_sets, :tie_declarations

    def initialize(text, name: "spec")
      @text = text
      @name = name
      # Lines like `//! key: value` before the grammar carry the expectations of a case.
      @notes = text.scan(%r{^//!\s*([\w-]+):\s*(.*?)\s*$}).group_by(&:first).map { |k, list| [k, list.map(&:last)] }.to_h
      @tokens = []
      @precedence = {}
      @prec_declarations = []
      @symbol_sets = {}
      @tie_declarations = []
      @queue = lex(text)
      read_declarations
      read_rules
      @index = @tokens.each_with_index.map { |t, i| [t.name, i] }.to_h
    end

    # Terminals in a fixed order. `$end` has no pattern.
    def terminals
      @terminals ||= [END_TOKEN] + @tokens.map(&:name)
    end

    def token_index(name)
      @index[name]
    end

    def layout_names
      @layout_names ||= @tokens.select(&:layout?).map(&:name)
    end

    def terminal?(symbol)
      symbol == END_TOKEN || @index.key?(symbol)
    end

    # The values of the named tokens on the right side of a rule. A literal has no action
    # which could make a value.
    def token_values(rule, values)
      @rules[rule].rhs.zip(values).select { |symbol, _| terminal?(symbol) && !symbol.start_with?("'") }.map(&:last)
    end

    def dfa
      @dfa ||= Dfa.new(@tokens.map(&:term))
    end

    # The tokens which an operand of a lexical declaration stands for.
    def expand(operand)
      return @tokens.map(&:name) if operand == "yyall"
      return @symbol_sets[operand].flat_map { |o| expand(o) }.uniq if @symbol_sets.key?(operand)
      raise Error, "unknown token #{operand}" unless @index.key?(operand)
      [operand]
    end

    # For programs in other languages. `rules` leaves out rule 0, `prec` is null when the rule
    # has no precedence, and `pattern` is null when the token has none. `text` is the grammar
    # as it was written.
    def to_h
      { "name" => @name, "start" => @rules[0].rhs[0],
        "tokens" => @tokens.map { |t| { "name" => t.name, "pattern" => t.source, "layout" => t.layout? } },
        "rules" => @rules.drop(1).map { |r| { "number" => r.index, "lhs" => r.lhs, "rhs" => r.rhs, "prec" => r.prec } },
        "precedence" => @precedence.group_by { |_, (level, _)| level }.sort.map { |_, list| [list[0][1][1].to_s, list.map(&:first)] },
        "symbol_sets" => @symbol_sets, "lex_prec" => @prec_declarations,
        "lex_tie" => @tie_declarations.select { |k, _| k == :tie }.map(&:last),
        "lex_no_tie" => @tie_declarations.select { |k, _| k == :no_tie }.map(&:last), "text" => @text }
    end

    private

    def lex(text)
      list = []
      pos = 0
      pattern = false
      while pos < text.size
        if pattern && text[pos] == "/" && !text[pos, 2].match?(%r{/\*})
          m = match_at(PATTERN, text, pos, "bad pattern:")
          list << [:pattern, m[1]]
          pos = m.end(0)
          pattern = false
          next
        end
        m = match_at(LEXEME, text, pos, "cannot read")
        pos = m.end(0)
        kind = m.names.find { |n| m[n] }.to_sym
        next if kind == :space
        directive = m[0] if %i[directive mark].include?(kind)
        @directive = directive if directive
        pattern = kind == :name && @directive == "%token-pattern"
        list << [kind, m[0]]
      end
      list
    end

    def match_at(regexp, text, pos, message)
      m = regexp.match(text, pos)
      return m if m && m.begin(0) == pos
      raise Error, "#{message} #{text[pos, 20].inspect}"
    end

    def add_token(name, source)
      raise Error, "duplicate token #{name}" if @tokens.any? { |t| t.name == name }
      named = @tokens.map { |t| [t.name, t.term] }.to_h
      @tokens << Token.new(name, source, source ? Regex::Parser.new(source, named).parse : Regex::EMPTY)
    end

    def literal(text)
      return if @tokens.any? { |t| t.name == text }
      char = text[1..-2]
      add_token(text, char.size == 1 && char =~ /[^\w\s<>=;:,'"~`!@#%&]/ ? "\\#{char}" : char)
    end

    def read_declarations
      @level = 0
      until @queue.first.nil? || @queue.first[0] == :mark
        _, directive = @queue.shift
        args = []
        args << @queue.shift while @queue.first && !%i[directive mark].include?(@queue.first[0])
        declare(directive, args)
      end
      @queue.shift
    end

    def declare(directive, args)
      words = args.map(&:last)
      case directive
      when "%token-pattern"
        args.each_with_index do |(kind, text), i|
          add_token(args[i - 1][1], text) if kind == :pattern
        end
      when "%token" then words.each { |w| add_token(w, nil) }
      when *ASSOCIATIVITY.keys
        @level += 1
        words.each { |w| @precedence[w] = [@level, ASSOCIATIVITY[directive]] }
      when "%start" then @start = words[0]
      when "%symbol-set" then @symbol_sets[words[0]] = words.drop(1)
      when "%lex-prec" then declare_precedence(words)
      when "%lex-tie" then @tie_declarations << [:tie, words]
      when "%lex-no-tie" then @tie_declarations << [:no_tie, words]
      else raise Error, "unsupported directive #{directive}"
      end
    end

    def declare_precedence(words)
      words.each_cons(3).with_index do |(left, operator, right), i|
        next if i.odd?
        raise Error, "bad operator #{operator}" unless OPERATORS.include?(operator)
        @prec_declarations << [left, operator, right]
      end
    end

    def read_rules
      raw = []
      until @queue.empty? || @queue.first[0] == :mark
        _, lhs = @queue.shift
        raise Error, "expected ':' after #{lhs}" unless @queue.shift == [:punct, ":"]
        loop do
          rhs = []
          prec = nil
          until @queue.first.nil? || (@queue.first[0] == :punct && @queue.first[1] != ":")
            kind, text = @queue.shift
            if text == "%prec"
              prec = @queue.shift[1]
            elsif text != "%empty"
              literal(text) if kind == :char
              rhs << text
            end
          end
          raw << [lhs, rhs, prec]
          break unless @queue.first && @queue.shift[1] == "|"
        end
      end
      @nonterminals = ["$accept"] + raw.map(&:first).uniq
      names = @tokens.map(&:name)
      @rules = [Rule.new(0, "$accept", [@start || raw[0][0], END_TOKEN], nil)]
      raw.each do |lhs, rhs, prec|
        unknown = rhs - names - @nonterminals
        raise Error, "unknown symbols: #{unknown.join(' ')}" unless unknown.empty?
        prec ||= rhs.reverse.find { |s| names.include?(s) }
        @rules << Rule.new(@rules.size, lhs, rhs, prec)
      end
    end
  end
end
