# frozen_string_literal: true

require_relative "static_lookahead"

module Lrama
  # The generated code contains one of two finite-state machines. Both
  # consume only original LR states and never execute speculative reductions.
  class StaticLookaheadC
    def initialize(table)
      @table = table
    end

    def render
      support + (@table.product ? product : transducer)
    end

    private

    def array(name, values, type = "int")
      raise "lookahead table exceeds signed int range" if values.length > 2_147_483_647 ||
        values.any? { |v| !v.between?(-2_147_483_647, 2_147_483_647) }
      text = values.each_slice(16).map { |xs| "  " + xs.join(", ") }.join(",\n")
      "static const #{type} #{name}[] = {\n#{text}\n};\n"
    end

    def support
      <<~C
        /* Static lookahead. The token is already selected. Keep the original
           depth bound and allocator failure points without copying states. */
        static int
        yy_static_finish (int result, YYPTRDIFF_T used)
        {
          YYPTRDIFF_T size = YYINITDEPTH;
          void *reserved = YY_NULLPTR;
          if (size < 1)
            return YYENOMEM;
          while (size < used)
            {
              void *p;
              size = size <= YYMAXDEPTH / 2 ? 2 * size : YYMAXDEPTH;
              p = YYMALLOC (YY_CAST (YYSIZE_T, size * YYSIZEOF (yy_state_t)));
              if (reserved)
                YYFREE (reserved);
              if (!p)
                return YYENOMEM;
              reserved = p;
            }
          if (reserved)
            YYFREE (reserved);
          return result;
        }
      C
    end

    # Share a sparse, sorted representation of the transition rows.
    def sparse(rows)
      starts = [0]
      keys = []
      targets = []
      rows.each do |row|
        row.sort.each do |key, value|
          keys << key
          targets << value
        end
        starts << keys.length
      end
      array("yy_static_first", starts) +
        array("yy_static_key", keys.empty? ? [0] : keys) +
        array("yy_static_target", targets.empty? ? [0] : targets) + <<~C
          static int
          yy_static_find (int row, int key)
          {
            int lo = yy_static_first[row], hi = yy_static_first[row + 1];
            while (lo < hi)
              {
                int mid = lo + (hi - lo) / 2;
                if (yy_static_key[mid] < key)
                  lo = mid + 1;
                else if (yy_static_key[mid] > key)
                  hi = mid;
                else
                  return yy_static_target[mid];
              }
            /* Missing edges indicate an inconsistent generated table. */
            return -1;
          }
        C
    end

    def product
      nodes = @table.product
      ty = nodes.size < 256 ? "unsigned char" : nodes.size < 65_536 ? "unsigned short" : "unsigned int"
      codes = {}
      probes = []
      nodes.each do |_, slots, _|
        @table.nt.times do |t|
          probes << (codes[slots.fetch(t)] ||= codes.length)
        end
      end
      profiles = [0]
      info = []
      codes.each_key do |value, peak, limits|
        info.concat([value, peak, limits.size, profiles.size])
        profiles.concat(limits)
      end
      sparse(nodes.map(&:last)) + array("yy_static_probe_code", probes) +
        array("yy_static_info", info) + array("yy_static_profiles", profiles) + <<~C
          /* #{nodes.size} bottom-up contexts. ID zero denotes the initial stack.
             This fixed cache is not a parsing limit. Deep prefixes can also
             be reconstructed by folding the very same edge table. */
          typedef #{ty} yy_context_id;
          #ifndef YY_STATIC_CACHE
          # define YY_STATIC_CACHE 10000
          #endif
          #if YY_STATIC_CACHE < 1
          # error YY_STATIC_CACHE must be positive
          #endif

          static void
          yy_static_save (yy_context_id *ids, YYPTRDIFF_T index, int state)
          {
            if (index < YY_STATIC_CACHE)
              {
                int id = 0;
                if (index)
                  id = ids[index - 1] < #{nodes.size} ? yy_static_find (ids[index - 1], state) : -1;
                ids[index] = YY_CAST (yy_context_id, id < 0 ? #{nodes.size} : id);
              }
          }

          static int
          yy_static_decide (const yy_state_t *bottom, const yy_state_t *top,
                            yysymbol_kind_t token, const yy_context_id *ids)
          {
            YYPTRDIFF_T depth = top - bottom + 1, i, room;
            int id = 0;
            const int *info;
            if (depth > YYMAXDEPTH || YY_CAST (unsigned int, token) >= YYNTOKENS)
              return YYENOMEM;
            room = YYMAXDEPTH - depth;
            i = ids ? (depth < YY_STATIC_CACHE ? depth : YY_STATIC_CACHE) : 1;
            if (ids)
              id = ids[i - 1];
            if (id >= #{nodes.size})
              return YYENOMEM;
            for (; i < depth; ++i)
              {
                id = yy_static_find (id, bottom[i]);
                if (id < 0)
                  return YYENOMEM;
              }
            info = yy_static_info + 4 * yy_static_probe_code[id * YYNTOKENS + token];
            if (room < info[2])
              return yy_static_finish (YYENOMEM, yy_static_profiles[info[3] + room]);
            return yy_static_finish (info[0] == #{StaticLookahead::YES}, info[1]);
          }
        C
    end

    # Read one pre-existing stack frame per nonterminal transition.
    # There are no ACTION, GOTO, rule or virtual-stack accesses here.
    def transducer
      codes = {}
      rows = @table.rows.map do |row|
        row.transform_values { |exit| codes[exit] ||= codes.size }
      end
      sparse(rows) + array("yy_static_exit", codes.keys.flatten) + <<~C
        typedef unsigned char yy_context_id;
        #ifndef YY_STATIC_CACHE
        # define YY_STATIC_CACHE 1
        #endif
        #define yy_static_save(Ids, Index, State) ((void) (Ids))
        static int
        yy_static_decide (const yy_state_t *bottom, const yy_state_t *top,
                          yysymbol_kind_t token, const yy_context_id *ids)
        {
          YYPTRDIFF_T depth = top - bottom + 1, used = 0;
          int mode = token;
          (void) ids;
          if (depth > YYMAXDEPTH || YY_CAST (unsigned int, token) >= YYNTOKENS)
            return YYENOMEM;
          while (depth)
            {
              int code = yy_static_find (bottom[depth - 1], mode);
              int peak;
              if (code < 0)
                return YYENOMEM;
              mode = yy_static_exit[2 * code];
              peak = yy_static_exit[2 * code + 1];
              if (mode == #{StaticLookahead::GROW} || peak > YYMAXDEPTH - depth)
                return yy_static_finish (YYENOMEM, YYMAXDEPTH - depth);
              if (peak > used)
                used = peak;
              if (mode < 0)
                return yy_static_finish (mode == #{StaticLookahead::YES}, used);
              --depth;
            }
          return YYENOMEM;
        }
      C
    end
  end
end
