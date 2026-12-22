# frozen_string_literal: true

module IELRVerify
  Rule = Struct.new(:index, :lhs, :rhs, :prec) do
    def key
      "#{lhs}: #{rhs.empty? ? '%empty' : rhs.join(' ')}"
    end
  end

  # Terminals, nonterminals, rules and precedence of one grammar.
  # Rule 0 is always `$accept: START $end`.
  class Grammar
    attr_reader :terms, :nterms, :rules, :precedence, :start, :aliases, :defines

    def initialize(terms, nterms, rules, precedence, start, aliases = {}, defines = {})
      @aliases = aliases
      @defines = defines
      @terms = terms
      @nterms = nterms
      @rules = rules
      @precedence = precedence
      @start = start
    end

    def rules_of(lhs)
      @rules_of ||= productive_rules.group_by(&:lhs)
      @rules_of.fetch(lhs, [])
    end

    # Rules which derive a string of terminals. The others can never be reduced.
    def productive_rules
      @productive_rules ||= begin
        set = {}
        loop do
          size = set.size
          rules.each { |r| set[r.lhs] = true if r.rhs.all? { |s| set[s] || !nterms.include?(s) } }
          break if set.size == size
        end
        rules.select { |r| r.rhs.all? { |s| set[s] || !nterms.include?(s) } }
      end
    end

    # Every rule derives a sentence and can be reached from the start symbol.
    def useful?
      reached = ["$accept"]
      reached.each do |lhs|
        rules_of(lhs).each { |r| r.rhs.each { |s| reached << s if nterms.include?(s) && !reached.include?(s) } }
      end
      productive_rules.size == rules.size && reached.size == nterms.size
    end

    def nullable
      @nullable ||= begin
        set = {}
        loop do
          size = set.size
          rules.each { |r| set[r.lhs] = true if r.rhs.all? { |s| set[s] } }
          break set if set.size == size
        end
      end
    end

    # Reductions by unit rules are skipped, so that the parser can not be compared with
    # canonical LR(1).
    def unit_rules_eliminated?
      defines.key?("lr.eliminate-unit-rules") && defines["lr.eliminate-unit-rules"] != "false"
    end

    # Some nonterminal derives itself alone (N =>+ N), so a parse can reduce forever.
    def cyclic?
      edges = {}
      each_nterm_position do |lhs, symbol, before, after|
        (edges[lhs] ||= []) << symbol if (before + after).all? { |s| nullable[s] }
      end
      nterms.any? { |n| reachable(edges, edges.fetch(n, [])).include?(n) }
    end

    # N =>+ x N y where x is not written as empty but derives the empty string. Reducing
    # x to empty again and again never ends when no lookahead stops it.
    def hidden_left_recursion?
      left = {}
      hidden = []
      each_nterm_position do |lhs, symbol, before, _|
        next unless before.all? { |s| nullable[s] }
        (left[lhs] ||= []) << symbol
        hidden << [lhs, symbol] unless before.empty?
      end
      hidden.any? { |lhs, symbol| symbol == lhs || reachable(left, [symbol]).include?(lhs) }
    end

    private

    def each_nterm_position
      rules.each do |r|
        r.rhs.each_with_index { |s, i| yield r.lhs, s, r.rhs[0...i], r.rhs[(i + 1)..-1] if nterms.include?(s) }
      end
    end

    def reachable(edges, from)
      seen = from.dup
      seen.each { |s| edges.fetch(s, []).each { |to| seen << to unless seen.include?(to) } }
      seen
    end
  end

  # Reads the subset of the yacc syntax which Bison and Lrama share. It does not use
  # the front end of Lrama, so that the reference does not depend on the code under test.
  class GrammarReader
    # Directives which do not change the tables. Others are errors so that none is missed.
    IGNORED = %w[%expect %type %nterm %union %code %locations %debug %printer %destructor %initial-action
                 %param %lex-param %parse-param %after-shift %before-reduce %after-reduce %after-shift-error-token
                 %after-pop-stack %no-stdlib].freeze
    ASSOC = { "%left" => :left, "%right" => :right, "%nonassoc" => :nonassoc, "%precedence" => :precedence }.freeze
    TOKEN = %r!
      (?<space>\s+|//[^\n]*|/\*.*?\*/) | (?<prologue>%\{.*?%\}) | (?<mark>%%) | (?<directive>%[a-z][\w-]*) |
      (?<char>'(?:\\.|[^'\\])+') | (?<string>"(?:\\.|[^"\\])*") | (?<tag><[^>]*>) |
      (?<ident>[A-Za-z_.][\w.-]*) | (?<number>\d+) | (?<punct>[:|;{])
    !mx

    def self.read(text)
      new(text).read
    end

    def initialize(text)
      @tokens = tokenize(text)
    end

    def read
      @terms = ["$end", "error", "$undefined"]
      @aliases = {}
      @renamed = {} # %token NAME 0 is another name of $end
      @precedence = {}
      @defines = {}
      read_declarations
      read_rules
      raw = @raw_rules
      nterms = ["$accept"] + raw.map(&:first).uniq
      start = @start || raw.reject { |lhs, _| lhs.start_with?("$@", "@") }.first.first
      raw.each { |_, rhs, _| rhs.each { |s| @terms << s if s.start_with?("'") && !@terms.include?(s) } }
      rules = [Rule.new(0, "$accept", [start, "$end"], nil)]
      raw.each do |lhs, rhs, prec|
        unknown = rhs.reject { |s| @terms.include?(s) || nterms.include?(s) }
        raise ArgumentError, "undeclared symbol: #{unknown.join(', ')}" unless unknown.empty?
        prec ||= rhs.reverse.find { |s| @terms.include?(s) }
        rules << Rule.new(rules.size, lhs, rhs, prec)
      end
      Grammar.new(@terms, nterms, rules, @precedence, start, @aliases.merge(@renamed), @defines)
    end

    private

    def tokenize(text)
      tokens = []
      pos = 0
      marks = 0
      while pos < text.size && marks < 2
        m = token_at(text, pos)
        pos = m.end(0)
        kind = m.names.find { |n| m[n] }
        marks += 1 if kind == "mark"
        if m[0] == "{"
          pos = skip_braces(text, pos)
          tokens << [:action, "{}"]
        elsif !%w[space prologue].include?(kind)
          tokens << [kind.to_sym, m[0]]
        end
      end
      tokens
    end

    def token_at(text, pos)
      m = TOKEN.match(text, pos)
      return m if m && m.begin(0) == pos
      raise ArgumentError, "cannot read: #{text[pos, 20].inspect}"
    end

    def skip_braces(text, pos)
      depth = 1
      until depth.zero?
        m = %r{'(?:\\.|[^'\\])*'|"(?:\\.|[^"\\])*"|/\*.*?\*/|//[^\n]*|[{}]}m.match(text, pos) or raise ArgumentError, "unclosed action"
        depth += { "{" => 1, "}" => -1 }.fetch(m[0], 0)
        pos = m.end(0)
      end
      pos
    end

    PREDEFINED = { "YYerror" => "error", "YYEOF" => "$end", "YYUNDEF" => "$undefined" }.freeze

    def symbol(kind, text)
      name = kind == :string ? @aliases.fetch(text) : text
      @renamed.fetch(name, PREDEFINED.fetch(name, name))
    end

    def read_declarations
      level = 0
      until @tokens.first[0] == :mark
        _, directive = @tokens.shift
        args = @tokens.shift(@tokens.index { |kind, _| [:directive, :mark].include?(kind) } || @tokens.size)
        case directive
        when "%token", *ASSOC.keys
          level += 1 if ASSOC[directive]
          declare_terms(args, ASSOC[directive] && [level, ASSOC[directive]])
        when "%start" then @start = args.first[1]
        when "%define" then @defines[args[0][1]] = args[1] && args[1][1]
        when *IGNORED then next
        else raise ArgumentError, "unsupported directive: #{directive}"
        end
      end
      @tokens.shift
    end

    # `precedence` is nil for %token, where a string is an alias of the name before it.
    def declare_terms(args, precedence)
      last = nil
      args.each do |kind, text|
        if kind == :number
          last = rename_to_end(last) if last && text.to_i.zero?
        elsif kind == :string && precedence.nil?
          @aliases[text] = last
        elsif kind != :tag
          last = declare(symbol(kind, text), precedence)
        end
      end
    end

    def declare(name, precedence)
      @terms << name unless @terms.include?(name)
      @precedence[name] = precedence if precedence
      name
    end

    def rename_to_end(name)
      @renamed[name] = "$end"
      @terms.delete(name)
      "$end"
    end

    def read_rules
      @raw_rules = []
      @midrules = 0
      until @tokens.empty? || @tokens.first[0] == :mark
        _, lhs = @tokens.shift
        raise ArgumentError, "expected ':' after #{lhs}" unless @tokens.shift == [:punct, ":"]
        read_alternative(lhs)
        while @tokens.first == [:punct, "|"]
          @tokens.shift
          read_alternative(lhs)
        end
        @tokens.shift while @tokens.first == [:punct, ";"]
      end
    end

    def read_alternative(lhs)
      items = [] # nil for an action
      prec = nil
      until end_of_alternative?
        kind, text = @tokens.shift
        case kind
        when :directive then prec = read_rule_directive(text) || prec
        when :action then items << nil
        when :ident, :char, :string then items << symbol(kind, text)
        when :tag then next
        else raise ArgumentError, "unexpected #{text}"
        end
      end
      items.pop if items.last.nil?
      # An action which is not the last one becomes an empty rule.
      rhs = items.map { |item| item || add_midrule }
      @raw_rules << [lhs, rhs, prec]
    end

    # The symbol of %prec, or nil after %empty.
    def read_rule_directive(text)
      return symbol(*@tokens.shift) if text == "%prec"
      raise ArgumentError, "unsupported directive in a rule: #{text}" unless text == "%empty"
    end

    def end_of_alternative?
      kind, text = @tokens.first
      return true if kind.nil? || kind == :mark || (kind == :punct && text != ":")
      # A new rule may start without ';'.
      kind == :ident && @tokens[1] == [:punct, ":"]
    end

    def add_midrule
      @midrules += 1
      name = "$@#{@midrules}"
      @raw_rules << [name, [], nil]
      name
    end
  end
end
