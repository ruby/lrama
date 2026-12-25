# frozen_string_literal: true

require_relative "checker"
require_relative "exploration"
require_relative "tables"
require_relative "table_machine"

module PslrConformance
  # A small PSLR(1) generator which follows the algorithms of the dissertation. It is not
  # meant for use. The checks are tested with it: without a mutation they must pass, and
  # with any of the mutations in catalog/mutants.yml they must fail.
  class Model
    class Rejected < StandardError; end

    # `canonical` switches merging off, as section 3.4.3 suggests for debugging.
    def initialize(spec, mutation: nil, canonical: false)
      @spec = spec
      @mutation = mutation
      @without_merging = canonical
      @never_merges = mutation == :never_merges || (canonical && mutation != :canonical_option_ignored)
      @names = spec.tokens.map(&:name)
    end

    def generate
      refuse_invalid_declarations
      build_scanner
      build_precedence
      build_ties
      @canonical = Canonical.new(@spec)
      merge_states
      compute_scanner_accepts
      diagnostics = { conflicts: @conflicts, useless: useless_rules, tie_candidates: tie_candidates }
      raise Rejected, "unresolved pseudo-scanner conflicts" if @conflicts.any? && !mutated?(:silent_conflicts)
      tables = Tables.new(@spec, data)
      # Canonical LR(1) needs LAC, too, because `%nonassoc` removes actions from its tables.
      mutation = @without_merging && mutated?(:canonical_without_lac) ? :no_lac : @mutation
      Product.new(:ok, "", diagnostics, tables, TableMachine.new(@spec, tables, fallback, @layout, mutation: mutation))
    rescue Rejected => e
      Product.new(:rejected, e.message, diagnostics || {}, nil, nil)
    end

    private

    def mutated?(name)
      @mutation == name
    end

    # ---- declarations -----------------------------------------------------------------

    def refuse_invalid_declarations
      missing = @spec.tokens.select { |t| t.source.nil? }
      raise Rejected, "no pattern: #{missing.map(&:name).join(' ')}" if missing.any? && !mutated?(:missing_pattern_accepted)
      nullable = @spec.tokens.select { |t| Regex.nullable?(t.term) }
      raise Rejected, "nullable pattern: #{nullable.map(&:name).join(' ')}" if nullable.any? && !mutated?(:nullable_pattern)
      rules = LexicalRules.new(@spec)
      raise Rejected, "a token has no such conflict with itself" if rules.explicit_self_pairs.any? && !mutated?(:self_pair)
      raise Rejected, "%lex-no-tie for tokens which are tied" if rules.no_tie_contradicted? && !mutated?(:no_tie_contradiction_accepted)
    end

    def operand(name)
      list = @spec.expand(name)
      list = list.reject { |t| t.start_with?("'") } if name == "yyall" && mutated?(:yyall_without_literals)
      list = list.take(1) if @spec.symbol_sets.key?(name) && mutated?(:symbol_set_first_only)
      list
    end

    # ---- scanner FSA ------------------------------------------------------------------

    def build_scanner
      dfa = @spec.dfa
      dfa = Dfa.new(@spec.tokens.map { |t| dot_with_newline(t.term) }) if mutated?(:dot_matches_newline)
      dfa = Dfa.new(@spec.tokens.map { |t| without_last_byte(t.term) }) if mutated?(:range_excludes_end)
      @next = dfa.transitions.map(&:dup)
      @next.each { |row| (128..255).each { |b| row[b] = nil } } if mutated?(:ascii_only)
      @next.each { |row| row[0] = nil } if mutated?(:nul_ends_input)
      @accepts = dfa.accepts.map { |mask| @names.each_index.select { |i| mask[i] == 1 }.map { |i| @names[i] } }
      @accepts = @accepts.map { |list| list.take(1) } if mutated?(:fsa_keeps_one_token)
    end

    def dot_with_newline(term)
      case term[0]
      when :set then term[1] == Regex::DOT ? [:set, Regex::ALL] : term
      when :cat then Regex.cat(dot_with_newline(term[1]), dot_with_newline(term[2]))
      when :alt then Regex.alt(*term[1].map { |t| dot_with_newline(t) })
      when :star then Regex.star(dot_with_newline(term[1]))
      else term
      end
    end

    def without_last_byte(term)
      case term[0]
      when :set then term[1].digits(2).sum > 1 ? [:set, term[1] & ~(1 << (term[1].bit_length - 1))] : term
      when :cat then Regex.cat(without_last_byte(term[1]), without_last_byte(term[2]))
      when :alt then Regex.alt(*term[1].map { |t| without_last_byte(t) })
      when :star then Regex.star(without_last_byte(term[1]))
      else term
      end
    end

    # ---- lexical precedence -----------------------------------------------------------

    # @identity[[loser, winner]], and @length[[old, new]] => :new or :old, each with the
    # indices of the declarations
    def build_precedence
      @identity = Hash.new { |h, k| h[k] = [] }
      @length = {}
      @length_rules = Hash.new { |h, k| h[k] = [] }
      @spec.prec_declarations.each_with_index do |(left, operator, right), index|
        operand(left).product(operand(right)).each { |l, r| declare(l, operator, r, index) }
      end
      close_identity if mutated?(:transitive_identity)
      return if mutated?(:no_default_autolength)
      @names.each { |t| @length[[t, t]] ||= :new }
      return unless mutated?(:default_longest)
      @names.product(@names) { |a, b| @length[[a, b]] ||= :new }
    end

    # Mutations which lose one half of an operator
    WITHOUT_IDENTITY = { shift_operator_without_identity: "<<", tilde_without_identity: "<~", shortest_without_identity: "<s" }.freeze
    WITHOUT_LENGTH = { shift_operator_without_length: "<<", tilde_without_length: "<~", shortest_without_length: "<s" }.freeze

    def declare(left, operator, right, index)
      if operator[0] == "<" && WITHOUT_IDENTITY[@mutation] != operator && left != right
        @identity[mutated?(:left_wins_identity) ? [right, left] : [left, right]] << index
      end
      declare_length(left, operator[1], right, index) unless WITHOUT_LENGTH[@mutation] == operator
    end

    def declare_length(left, length, right, index)
      case length
      when "~"
        set_length(left, right, :new, index)
        set_length(right, left, :new, index) unless mutated?(:longest_one_way)
      when "s"
        return if left == right && mutated?(:autolength_always_longest)
        set_length(left, right, :old, index)
        set_length(right, left, :old, index) unless mutated?(:shortest_one_way)
      when "<"
        return if left == right
        set_length(left, right, :new, index)
        set_length(right, left, mutated?(:token_length_is_longest) ? :new : :old, index)
      end
    end

    def set_length(old, new, result, index)
      key = [old, new]
      if @length[key] && @length[key] != result && !mutated?(:last_contradiction_wins)
        raise Rejected, "contradictory length rules for #{old} and #{new}"
      end
      @length[key] = result
      @length_rules[key] << index
    end

    def close_identity
      loop do
        size = @identity.size
        @identity.keys.each do |a, b|
          @identity.keys.each { |c, d| @identity[[a, d]].concat(@identity[[a, b]]) if b == c && a != d && !@identity.key?([a, d]) }
        end
        break if @identity.size == size
      end
    end

    def identity_winner?(token, others)
      (others - [token]).all? do |o|
        wins = @identity.key?([o, token])
        loses = @identity.key?([token, o])
        next true if wins && (!loses || mutated?(:cycle_has_winner))
        next false if loses
        mutated?(:declaration_order) && @names.index(token) < @names.index(o)
      end
    end

    # ---- lexical ties and acc ---------------------------------------------------------

    def build_ties
      rules = LexicalRules.new(@spec)
      @layout = @spec.layout_names
      @no_tie = ->(a, b) { !mutated?(:no_tie_ignored) && rules.no_tie?(a, b) }
      @no_tie = wrong_no_tie if mutated?(:no_tie_one_way) || mutated?(:no_tie_transitive)
      @conflicting = ->(a, b) { rules.conflicting?(a, b) }
      # The narrowest declaration decides for each pair, and only then the closure is taken.
      found = {}
      @spec.tie_declarations.each do |kind, operands|
        operands.combination(2) do |left, right|
          tokens = [left, right].count { |o| @names.include?(o) }
          level = tokens + (tokens.zero? && [left, right] == %w[yyall yyall] ? -1 : 0)
          level = 0 if mutated?(:last_tie_declaration_wins)
          any = tokens == 2 || mutated?(:set_ties_everything) || (tokens == 1 && mutated?(:token_set_ties_everything))
          @spec.expand(left).product(@spec.expand(right)) do |a, b|
            next if a == b || !(any || rules.conflicting?(a, b))
            pair = [a, b].sort
            found[pair] = [kind, level, [a, b]] if found[pair].nil? || found[pair][1] <= level
          end
        end
      end
      pairs = found.values.select { |kind, _, _| kind == :tie }.map(&:last)
      pairs = [] if mutated?(:no_ties)
      pairs += pairs.map(&:reverse) unless mutated?(:ties_one_way)
      @ties = @names.map { |n| [n, [n]] }.to_h
      loop do
        before = @ties.values.sum(&:size)
        pairs.each { |a, b| @ties[a] |= mutated?(:ties_not_transitive) ? [b] : @ties[b] }
        break if @ties.values.sum(&:size) == before
      end
    end

    def wrong_no_tie
      pairs = @spec.tie_declarations.select { |kind, _| kind == :no_tie }.flat_map do |_, operands|
        operands.combination(2).flat_map { |l, r| @spec.expand(l).product(@spec.expand(r)) }
      end
      return ->(a, b) { pairs.include?([a, b]) } if mutated?(:no_tie_one_way)
      groups = pairs.map(&:uniq)
      groups = groups.map { |g| groups.select { |o| (g & o).any? }.reduce(:|) }.uniq while groups.combination(2).any? { |g, o| (g & o).any? }
      ->(a, b) { groups.any? { |g| ([a, b] - g).empty? } }
    end

    def scanned(tokens)
      tied = (tokens - [Spec::END_TOKEN]).flat_map { |t| @ties[t] }
      return tied.uniq if mutated?(:layout_not_accepted)
      (tied | @layout)
    end

    # ---- states -----------------------------------------------------------------------

    # Starts from canonical LR(1) and merges what the test of Definition 3.4.3 allows,
    # together with everything which is reached from it.
    def merge_states
      count = @canonical.states.size
      @block = (0...count).to_a
      members = @block.map { |i| [i] }
      by_core = @canonical.states.group_by { |s| s.kernel.keys.sort }
      by_core.each_value do |states|
        states.each_with_index do |state, i|
          states.take(i).each do |earlier|
            break if @block[state.id] != state.id
            try_merge(earlier.id, state.id, members)
          end
        end
      end
      @members = members.each_with_index.select { |_, i| @block[i] == i }.map { |list, i| [i, list] }.to_h
      @ids = @members.keys.sort.each_with_index.map { |b, i| [b, i] }.to_h
      @merged = @ids.keys.map { |b| merged_state(@members[b]) }
    end

    def try_merge(a, b, members)
      return if @never_merges
      block = {}
      root = ->(i) { i = block.fetch(i, @block[i]) while block.fetch(i, @block[i]) != i; i }
      lists = {}
      work = [[a, b]]
      until work.empty?
        x, y = work.shift.map(&root).sort
        next if x == y
        left = lists[x] || members[x]
        right = lists[y] || members[y]
        return unless compatible?(left, right)
        block[y] = x
        lists[x] = left + right
        next if mutated?(:local_compatibility) # forgets the states after this one
        @canonical.states[left[0]].transitions.each { |symbol, to| work << [to, @canonical.states[right[0]].transitions[symbol]] }
      end
      return merge_locally(a, b, members) if mutated?(:local_compatibility)
      block.each_key { |i| @block[i] = root.call(i) }
      lists.each { |i, list| members[i] = list if root.call(i) == i }
    end

    # Merging one pair forces what follows it to be merged too, compatible or not.
    def merge_locally(a, b, members)
      work = [[a, b]]
      until work.empty?
        x, y = work.shift.map { |i| @block[i] }.sort
        next if x == y
        members[y].each { |i| @block[i] = x }
        members[x] += members[y]
        first, second = [x, y].map { |i| @canonical.states[i].transitions }
        first.each { |symbol, to| work << [to, second[symbol]] }
      end
    end

    def compatible?(left, right)
      return true if mutated?(:lalr_merging)
      return false unless mutated?(:ignores_parser_conflicts) || same_actions?(left + right)
      return true if mutated?(:ignores_scanner)
      left.product(right).all? { |a, b| same_selection?(a, b) }
    end

    def same_actions?(states)
      actions = merged_state(states)[:actions]
      states.all? do |id|
        state = @canonical.states[id]
        state.actions.all? { |t, action| action[0] == :shift ? actions[t] && actions[t][0] == :shift : actions[t] == action }
      end
    end

    # Definition 3.4.3 for all inputs
    def same_selection?(a, b)
      names = [a, b].map { |i| @canonical.acceptable(i) }
      names = names.map { |list| scanned(list) } unless mutated?(:merging_ignores_ties)
      if mutated?(:missing_match_is_incompatible)
        return names[0].sort == names[1].sort
      end
      @selections ||= {}
      @selections[names.map(&:sort)] ||= begin
        left, right = names.map { |list| @canonical.scanner.decision(list) }
        queue = [[ScannerOracle::Decision::START] * 2]
        seen = {}
        same = queue.each do |x, y| # grows while iterating
          differs = @spec.dfa.classes.any? do |bytes|
            p = left.step(x, bytes[0])
            q = right.step(y, bytes[0])
            next unless p
            queue << [p.state, q.state] unless seen[[p.state, q.state]]
            seen[[p.state, q.state]] = true
            next if mutated?(:unresolved_is_no_match) && [p, q].any? { |s| s.best == :conflict && s.current.zero? }
            p.best != :none && q.best != :none && [p.best, p.updated && p.current != 0] != [q.best, q.updated && q.current != 0]
          end
          break :no if differs
        end
        same == :no ? :no : :yes
      end == :yes
    end

    # The union of the lookaheads of the members, and the conflicts resolved again.
    def merged_state(ids)
      states = ids.map { |i| @canonical.states[i] }
      complete = states.map(&:complete).reduce { |x, y| x.merge(y) { |_, a, b| a | b } }
      transitions = states[0].transitions
      { ids: ids, transitions: transitions, complete: complete, reads: states[0].reads_token,
        actions: @canonical.resolve(transitions, complete) }
    end

    def acceptable(state)
      actions = state[:actions]
      if mutated?(:nonassoc_error_becomes_shift)
        actions = state[:actions] = actions.map { |t, a| [t, a[0] == :error ? [:shift, state[:transitions][t]] : a] }.to_h
      end
      list = @spec.terminals.select { |t| actions[t] && actions[t][0] != :error }
      if mutated?(:acc_only_shifts)
        list = list.select { |t| actions[t][0] != :reduce }
      elsif mutated?(:acc_with_nonassoc_errors)
        list |= @spec.terminals.select { |t| actions[t] && actions[t][0] == :error }
      elsif mutated?(:acc_from_compressed_table) && (rule = default_rule(state))
        list = list.reject { |t| actions[t] == [:reduce, rule] }
      end
      list
    end

    # ---- resolver (Definitions 3.2.17 to 3.2.20) -----------------------------------------

    def compute_scanner_accepts
      @rows = {}
      @conflicts = []
      @used = {}
      reading_states.each do |state|
        @state_here = state
        @row = @rows[state] = {}
        @names_here = scanned(acceptable(@merged[state]))
        @profiles = Hash.new { |h, k| h[k] = {} }
        @reported = {}
        resolve(0, [], nil)
      end
    end

    def reading_states
      return @merged.each_index.to_a if mutated?(:unreachable_states_too)
      @reading_states ||= Exploration.new(@canonical).reading.keys.map { |c, _| @ids[root(c)] }.uniq.sort
    end

    def root(state)
      @block[state] == state ? state : root(@block[state])
    end

    def resolve(scanner_state, shorter, best)
      work = [[scanner_state, shorter, best, "".b]]
      until work.empty?
        from, shorter, best, input = work.pop
        @next[from].each_with_index.select { |to, _| to }.uniq(&:first).each do |to, byte|
          text = input + byte.chr
          now = @accepts[to] & @names_here
          key = mutated?(:memo_without_profile) ? :any : [shorter, best, now]
          next if @profiles[key][to]
          @profiles[key][to] = true
          winner, replaces = select(shorter, best, now)
          if winner
            @row[to] = winner if replaces || (mutated?(:stores_shorter_winner) && !now.empty?)
          else
            report(shorter, best, now, text)
          end
          winner ||= best if mutated?(:keeps_best_after_conflict)
          work << [to, (shorter | now).sort, winner, text]
        end
      end
    end

    def report(shorter, best, now, text)
      profile = [shorter, best, now]
      return unless now.any? || (shorter.any? && mutated?(:reports_without_match))
      return if @reported[profile] && !mutated?(:repeats_reports)
      @reported[profile] = true
      @conflicts << [shorter, now.sort, @state_here, best, text] unless mutated?(:only_identity_conflicts) && now.size < 2
    end

    # Observation 3.2.18 => [token of the highest precedence match, whether it is the
    # match which ends here]
    def select(shorter, best, now)
      return [best, false] if now.empty?
      quantifier = mutated?(:one_loser_is_enough) ? :any? : :all?
      if best && now.public_send(quantifier) { |t| @length[[best, t]] == :old }
        now.each { |t| use(@length_rules[[best, t]]) }
        return [best, false]
      end
      others = mutated?(:compares_only_with_best) ? [best].compact : shorter
      if mutated?(:layout_always_wins) && (layout = (now & @layout)[0])
        return [layout, true]
      end
      winners = now.select { |t| identity_winner?(t, now) && others.all? { |o| @length[[o, t]] == :new } }
      winners = winners.take(1) if mutated?(:cycle_has_winner)
      return [nil, false] unless winners.size == 1
      winner = winners[0]
      (now - [winner]).each { |t| use(@identity.fetch([t, winner], [])) }
      others.each { |t| use(@length_rules[[t, winner]]) }
      [winner, true]
    end

    def use(declarations)
      declarations.each { |i| @used[i] = true }
    end

    # ---- diagnostics ------------------------------------------------------------------

    def useless_rules
      return [] if mutated?(:useless_rules_unreported)
      @spec.prec_declarations.each_with_index.reject { |_, i| @used[i] }.map(&:first)
    end

    # Definition 3.3.3
    def tie_candidates
      return [] if mutated?(:tie_candidates_unreported)
      sets = reading_states.map { |s| acceptable(@merged[s]) }
      @names.combination(2).select do |a, b|
        @conflicting.call(a, b) && !@ties[a].include?(b) && !@no_tie.call(a, b) &&
          sets.any? { |s| s.include?(a) != s.include?(b) } && !@layout.include?(a) && !@layout.include?(b)
      end.map(&:sort)
    end

    # ---- output -----------------------------------------------------------------------

    def default_rule(state)
      return if state[:actions].any? { |_, a| a[0] == :error }
      rules = state[:actions].values.select { |a| a[0] == :reduce }.map { |a| a[1] }
      rules.uniq.max_by { |r| [rules.count(r), -r] }
    end

    def data
      to = ->(target) { @ids[root(target)] }
      nonterminals = @spec.nonterminals
      {
        "format" => Tables::FORMAT,
        "actions" => @merged.map do |s|
          default = default_rule(s)
          s[:actions].reject { |_, a| a == [:reduce, default] }.map { |t, a| [t, a[0] == :shift ? ["shift", to.call(a[1])] : a.map { |x| x.is_a?(Symbol) ? x.to_s : x }] }.to_h
        end,
        "defaults" => @merged.map { |s| s[:reads] ? default_rule(s) : s[:complete].keys[0] },
        "reads_token" => @merged.map { |s| s[:reads] },
        "gotos" => @merged.map { |s| s[:transitions].select { |symbol, _| nonterminals.include?(symbol) }.map { |symbol, t| [symbol, to.call(t)] }.to_h },
        "scanner" => @next.map { |row| row.each_with_index.select { |t, _| t }.map { |t, b| [b.to_s, t] }.to_h },
        "rows" => @merged.each_index.map { |i| (@rows[i] || {}).map { |s, t| [s.to_s, t] }.to_h },
        "length_precedences" => @length.select { |_, result| result == :new }.keys,
        "acceptable" => @merged.map { |s| acceptable(s) }
      }
    end

    # Section 3.5.1 as [accepted tokens, rules] for the machine
    def fallback
      { next: @next, accepts: @accepts, names: @names, identity: @identity, length: @length }
    end
  end

  module Adapters
    # The generator above, with or without one of its mutations
    class Sample
      def initialize(mutation: nil)
        @mutation = mutation
      end

      def name
        @mutation ? "sample generator with #{@mutation}" : "sample generator"
      end

      def canonical?
        true
      end

      def generate(spec, canonical: false)
        Model.new(spec, mutation: @mutation, canonical: canonical).generate
      end
    end
  end
end
