# frozen_string_literal: true

require_relative "cases"

module PslrConformance
  # Which cases of the definitions the fixed grammars reach. The points are counted on the
  # reference, so that they say something about the grammars and not about a generator.
  class Coverage
    LENGTH = {
      longest: ["the longer right token wins", "the longer left token wins", "the longer match of one token wins"],
      token: ["the longer right token wins", "the shorter right token wins"],
      shortest: ["the shorter right token wins", "the shorter left token wins", "the shorter match of one token wins"]
    }.freeze

    # What decides a conflict (Definitions 3.2.2 to 3.2.4). `<~` and `<s` can not relate a
    # token with itself.
    RULES = LexicalRules::MEANING.flat_map do |operator, (identity, length)|
      points = length ? LENGTH[length] : []
      points = points.first(2) if identity
      (identity ? ["the right token wins for the same text"] : []) + points
    end.zip(LexicalRules::MEANING.flat_map { |o, (i, l)| [o] * ((i ? 1 : 0) + (l ? (i ? 2 : LENGTH[l].size) : 0)) })
                                           .map { |point, operator| "`#{operator}`: #{point}" }.push("no declaration: the longer match of one token wins").freeze

    # The cases of Observation 3.2.18
    PROFILES = ["a shorter match wins against one token at the end", "a shorter match wins against several tokens at the end",
                "the match at the end is the first one", "one of several tokens at the end wins without a shorter match",
                "the token at the end wins against one shorter match", "the token at the end wins against several shorter matches",
                "one of several tokens at the end wins against shorter matches, too",
                "unresolved for the same text", "unresolved for different lengths", "the match at the end wins against all after an unresolved conflict", "still unresolved after an unresolved conflict",
                "the scanner reads beyond the last match"].freeze

    # The conflict resolution of yacc in the states of canonical LR(1)
    ACTIONS = ["shift by precedence", "reduction by precedence", "reduction by %left", "shift by %right", "error by %nonassoc", "shift/reduce conflict: shift", "reduce/reduce conflict: the earlier rule"].freeze

    # What Definition 3.4.3 finds for two states with the same core
    MERGING = ["the same tokens are accepted", "one side has no match for any input", "both select the same match against the same rivals",
               "both select the same match against different rivals", "different matches are selected"].freeze

    # How the token of a syntax error comes about (section 3.5), and what precedes a token
    ERRORS = ["error at the end of the input", "no token matches", "only one of all tokens matches", "selected from all tokens by `%lex-prec` alone",
              "selected from all tokens by `%lex-prec` and the longest match", "selected from all tokens by the longest match", "selected from all tokens by declaration order", "selected because of a tie, but an error for the parser", "in acc, but an error after a reduction"].freeze
    LAYOUTS = ["one layout token before a token", "several layout tokens before a token", "layout at the end of the input"].freeze

    ALL = { "What a precedence declaration decides" => RULES, "Resolution of conflicts" => PROFILES, "Resolution of parser conflicts" => ACTIONS,
            "Merging of states" => MERGING, "Selection of erroneous tokens" => ERRORS, "Where layout appears" => LAYOUTS }.freeze

    attr_reader :found

    def initialize(cases)
      @found = Hash.new { |h, k| h[k] = [] }
      cases.each { |c| visit(c) }
    end

    def missing
      ALL.values.flatten - @found.keys
    end

    private

    def note(point, name)
      raise "unknown point #{point}" unless ALL.values.any? { |list| list.include?(point) }
      @found[point] |= [name]
    end

    def visit(one)
      canonical = Canonical.new(one.spec)
      states = Exploration.new(canonical).reading.keys.map(&:first).uniq
      states.map { |s| canonical.decision(s) }.uniq.each { |d| scanner(d, canonical.rules, one.name) }
      canonical.states.each { |s| actions(canonical, s, one.name) }
      states.group_by { |s| canonical.core(s) }.each_value do |list|
        list.combination(2) { |a, b| merging(canonical.decision(a), canonical.decision(b), one.name) }
      end
      return if one.verdict == :reject
      machine = ReferenceMachine.new(canonical)
      Inputs.new(canonical).list(400).each { |input| events(machine.run(input), canonical, input, one.name) }
    end

    def events(list, canonical, input, name)
      layouts = 0
      list.each do |kind, token, *|
        layouts += 1 if kind == "L"
        next unless kind == "T"
        note(layouts == 1 ? LAYOUTS[0] : LAYOUTS[1], name) if layouts > 0
        note(LAYOUTS[2], name) if layouts > 0 && token == Spec::END_TOKEN
        layouts = 0
      end
      error(list, canonical, input, name) if list.last[0] == "E"
    end

    def error(list, canonical, input, name)
      token = list.reverse.find { |e| e[0] == "T" }[1]
      return note("error at the end of the input", name) if token == Spec::END_TOKEN
      return note("no token matches", name) if token == ReferenceMachine::UNDEFINED
      state = replay(list, canonical)
      return note("in acc, but an error after a reduction", name) if canonical.acceptable(state).include?(token)
      return note("selected because of a tie, but an error for the parser", name) if canonical.scanned(state).include?(token)
      names = canonical.spec.tokens.map(&:name)
      rest = input.b.byteslice(list.last[1]..-1)
      all = canonical.scanner.matches(rest, names)
      longest = all.select { |length, _| length == all.map(&:first).max }
      note(if all.size == 1 then "only one of all tokens matches"
           elsif canonical.scanner.select(rest, names).kind == :match then "selected from all tokens by `%lex-prec` alone"
           elsif all.any? { |_, t| t != longest[0][1] && canonical.rules.beats?(list.reverse.find { |e| e[0] == "T" }[1], t, 0) } then "selected from all tokens by `%lex-prec` and the longest match"
           elsif longest.size == 1 then "selected from all tokens by the longest match"
           else "selected from all tokens by declaration order"
           end, name)
    end

    # The state in which the last token was read
    def replay(list, canonical)
      stack = [0]
      reduce = lambda do |rule|
        stack.pop(canonical.spec.rules[rule].rhs.size)
        stack << canonical.goto(stack.last, rule)
      end
      tokens = list.select { |e| e[0] == "T" }.map { |e| e[1] }
      tokens.each_with_index do |token, i|
        reduce.call(canonical.only_reduction(stack.last)) until canonical.reads_token?(stack.last)
        return stack.last if i == tokens.size - 1
        kind, argument = canonical.action(stack.last, token)
        while kind == :reduce
          reduce.call(argument)
          kind, argument = canonical.action(stack.last, token)
        end
        stack << argument
      end
    end

    def scanner(decision, rules, name)
      decision.each_step do |step, _, before|
        shorter = decision.names(step.shorter)
        current = decision.names(step.current)
        if current.empty?
          note("the scanner reads beyond the last match", name) if shorter.any?
        elsif step.best == :conflict
          note("still unresolved after an unresolved conflict", name) if before == :conflict
          same = current.none? { |t| (current - [t]).all? { |o| rules.beats?(t, o, 0) && !rules.beats?(o, t, 0) } }
          note(same ? "unresolved for the same text" : "unresolved for different lengths", name)
        elsif step.updated
          note("the match at the end wins against all after an unresolved conflict", name) if before == :conflict
          note(longer(current.size, shorter.size), name)
          (current - [step.best]).each { |t| rule(rules, step.best, t, 0, name) }
          shorter.each { |t| rule(rules, step.best, t, 1, name) }
        else
          note(current.size == 1 ? "a shorter match wins against one token at the end" : "a shorter match wins against several tokens at the end", name)
          current.each { |t| rule(rules, step.best, t, -1, name) }
        end
      end
    end

    def longer(current, shorter)
      return current == 1 ? "the match at the end is the first one" : "one of several tokens at the end wins without a shorter match" if shorter.zero?
      return "one of several tokens at the end wins against shorter matches, too" if current > 1
      shorter == 1 ? "the token at the end wins against one shorter match" : "the token at the end wins against several shorter matches"
    end

    def rule(rules, winner, loser, order, name)
      rules.winning_rules(winner, loser, order).each do |pair|
        next note("no declaration: the longer match of one token wins", name) if pair == :default
        point =
          if order.zero? then "the right token wins for the same text"
          elsif winner == loser then "the #{order > 0 ? 'longer' : 'shorter'} match of one token wins"
          else "the #{order > 0 ? 'longer' : 'shorter'} #{pair.right == winner ? 'right' : 'left'} token wins"
          end
        note("`#{pair.operator}`: #{point}", name)
      end
    end

    def actions(canonical, state, name)
      spec = canonical.spec
      spec.terminals.each do |token|
        reductions = state.complete.keys.select { |r| state.complete[r][spec.terminals.index(token)] == 1 }
        note("reduce/reduce conflict: the earlier rule", name) if reductions.size > 1 && state.actions[token] == [:reduce, reductions.min]
        next unless state.transitions[token]
        reductions.each do |r|
          left = spec.precedence[token]
          right = spec.precedence[spec.rules[r].prec]
          if left && right && left[0] != right[0] then note(left[0] > right[0] ? "shift by precedence" : "reduction by precedence", name)
          elsif left && right && left[1] != :precedence
            note({ left: "reduction by %left", right: "shift by %right", nonassoc: "error by %nonassoc" }.fetch(left[1]), name)
          else note("shift/reduce conflict: shift", name)
          end
        end
      end
    end

    def merging(left, right, name)
      return note("the same tokens are accepted", name) if left.mask == right.mask
      both = false
      match = ->(step) { [step.best, step.current != 0 && step.updated] }
      queue = [[ScannerOracle::Decision::START] * 2]
      seen = {}
      until queue.empty?
        x, y = queue.shift
        (0..255).each do |byte|
          p = left.step(x, byte)
          q = right.step(y, byte)
          next if p.nil? || seen[[p.state, q.state]]
          seen[[p.state, q.state]] = true
          queue << [p.state, q.state]
          next if p.best == :none || q.best == :none
          return note("different matches are selected", name) if match.call(p) != match.call(q)
          both = p.state[1] == q.state[1] ? both || :same_rivals : :other_rivals
        end
      end
      note({ same_rivals: "both select the same match against the same rivals", other_rivals: "both select the same match against different rivals" }
        .fetch(both, "one side has no match for any input"), name)
    end
  end
end
