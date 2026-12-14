# frozen_string_literal: true

module Lrama
  # Compile fixed-lookahead reduction chains to a finite transducer. A row
  # reads ONE original frame. A nonnegative exit continues on its parent.
  class StaticLookahead
    class GenerationError < StandardError; end

    NO = -1
    YES = -2
    LOOP = -3
    GROW = -4
    STUCK = -5

    # This limit selects between two exact representations. It is never
    # used to truncate the analysis or to decide token validity.
    PRODUCT_CELLS = 200_000

    attr_reader :rows, :edges, :live, :product, :nt, :modes

    def initialize(context, product_cells: PRODUCT_CELLS)
      @nt = context.yyntokens
      @n = context.yynstates
      @final = context.yyfinal
      @names = context.yytname
      @lhs = context.yyr1.map { |a| a - @nt }
      @len = context.yyr2
      decode(context)
      @rows = Array.new(@n) { {} }
      @modes = Array.new(@nt)
      @nt.times { |t| compile_token(t) }
      @product = build_product(product_cells)
    end

    private

    # Use the exact precedence-resolved and packed parser rows. Only real
    # GOTO edges belong to the stack graph; default GOTO fillers do not.
    def decode(c)
      pact, check, tab, defaults = c.yypact, c.yycheck, c.yytable, c.yydefact
      pg, dg = c.yypgoto, c.yydefgoto
      default, error, last = c.yypact_ninf, c.yytable_ninf, c.yylast
      @action = pact.each_with_index.map do |base, q|
        Array.new(@nt) do |t|
          j = base + t
          if base != default && j.between?(0, last) && check[j] == t
            raise "zero in explicit action" if tab[j].zero?
            tab[j] == error ? 0 : tab[j]
          else
            -defaults[q]
          end
        end
      end
      @go = c.states.states.map.with_index do |state, q|
        raise "state order" unless state.id == q
        state.nterm_transitions.map do |edge|
          a = edge.next_sym.number - @nt
          j = pg.fetch(a) + q
          r = j.between?(0, last) && check[j] == q ? tab[j] : dg.fetch(a)
          raise GenerationError, "GOTO mismatch at state #{q} for #{edge.next_sym.name}" unless r == c.goto_destination(edge).id
          [a, r]
        end.to_h
      end
      @edges = @action.each_with_index.map { |row, q| (row.select(&:positive?) | @go[q].values).sort }
      @pred = Array.new(@n) { [] }
      @live = [0]
      seen = { 0 => true }
      @live.each do |q|
        @edges[q].each do |r|
          @pred.fetch(r) << q
          @live << r unless seen[r]
          seen[r] = true
        end
      end
    end

    # One token at a time. A mode encodes the token and, while a reduction
    # is pending, its lhs and remaining pop count. Normal modes are 0...nt.
    def compile_token(t)
      @token = t
      @modes[t] = [t, nil, 0]
      @pending = {}
      @solved = {}
      queue = @live.map { |q| [q, t] }
      queue.each do |key|
        q, mode = key
        next if @rows[q].key?(mode)
        # The final state is accepted by yyparse before any query.
        exit_code, peak = q == @final ? [NO, 0] : solve(key)
        if exit_code == LOOP
          raise GenerationError, "nonterminating lookahead at state #{q} for #{@names.fetch(t)}"
        end
        if exit_code == STUCK || (q.zero? && exit_code >= 0)
          raise GenerationError, "invalid lookahead path at state #{q}, terminal #{t}, mode #{mode}"
        end
        @rows[q][mode] = [exit_code, peak]
        if exit_code >= 0
          @pred[q].each { |p| queue << [p, exit_code] unless @rows[p].key?(exit_code) }
        end
      end
      @solved = @pending = nil
    end

    def pending(a, k)
      @pending[[a, k]] ||= begin
        id = @modes.size
        @modes[id] = [@token, a, k]
        id
      end
    end

    def step(q, mode)
      if mode == @token
        action = @action[q][@token]
        return [:exit, action.zero? ? NO : YES] if action >= 0
        a = @lhs.fetch(-action)
        k = @len.fetch(-action)
      else
        _, a, k = @modes.fetch(mode)
      end
      return [:exit, pending(a, k - 1)] if k.positive?

      r = @go[q][a]
      r ? [:push, [r, @token]] : [:exit, STUCK]
    end

    # Iterative DFS over a finite set of pairs. A dependency through a
    # pushed child adds one frame. Its continuation adds zero. A back edge
    # either grows without bound or revisits an identical configuration.
    def solve(start)
      return @solved[start] if @solved.key?(start)

      active = {}
      work = [[start, 0, :visit, nil, 0]]
      until work.empty?
        entry = work.last
        key = entry[0]
        if @solved.key?(key)
          work.pop
          active.delete(key)
          next
        end
        active[key] = work.length - 1
        target = advance(entry)
        next if target.nil? || @solved.key?(target)
        depth = entry[1] + (entry[2] == :child ? 1 : 0)
        if (at = active[target])
          ring = work.drop(at)
          out = ring.first[1] < depth ? [GROW, 0] : [LOOP, ring.map(&:last).max]
          ring.each { |frame| @solved[frame[0]] = out }
        else
          work << [target, depth, :visit, nil, 0]
        end
      end
      @solved.fetch(start)
    end

    # Move an entry of the DFS to its next phase. Returns the pair it waits
    # for, or nil when its own answer is known.
    def advance(entry)
      key, _, phase, dep, peak = entry
      if phase == :visit
        op, arg = step(*key)
        if op == :exit
          @solved[key] = [arg, 0]
          return
        end
        entry[2] = :child
        return entry[3] = arg
      end

      value, dep_peak = @solved.fetch(dep)
      if phase == :child && value >= 0
        entry[2], entry[4] = :resume, dep_peak + 1
        return entry[3] = [key[0], value]
      end

      used = phase == :child ? dep_peak + 1 : [peak, dep_peak].max
      @solved[key] = [value, value == GROW ? 0 : used]
      nil
    end

    # A profile records the peak temporary storage actually reached at
    # each insufficient headroom. Each pop increases headroom by one.
    def compose(value, peak, parent)
      if value >= 0
        answer, used, limits = parent.fetch(value)
        [answer, [peak, used].max, (0...peak).to_a + limits.drop(peak + 1)]
      else
        [value, peak, (0...peak).to_a]
      end
    end

    # Determinize bottom-up, keeping dependent slots as well as public
    # answers. Never merge on the current expected-token set alone.
    def build_product(limit)
      return if @rows.sum(&:size) > limit
      return if @rows.any? { |row| row.any? { |_, (v, _)| v == GROW } }

      ids = {}
      nodes = []
      slots = 0
      add = proc do |q, parent|
        data = @rows[q].transform_values { |value, peak| compose(value, peak, parent) }
        ids[[q, data]] ||= begin
          slots += data.size + @edges[q].size + data.sum { |_, v| v[2].length }
          return nil if slots > limit
          nodes << [q, data, {}]
          nodes.size - 1
        end
      end
      add.call(0, {})
      nodes.each do |q, data, successors|
        @edges[q].each { |r| successors[r] = add.call(r, data) }
      end
      nodes
    end
  end
end
