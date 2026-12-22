# frozen_string_literal: true

module IELRVerify
  # ACTION and GOTO of a generated parser, read from the arrays in the C source with the
  # same steps as the skeleton. Supports the goto tables per symbol (Bison, Lrama 0.8.0)
  # and per rule (Lrama master).
  class CTables
    class Broken < StandardError; end

    attr_reader :rules, :terms, :state_count, :final

    def initialize(source, grammar)
      @rules = grammar.rules
      @source = source
      @arrays = {}
      @pact, @defact, @table, @check, @r1, @r2, @stos =
        %w[yypact yydefact yytable yycheck yyr1 yyr2 yystos].map { |n| array(n) }
      @per_rule = !source.include?("yypgoto[]")
      if @per_rule
        @rbase, @rgoto, @dlen, @dbase, @dgoto = %w[yyrbase yyrgoto yydlen yydbase yydgoto].map { |n| array(n) }
      else
        @pgoto, @defgoto = %w[yypgoto yydefgoto].map { |n| array(n) }
      end
      @final, @last, @ntokens, @state_count, @pact_ninf, @table_ninf =
        %w[YYFINAL YYLAST YYNTOKENS YYNSTATES YYPACT_NINF YYTABLE_NINF].map { |n| macro(n) }
      # A midrule action is @1 when it sets a value and $@1 otherwise.
      @names = tname.map { |n| n.sub(/\A@(?=\d+\z)/, "$@") }.map { |n| grammar.aliases.fetch(n, n) }
      @names[0, 3] = %w[$end error $undefined]
      @terms = @names.first(@ntokens)
      @number = {}
      @terms.each_with_index { |t, i| @number[t] = i }
      @memo = {}
      verify
    end

    # [:shift, state], [:reduce, rule], [:error], or [:broken] when the arrays lead out of
    # their range, where a compiled parser has undefined behavior.
    def action(state, term)
      @memo[[state, term]] ||= state?(state) ? lookup(state, @number.fetch(term)) : [:broken]
    end

    # The state after reducing by the rule when `state` is exposed on the stack, or nil
    # when there is no such state.
    def goto(state, rule)
      return unless state?(state)
      number = rule + rule_offset
      to =
        if @per_rule
          through(@rbase[number], state, @rgoto[number])
        else
          nterm = @r1[number] - @ntokens
          through(@pgoto[nterm], state, @defgoto[nterm])
        end
      to if state?(to)
    end

    def accessing(state)
      @names[@stos[state]] if state?(state)
    end

    private

    def rule_offset
      1 # yyr1[0] is unused; rule 1 is `$accept: START $end`
    end

    def state?(state)
      !state.nil? && state.between?(0, @state_count - 1)
    end

    def reduce(number)
      number.between?(1, rules.size) ? [:reduce, number - rule_offset] : [:broken]
    end

    def through(base, state, default)
      i = base + state
      i.between?(0, @last) && @check[i] == state ? @table[i] : default
    end

    def lookup(state, token)
      i = @pact[state] + token
      return default(state) if @pact[state] == @pact_ninf || !i.between?(0, @last) || @check[i] != token
      v = @table[i]
      return [:error, :explicit] if v == @table_ninf
      return reduce(-v) if v <= 0 # the skeleton reduces by rule 0, which does not exist
      state?(v) ? [:shift, v] : [:broken]
    end

    def default(state)
      @defact[state].zero? ? [:error] : reduce(@defact[state])
    end

    # What the arrays say about the grammar and about each other must agree.
    def verify
      sizes = { yypact: [@pact, @state_count], yydefact: [@defact, @state_count], yystos: [@stos, @state_count],
                yytable: [@table, @last + 1], yycheck: [@check, @last + 1] }
      sizes.each { |name, (list, size)| raise Broken, "#{name} has #{list.size} values, not #{size}" unless list.size == size }
      raise Broken, "#{@r1.size - 1} rules in the parser, #{rules.size} in the grammar" unless @r1.size - 1 == rules.size
      rules.each do |r|
        n = r.index + rule_offset
        unless @names[@r1[n]] == r.lhs && @r2[n] == r.rhs.size
          raise Broken, "rule #{n} is #{@names[@r1[n]]} with #{@r2[n]} symbols, not #{r.key}"
        end
      end
      return unless @per_rule
      @state_count.times do |s|
        n = @defact[s]
        next if n.zero? || [@dlen[s], @dbase[s], @dgoto[s]] == [@r2[n], @rbase[n], @rgoto[n]]
        raise Broken, "yydlen, yydbase or yydgoto of state #{s} differs from rule #{n}"
      end
    end

    def array(name)
      body = @source[/^static const \w+ #{name}\[\] =\s*\{(.*?)\};/m, 1] or raise Broken, "no #{name}"
      body.scan(/-?\d+/).map(&:to_i)
    end

    def macro(name)
      Integer(@source[/^#define #{name}\s+\(?(-?\d+)/, 1] || raise(Broken, "no #{name}"))
    end

    def tname
      body = @source[/yytname\[\] =\s*\{(.*?)\};/m, 1] or raise Broken, "no yytname"
      body.scan(/"((?:\\.|[^"\\])*)"/).map { |(s)| s.gsub(/\\(.)/) { $1 } }
    end
  end
end
