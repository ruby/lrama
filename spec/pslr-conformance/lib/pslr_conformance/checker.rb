# frozen_string_literal: true

require_relative "inputs"
require_relative "reference_machine"
require_relative "tables"

module PslrConformance
  # What an adapter returns for one grammar.
  #
  #   status       :ok, :rejected (the generator refused the grammar) or :crashed
  #   messages     what the generator printed
  #   diagnostics  { conflicts: [[shorter tokens, tokens at the end, parser state, best
  #                shorter token, an input]], where the last three can be left out,
  #                useless: [[left, operator, right]], tie_candidates: [[a, b]] }, where
  #                a missing key means that the adapter does not know
  #   tables       Tables, or nil when the generator wrote none
  #   runner       has run_all(inputs) => lists of events like those of ReferenceMachine
  Product = Struct.new(:status, :messages, :diagnostics, :tables, :runner)

  # Compares what a generator made of one grammar with the reference. The names of the
  # checks are those of catalog/checks.yml.
  class Checker
    Failure = Struct.new(:check, :grammar, :message)

    CHECKS = %i[verdict conflicts actions scan size useless ties run error expected layout values fallback].freeze
    RUNS = %i[run error expected layout values fallback].freeze

    attr_reader :results, :canonical

    # `states` is an optional number of states which the grammar must have. `merged` is false
    # for tables without merging, which must choose the same token for an error, too. `lac`
    # is false for a generator which does not check lookaheads with an exploratory parse.
    def initialize(spec, product, limit: 1500, states: nil, canonical: nil, merged: true, lac: true, inputs: [])
      @spec = spec
      @product = product
      @canonical = canonical || Canonical.new(spec)
      @limit = limit
      @states = states
      @merged = merged
      @lac = lac
      @more_inputs = inputs
      @results = {}
      check
    end

    def failures
      @results.values.flatten.grep(Failure)
    end

    # :accept, :reject, or :either where the choice is open: declarations which contradict
    # each other but decide nothing (D-04, D-05), and conflicts in states which can only be
    # seen to be out of reach by following the parser (D-03).
    def expected_verdict
      @expected_verdict ||= begin
        rules = @canonical.rules
        if conflicts.any? || invalid?(rules) then :reject
        elsif rules.contradictions.any? || rules.self_pairs_from_sets.any? || rules.tie_disagreement? || conflicts_in(@canonical.connected).any? then :either
        else :accept
        end
      end
    end

    # The unresolved conflicts in the states which some string of tokens reaches
    def conflicts
      @conflicts ||= conflicts_in(reading.keys.map(&:first).uniq)
    end

    private

    # Declarations which must be refused whether they decide something or not
    def invalid?(rules)
      rules.explicit_self_pairs.any? || rules.no_tie_contradicted? ||
        @spec.tokens.any? { |t| t.source.nil? || Regex.nullable?(t.term) }
    end

    def conflicts_in(states)
      states.flat_map { |c| @canonical.reads_token?(c) ? @canonical.decision(c).conflicts : [] }.uniq { |c| [c.shorter, c.current] }
    end

    def reading
      @reading ||= Exploration.new(@canonical).reading
    end

    def pass(check)
      @results[check] ||= []
    end

    def fail(check, message)
      pass(check) << Failure.new(check, @spec.name, message)
    end

    def skip(checks, reason)
      checks.each { |c| @results[c] = reason }
    end

    def check
      pass(:verdict)
      check_verdict
      check_diagnostics
      if @product.status != :ok || expected_verdict == :reject
        return skip(CHECKS - @results.keys, "not generated")
      end
      @product.tables ? check_tables : skip(%i[actions scan size ties], "the adapter returns no tables")
      check_useless
      @product.runner ? check_runs : skip(RUNS, "the adapter returns no parser to run")
    end

    # ---- generation -------------------------------------------------------------------

    def check_verdict
      case @product.status
      when :crashed then fail(:verdict, "the generator crashed: #{@product.messages.to_s.lines.first(3).join.strip}")
      when :ok
        fail(:verdict, "accepted a grammar which must be refused (#{reason_to_reject})") if expected_verdict == :reject
      when :rejected
        fail(:verdict, "refused a grammar which must be accepted: #{@product.messages.to_s.lines.first.to_s.strip}") if expected_verdict == :accept
      end
    end

    def reason_to_reject
      return "unresolved conflict: #{conflicts.first}" if conflicts.any?
      "a declaration or a pattern is invalid"
    end

    def check_diagnostics
      found = @product.diagnostics && @product.diagnostics[:conflicts]
      return skip([:conflicts], "the adapter returns no list of conflicts") if found.nil? || (@product.status == :ok && conflicts.any?)
      pass(:conflicts)
      check_reported(found) unless @product.status == :rejected && found.empty? && conflicts.empty?
    end

    def check_reported(found)
      repeated = found.group_by { |f| f.first(4) }.values.find { |list| list.size > 1 && list[0][2] }
      fail(:conflicts, "reported a conflict #{repeated.size} times: #{describe_conflict(repeated[0])}") if repeated
      empty = found.find { |f| f[1].empty? }
      fail(:conflicts, "reported although no token matches at the end of the input: #{describe_conflict(empty)}") if empty
      # A merged state may show the tokens of several contexts at once (section 3.4.3).
      missing = conflicts.reject { |c| found.any? { |f| (c.shorter - f[0]).empty? && (c.current - f[1]).empty? } }
      fail(:conflicts, "conflict which is not reported: #{missing.first}") if missing.any?
      needless = found.reject { |shorter, current, _, best| current.empty? || @canonical.scanner.unresolved?(shorter, @spec.token_index(best) && best, current) }
      fail(:conflicts, "reported conflict which the rules resolve: #{describe_conflict(needless.first)}") if needless.any?
      phantom = (found - needless).find { |f| f[4] && phantom?(f) }
      fail(:conflicts, "reported a conflict which happens in no context for #{phantom[4].inspect}: #{describe_conflict(phantom)}") if phantom
    end

    # States where no match wins may be merged with each other, but not with a state where
    # one wins. So all tokens of a report come from states which are unresolved, too.
    def phantom?((shorter, current, _, _, input))
      reported = shorter | current
      seen = @canonical.connected.flat_map do |state|
        names = @canonical.scanned(state)
        next [] unless @canonical.reads_token?(state) && @canonical.scanner.select(input, names).kind == :conflict
        tokens = @canonical.scanner.matches(input, names).map(&:last).uniq
        (tokens - reported).empty? ? tokens : []
      end
      (reported - seen).any?
    end

    # ---- all inputs -------------------------------------------------------------------

    def check_tables
      exploration = Exploration.new(@canonical, @product.tables)
      pass(:actions)
      exploration.violations.first(3).each { |v| fail(:actions, "#{v.kind}: #{v}") }
      pass(:scan)
      # After a wrong action the pairs of states mean nothing.
      if exploration.violations.empty?
        exploration.reading.each { |(c, m), tokens| check_scan(c, m, tokens) }
      end
      check_size
      check_ties(exploration.reading.keys.map(&:last).uniq)
    end

    # Follows the decisions of the reference and of the tables for every input at once.
    # Any prefix can be a whole input, so that they must agree after every byte.
    def check_scan(state, parser_state, before)
      @scanned ||= {}
      decision = @canonical.decision(state)
      key = [decision.mask, parser_state]
      return if @scanned[key]
      @scanned[key] = true
      accepted = decision.names(decision.mask)
      tables = @product.tables
      queue = [[ScannerOracle::Decision::START, [0, nil], "".b]]
      seen = { queue[0].first(2) => true }
      until queue.empty?
        reference, actual, input = queue.shift
        byte_classes.each do |byte|
          text = input + byte.chr
          step = reference && decision.step(reference, byte)
          following, updated = tables.scan_step(parser_state, actual, byte)
          best = step ? step.best : (reference ? reference[2] : :none)
          message = mismatch(best, step && step.updated && step.current != 0, following[1], updated, accepted)
          if message
            return fail(:scan, "state #{parser_state} (after #{before.empty? ? 'the start' : before.join(' ')}) with input #{text.inspect}: #{message}")
          end
          next if step.nil? # nothing can match beyond this byte
          node = [step.state, following]
          next if seen[node]
          seen[node] = true
          queue << [*node, text]
        end
      end
    end

    def mismatch(expected, expected_updated, actual, actual_updated, accepted)
      case expected
      when :conflict then nil
      when :none then "selected #{actual} although it does not match" if actual && accepted.include?(actual)
      else
        return "expected #{expected}, got #{actual || 'no match'}" unless expected == actual
        return if (expected_updated ? true : false) == actual_updated
        "wrong length of #{expected}"
      end
    end

    def byte_classes
      @byte_classes ||= Dfa.byte_classes(@spec.dfa.transitions, @product.tables.scanner).map(&:first)
    end

    def check_size
      pass(:size)
      size = @product.tables.size
      # A generator may leave out the states which are not connected any more (decision D-14).
      connected = @canonical.connected | @canonical.states.map { |s| s.transitions[Spec::END_TOKEN] }.compact
      counts = [@canonical.states.each_index, connected].map { |ids| [@canonical.lalr_size(ids), ids.size] }.uniq
      if @merged
        # Some generators have a state after the end token, others have not.
        unless counts.any? { |least, most| size.between?(least, most + 1) }
          fail(:size, "#{size} states are not #{counts.map { |least, most| "between the #{least} of LALR(1) and the #{most} of canonical LR(1)" }.join(', or ')}")
        end
      elsif counts.none? { |_, most| size == most }
        fail(:size, "#{size} states instead of #{counts.map(&:last).join(' or ')}")
      end
      fail(:size, "#{size} states instead of #{@states}") if @states && size != @states
    end

    # ---- reports ----------------------------------------------------------------------

    # Definition 3.3.3. It does not say whether ties count in acc, nor whether a state
    # counts which never reads a token, so that pairs which differ by that are open. So are
    # pairs with a layout token, which is accepted everywhere (D-08).
    def check_ties(parser_states)
      found = @product.diagnostics && @product.diagnostics[:tie_candidates]
      return skip([:ties], "the adapter returns no tie candidates") unless found && @product.tables.acceptable
      pass(:ties)
      rules = @canonical.rules
      all = @product.tables.acceptable
      few = parser_states.map { |s| all[s] }
      tied = ->(sets) { sets.map { |list| rules.with_ties(list) } }
      @spec.tokens.map(&:name).reject { |n| n.start_with?("YYLAYOUT") }.combination(2) do |a, b|
        one_sided = ->(sets) { sets.any? { |s| s.include?(a) != s.include?(b) } }
        candidate = rules.conflicting?(a, b) && !rules.tied?(a, b) && !rules.no_tie?(a, b)
        reported = found.include?([a, b].sort)
        fail(:ties, "does not report the candidate #{a} and #{b}") if candidate && !reported && [few, tied.call(few)].all?(&one_sided)
        fail(:ties, "reported #{a} and #{b}, which are no candidate") if reported && !(candidate && [all, tied.call(all)].any?(&one_sided))
      end
    end

    # Section 3.2.1: a declaration which decides no conflict is reported. It is open whether
    # states count which never read a token. Declarations with sets or with the same meaning
    # as another one are left out (D-09).
    def check_useless
      found = @product.diagnostics && @product.diagnostics[:useless]
      return skip([:useless], "the adapter returns no list of useless rules") unless found
      pass(:useless)
      used = used_declarations(reading.keys.map { |c, _| @canonical.scanned(c) })
      anywhere = @canonical.states.map { |s| @canonical.scanned(s.id) }
      if @product.tables && @product.tables.acceptable
        anywhere += @product.tables.acceptable.map { |list| @canonical.rules.with_ties(list) | @spec.layout_names }
      end
      used_anywhere = used_declarations(anywhere)
      meanings = @canonical.rules.pairs.group_by(&:declaration).transform_values { |pairs| pairs.map { |p| [[p.left, p.right].sort, p.operator] } }
      @spec.prec_declarations.each_with_index do |(left, operator, right), i|
        next if [left, right].any? { |o| o == "yyall" || @spec.symbol_sets.key?(o) }
        next if meanings.any? { |j, list| j != i && list.any? { |pair, _| pair == [left, right].sort } }
        reported = found.include?([left, operator, right])
        fail(:useless, "does not report the useless #{left} #{operator} #{right}") if !used_anywhere[i] && !reported
        fail(:useless, "reported #{left} #{operator} #{right}, which is used") if used[i] && reported
      end
    end

    def used_declarations(accepted)
      used = {}
      rules = @canonical.rules
      accepted.map(&:sort).uniq.map { |names| @canonical.scanner.decision(names) }.each do |decision|
        decision.each_step do |step, _|
          next unless step.best.is_a?(String) && step.current != 0
          now = decision.names(step.current) - [step.best]
          list =
            if step.updated
              now.map { |t| [t, 0] } + decision.names(step.shorter).map { |t| [t, 1] }
            else
              decision.names(step.current).map { |t| [t, -1] }
            end
          list.each { |t, order| (rules.winning_rules(step.best, t, order) - [:default]).each { |p| used[p.declaration] = true } }
        end
      end
      used
    end

    # ---- running the parser -----------------------------------------------------------

    def check_runs
      RUNS.each { |c| pass(c) }
      return skip(RUNS, "reductions of this grammar do not end") if @canonical.endless?
      reference = ReferenceMachine.new(@canonical)
      inputs = (@more_inputs + Inputs.new(@canonical, reading: reading).list(@limit)).uniq
      results = @product.runner.run_all(inputs)
      has_values = results.any? { |events| values(events).any?(&:any?) }
      results.each_with_index do |actual, i|
        expected = reference.run(inputs[i])
        skip([:values], "the adapter returns no token values") if !has_values && values(expected).any?(&:any?)
        next if actual == expected
        check, message = difference(inputs[i], expected, actual, reference.open)
        next if check.nil? || @results[check].is_a?(String) || @results[check].size >= 3
        fail(check, "#{inputs[i].inspect}: #{message}")
      end
    end

    def difference(input, expected, actual, open)
      kind = expected.last == ["A"] ? :run : :error
      if open.any? # the last token is an error whatever it is
        at = expected.rindex { |e| e[0] == "T" }
        token = actual[at]
        other = expected[at]
        if token && token[0] == "T" && token.first(3) != other.first(3)
          return [:fallback, "expected #{describe(other)}, got #{describe(token)}"] unless allowed?(input, open, token)
          expected = expected.dup
          expected[at] = [*token.first(3), other[3]]
        end
      end
      compare(kind, expected, actual)
    end

    def compare(kind, expected, actual)
      actual = without_late_reductions(expected, actual) if late_errors?
      return [kind, "expected #{summary(expected)}, got #{summary(actual)}"] unless plain(expected) == plain(actual)
      unless values(expected) == values(actual)
        return [:values, "expected the values #{values(expected).inspect} in rule actions, got #{values(actual).inspect}"]
      end
      if expected.last != actual.last
        return [:expected, "expected tokens must be #{expected.last[2].join(' ')}, got #{actual.last[2].join(' ')}"]
      end
      [:layout, "expected #{layout_summary(expected)}, got #{layout_summary(actual)}"] unless layout(expected) == layout(actual)
    end

    # Without LAC, merged states and actions which `%nonassoc` removed may let reductions
    # happen before an error is noticed. Nothing else may delay it (D-15).
    def late_errors?
      !@lac && (mergeable? || @spec.precedence.any? { |_, (_, kind)| kind == :nonassoc })
    end

    # Leaves out the reductions between the last token and its error, and the expected
    # tokens, which depend on them. The tokens and the offset of the error stay.
    def without_late_reductions(expected, actual)
      return actual unless expected.last[0] == "E" && actual.last[0] == "E"
      read = actual.rindex { |e| e[0] == "T" }
      return actual unless read && actual[(read + 1)...-1].all? { |e| e[0] == "R" }
      actual[0..read] << [*actual.last.first(2), expected.last[2]]
    end

    def mergeable?
      @merged && @canonical.lalr_size != @canonical.states.size
    end

    # Only a state which was not merged must follow section 3.5.1 to the letter. A merged
    # state may offer a token of another context, which must still match (D-06).
    def allowed?(input, open, token)
      position, reason = open.first
      return false if reason == :merging && !mergeable?
      rest = input.b.byteslice(position..-1)
      @canonical.scanner.matches(rest, @spec.tokens.map(&:name)).include?([token[2].size / 2, token[1]])
    end

    # Without the texts of layout, the expected tokens and the values of tokens
    def plain(events)
      events.reject { |e| e[0] == "L" }.map { |e| e[0] == "T" ? e.first(3) : e.first(2) }
    end

    def values(events)
      events.select { |e| e[0] == "R" }.map { |e| e[2] }
    end

    def layout(events)
      events.select { |e| %w[L T].include?(e[0]) }.map { |e| e[0] == "L" ? e : e[3] }
    end

    def describe_conflict((shorter, current))
      "shorter matches: #{shorter.empty? ? 'none' : shorter.join(' ')}, matches at the end: #{current.join(' ')}"
    end

    def layout_summary(events)
      events.select { |e| %w[L T].include?(e[0]) }.map { |e| e[0] == "L" ? describe(e) : "#{e[1]} after #{[e[3].to_s].pack('H*').inspect}" }.join(" ")
    end

    def describe(token)
      "#{token[1]}(#{[token[2]].pack('H*').inspect[1..-2]})"
    end

    def summary(events)
      events.map { |e| { "T" => -> { describe(e) }, "R" => -> { "r#{e[1]}" }, "E" => -> { "error@#{e[1]}" }, "A" => -> { "ok" }, "L" => -> { "_" } }.fetch(e[0]) { -> { e.join(":") } }.call }.join(" ")
    end
  end
end
