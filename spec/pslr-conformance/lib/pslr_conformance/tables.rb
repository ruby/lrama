# frozen_string_literal: true

require_relative "spec"

module PslrConformance
  # The tables of a generated parser in a form which does not depend on the generator.
  # An adapter builds them from what the generator writes. As JSON:
  #
  #   format              "pslr-tables/1"
  #   actions             for each parser state { token: ["shift", state] | ["reduce", rule]
  #                       | ["accept"] | ["error"] }
  #   defaults            for each parser state the rule for all other tokens, or null
  #   reads_token         for each parser state whether it reads a token before it acts
  #   gotos               for each parser state { nonterminal: state }
  #   scanner             for each scanner state { byte: state }, where 0 is the start
  #   rows                for each parser state { accepting scanner state: token }, which
  #                       is scanner_accepts of Definition 3.2.14
  #   length_precedences  pairs [t, t'] where a longer match of t' replaces one of t
  #   acceptable          optional: for each parser state the tokens which it accepts,
  #                       before lexical ties and layout tokens are added
  #
  # Rules are numbered as in the grammar, where 0 is `$accept: START $end`.
  class Tables
    FORMAT = "pslr-tables/1"
    DEAD = :dead

    attr_reader :actions, :defaults, :reads_token, :gotos, :scanner, :rows, :length_precedences, :acceptable

    def initialize(spec, data)
      raise ArgumentError, "not #{FORMAT}" unless data["format"] == FORMAT
      @spec = spec
      @actions = data.fetch("actions").map { |row| row.map { |t, a| [t, [a[0].to_sym, *a.drop(1)]] }.to_h }
      @defaults = data.fetch("defaults")
      @reads_token = data.fetch("reads_token")
      @gotos = data.fetch("gotos")
      @scanner = data.fetch("scanner").map { |row| Array.new(256) { |b| row[b.to_s] } }
      @rows = data.fetch("rows").map { |row| row.map { |s, t| [Integer(s), t] }.to_h }
      @length_precedences = data.fetch("length_precedences").map { |pair| [pair, true] }.to_h
      @acceptable = data["acceptable"]
    end

    # The JSON form again
    def to_h
      { "format" => FORMAT, "actions" => @actions, "defaults" => @defaults, "reads_token" => @reads_token, "gotos" => @gotos,
        "scanner" => @scanner.map { |row| row.each_with_index.select { |t, _| t }.map { |t, b| [b.to_s, t] }.to_h },
        "rows" => @rows, "length_precedences" => @length_precedences.keys, "acceptable" => @acceptable }
    end

    def size
      @actions.size
    end

    def action(state, token)
      @actions[state][token] || (@defaults[state] ? [:reduce, @defaults[state]] : [:error])
    end

    def goto(state, rule)
      @gotos[state][@spec.rules[rule].lhs]
    end

    def reads_token?(state)
      @reads_token[state]
    end

    def only_reduction(state)
      @defaults[state]
    end

    # pseudo_scan (Definition 3.2.16) one byte at a time. A state is [scanner state,
    # best token]. => [next state, whether the best match ends here]
    def scan_step(parser_state, state, byte)
      scanner_state, best = state
      return [state, false] if scanner_state == DEAD
      target = @scanner[scanner_state][byte]
      return [[DEAD, best], false] unless target
      token = @rows[parser_state][target]
      return [[target, best], false] unless token && (best.nil? || @length_precedences[[best, token]])
      [[target, token], true]
    end

    # => [token, length], or nil when the row of the parser state has no match
    def scan(parser_state, input)
      state = [0, nil]
      length = 0
      input.each_byte.with_index do |byte, i|
        state, updated = scan_step(parser_state, state, byte)
        break if state[0] == DEAD
        length = i + 1 if updated
      end
      state[1] && [state[1], length]
    end
  end
end
