# frozen_string_literal: true

require_relative "scanner_oracle"

module PslrConformance
  # The canonical LR(1) automaton with the conflict resolution of yacc. PSLR(1) promises
  # its behavior, so that this is the reference. It neither merges states nor uses
  # default reductions, except that a state whose only action is one reduction reduces
  # before a token is read (decision D-01).
  class Canonical
    class TooLarge < StandardError; end

    State = Struct.new(:id, :kernel, :transitions, :complete, :actions, :reads_token)

    attr_reader :spec, :rules, :states, :scanner

    def initialize(spec, rules: LexicalRules.new(spec), limit: 3000)
      @spec = spec
      @rules = rules
      @scanner = ScannerOracle.new(spec, rules)
      @limit = limit
      @bit = spec.terminals.each_with_index.map { |t, i| [t, 1 << i] }.to_h
      compute_first
      build
      @decisions = {}
    end

    # [:shift, state], [:reduce, rule], [:accept], or [:error] where `%nonassoc` or the
    # lack of an item makes the token an error
    def action(state, token)
      @states[state].actions[token] || [:error]
    end

    def goto(state, rule)
      @states[state].transitions[@spec.rules[rule].lhs]
    end

    def reads_token?(state)
      @states[state].reads_token
    end

    # The rule of a state which reduces before it reads a token
    def only_reduction(state)
      @states[state].complete.keys[0]
    end

    # Definition 2.2.12, after the conflicts have been resolved (decision D-02)
    def acceptable(state)
      actions = @states[state].actions
      @spec.terminals.select { |t| actions[t] && actions[t][0] != :error }
    end

    # What the scanner looks for: acc with ties (3.3.2) and layout tokens (3.6)
    def scanned(state)
      @rules.with_ties(acceptable(state)) | @spec.layout_names
    end

    def decision(state)
      names = scanned(state)
      @decisions[names.sort] ||= @scanner.decision(names)
    end

    # States which are connected to the start by gotos and by shifts which were not removed.
    # Exploration knows better which of them a parser can really reach.
    def connected
      @connected ||= begin
        seen = [0]
        seen.each do |id|
          state = @states[id]
          state.transitions.each do |symbol, to|
            next if @bit[symbol] && state.actions[symbol][0] != :shift
            seen << to unless seen.include?(to)
          end
        end
        seen
      end
    end

    # Whether some state which can be reached has no action at all, because precedence
    # removed all of them. A generator may then report the error without reading a token.
    def stuck?
      connected.any? { |id| @states[id].actions.values.all? { |a| a[0] == :error } }
    end

    # The number of states after merging all states with the same core.
    def lalr_size(ids = @states.each_index)
      ids.map { |id| core(id) }.uniq.size
    end

    def core(state)
      @states[state].kernel.keys.sort
    end

    # A nonterminal which derives itself, or which can be repeated without reading a
    # token, lets reductions run forever.
    def endless?
      nterms = @spec.nonterminals
      unit = Hash.new { |h, k| h[k] = [] }
      hidden = Hash.new { |h, k| h[k] = [] }
      left = Hash.new { |h, k| h[k] = [] }
      @spec.rules.each do |r|
        r.rhs.each_with_index do |s, i|
          next unless nterms.include?(s)
          before = r.rhs[0...i].all? { |x| @nullable[x] }
          unit[r.lhs] << s if before && r.rhs[(i + 1)..-1].all? { |x| @nullable[x] }
          left[r.lhs] << s if before
          hidden[r.lhs] << s if before && i > 0
        end
      end
      nterms.any? { |n| closure(unit, unit[n]).include?(n) || hidden[n].any? { |s| s == n || closure(left, [s]).include?(n) } }
    end

    # The rules of yacc and Bison: precedence, then associativity, then a shift before a
    # reduction and the earlier rule before the later one.
    def resolve(transitions, complete)
      @spec.terminals.each_with_object({}) do |token, actions|
        shift = transitions[token]
        reductions = complete.select { |_, mask| mask & @bit[token] != 0 }.keys
        error = false
        reductions = reductions.select do |r|
          next true unless shift
          kind = compare(token, r)
          shift = nil if %i[reduce error].include?(kind)
          error ||= kind == :error
          [nil, :reduce].include?(kind)
        end if shift
        if error then actions[token] = [:error]
        elsif shift then actions[token] = token == Spec::END_TOKEN ? [:accept] : [:shift, shift]
        elsif reductions.any? then actions[token] = [:reduce, reductions.min]
        end
      end
    end

    private

    def closure(edges, from)
      seen = from.uniq
      seen.each { |s| edges[s].each { |t| seen << t unless seen.include?(t) } }
      seen
    end

    def compute_first
      @nullable = {}
      @first = Hash.new(0).merge(@bit)
      loop do
        before = [@nullable.size, @first.dup]
        @spec.rules.each do |r|
          @nullable[r.lhs] = true if r.rhs.all? { |s| @nullable[s] }
          mask, = first_of(r.rhs)
          @first[r.lhs] |= mask
        end
        break if before == [@nullable.size, @first]
      end
      @rules_of = @spec.rules.group_by(&:lhs)
      @after = @spec.rules.map { |r| r.rhs.each_index.map { |dot| first_of(r.rhs[(dot + 1)..-1]) } }
    end

    # => [mask of the first terminals, whether all symbols can be empty]
    def first_of(symbols)
      mask = 0
      symbols.each do |s|
        mask |= @first[s]
        return [mask, false] unless @nullable[s]
      end
      [mask, true]
    end

    # items: { [rule, position] => mask of the lookaheads }
    def close(kernel)
      items = kernel.dup
      queue = kernel.keys
      until queue.empty?
        rule, dot = item = queue.shift
        symbol = @spec.rules[rule].rhs[dot]
        next if symbol.nil? || @bit[symbol]
        mask, nullable = @after[rule][dot]
        mask |= items[item] if nullable
        @rules_of[symbol].each do |r|
          key = [r.index, 0]
          next if items[key] && (items[key] | mask) == items[key]
          items[key] = (items[key] || 0) | mask
          queue << key
        end
      end
      items
    end

    def build
      start = { [0, 0] => 0 }
      ids = { start => 0 }
      @states = [State.new(0, start, {})]
      @states.each do |state| # grows while iterating
        items = close(state.kernel)
        state.complete = items.select { |(r, dot), _| dot == @spec.rules[r].rhs.size }
                              .map { |(r, _), mask| [r, mask] }.sort.to_h
        moves = Hash.new { |h, k| h[k] = {} }
        items.each do |(r, dot), mask|
          symbol = @spec.rules[r].rhs[dot]
          moves[symbol][[r, dot + 1]] = mask if symbol
        end
        moves.each do |symbol, kernel|
          kernel = kernel.sort.to_h
          unless ids[kernel]
            raise TooLarge, "more than #{@limit} canonical LR(1) states" if @states.size >= @limit
            ids[kernel] = @states.size
            @states << State.new(@states.size, kernel, {})
          end
          state.transitions[symbol] = ids[kernel]
        end
        state.actions = resolve(state.transitions, state.complete)
        state.reads_token = !(state.complete.size == 1 && moves.keys.none? { |s| @bit[s] })
      end
    end

    def compare(token, rule)
      left = @spec.precedence[token]
      right = @spec.precedence[@spec.rules[rule].prec]
      return unless left && right
      return left[0] < right[0] ? :reduce : :shift unless left[0] == right[0]
      { left: :reduce, right: :shift, nonassoc: :error }[left[1]]
    end
  end
end
