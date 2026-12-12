# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module ErrorReporting
    module Codegen
      class C
        # @rbs!
        #   interface _ParserParameters
        #     def parse_param: () -> String
        #   end

        # @rbs (Syntax::Spec spec, Machine machine, GrammarView view, bool locations, String path) -> void
        def initialize(spec, machine, view, locations, path)
          @spec = spec
          @machine = machine
          @view = view
          @locations = locations
          @path = path
          @needs_values = @needs_locations = false
          names = {} #: Hash[String, bool]
          @bodies = @spec.rules.map.with_index do |rule, r|
            error(rule.line, "duplicate rule #{rule.name}") if names[rule.name]
            names[rule.name] = true
            check_start(rule.start, rule.line) if rule.start
            rule.clauses.map.with_index do |clause, c|
              action(clause, variants(@machine.patterns[r][c]))
            end
          end
        end

        # @rbs () -> bool
        def shifted_state_only?
          !@machine.shifted_lengths.nil?
        end

        # @rbs () -> bool
        def needs_values?
          @needs_values
        end

        # @rbs () -> bool
        def needs_locations?
          @needs_locations
        end

        # @rbs (_ParserParameters output) -> String
        def render(output)
          declarations = [] #: Array[String]
          multiple = @spec.rules.size > 1
          rules = @spec.rules.map.with_index do |rule, r|
            params = [output.parse_param, rule.params].compact.map(&:strip).reject { |p| p.empty? || p == "void" }
            formals = (["const yypcontext_t *yyctx"] + params).join(", ")
            name = "yysyntax_diagnostic_#{rule.name}"
            declarations << "static int #{name} (#{formals});"
            function = multiple ? "YYSYNTAXDIAG_RULE(#{rule.name})" : name
            clauses = rule.clauses.map.with_index do |clause, c|
              render_clause(clause, variants(@machine.patterns[r][c]), @bodies[r][c], c)
            end
            <<~C
              YY_ATTRIBUTE_UNUSED
              static int #{function} (#{formals})
              {
              #{clauses.join}
                return 0;
              }
            C
          end
          if multiple
            # Class scope makes later rules visible in C++ without repeating default arguments.
            aliases = @spec.rules.map do |rule|
              "#define yysyntax_diagnostic_#{rule.name} yysyntaxdiag_rules::yysyntaxdiag_rule_#{rule.name}"
            end
            opening = ["#ifdef __cplusplus", *aliases, "#define YYSYNTAXDIAG_RULE(name) yysyntaxdiag_rule_##name",
                       "namespace {", "struct yysyntaxdiag_rules {", "#else",
                       "#define YYSYNTAXDIAG_RULE(name) yysyntax_diagnostic_##name", *declarations, "#endif"].join("\n")
            closing = "#ifdef __cplusplus\n};\n}\n#endif\n#undef YYSYNTAXDIAG_RULE"
          end
          [@spec.prologue, @machine.render_c, opening, *rules, closing, @spec.epilogue].compact.join("\n")
        end

        # @rbs (Array[Integer] stack, Integer lookahead) -> Array[String]
        def matches(stack, lookahead)
          matches = [] #: Array[String]
          @spec.rules.each_with_index do |rule, r|
            rule.clauses.each_with_index do |clause, c|
              match = @machine.match_clause(@machine.patterns[r][c], stack, lookahead)
              next unless match
              pattern, captures = match
              frames = pattern.captures.map do |name, slot|
                first, last = captures.fetch(slot)
                "#{name}=#{first}..#{last}" if first && first >= 0
              end.compact
              matches << (["#{rule.name} clause #{c + 1}"] + frames).join(" ")
            end
          end
          matches
        end

        private

        # @rbs (Array[Machine::Pattern] patterns) -> Array[Machine::Pattern]
        def variants(patterns)
          patterns.flat_map { |pattern| pattern.variants || [pattern] }
        end

        # @rbs (Integer line, String message) -> bot
        def error(line, message)
          raise Error, "#{@path}:#{line}: #{message}"
        end

        # @rbs (String start, Integer line) -> void
        def check_start(start, line)
          return if @view.symbol_number(start) == @view.symbol_number(@view.start_name)
          error(line, "start symbol is #{@view.start_name}, got #{start}")
        rescue ArgumentError => e
          error(line, e.message)
        end

        # @rbs (Syntax::Clause clause, Array[Machine::Pattern] patterns, String body, Integer index) -> String
        def render_clause(clause, patterns, body, index)
          label = "yysyntaxdiag_next_clause_#{index}"
          code = [] #: Array[String]
          code << "#define YYSYNTAX_DIAGNOSTIC_REJECT goto #{label}" if clause.partial
          count = [1, *patterns.map { |p| p.captures.size }].max || 1
          scratch = patterns.size > 1 ? "yysyntaxdiag_candidate" : "yysyntaxdiag_caps"
          code << "  {"
          code << "    yysyntaxdiag_capture yysyntaxdiag_caps[#{count}];"
          code << "    yysyntaxdiag_capture yysyntaxdiag_candidate[#{count}];" if patterns.size > 1
          code << "    int yysyntaxdiag_pattern = yysyntaxdiag_choose (yyctx, #{patterns.fetch(0).id}, #{patterns.size}, yysyntaxdiag_caps, #{scratch});"
          code << "    if (yysyntaxdiag_pattern == YYENOMEM) return YYENOMEM;"
          code << "    if (yysyntaxdiag_pattern)"
          code << "      {"
          code << body
          code << "        return 1;"
          code << "      }"
          code << "  }"
          if clause.partial
            code << "#undef YYSYNTAX_DIAGNOSTIC_REJECT"
            code << "  goto #{label};\n#{label}: ;"
          end
          code.join("\n") + "\n"
        end

        # @rbs (Syntax::Clause clause, Array[Machine::Pattern] patterns) -> String
        def action(clause, patterns)
          declarations = {} #: Hash[String, String]
          locations = {} #: Hash[String, String]
          code = Syntax::Lexer.rewrite_references(clause.action) do |kind, name, explicit_tag|
            unless patterns.all? { |pattern| pattern.guaranteed_captures.include?(name) }
              error(clause.line, "capture #{name} is not bound on every alternative")
            end
            index = capture_index(name, patterns, declarations)
            reduced = patterns.select { |pattern| pattern.capture_symbols[name].nil? }.map { |pattern| pattern.id + 1 }
            if kind == :location
              error(clause.line, "@#{name} requires %locations") unless @locations
              @needs_locations = true
              location_reference(name, index, reduced, patterns.size, declarations, locations)
            else
              error(clause.line, "reduction capture #{name} has only a location") unless reduced.empty?
              @needs_values = true
              tag = explicit_tag || inferred_tag(patterns, name, clause)
              "((*yysyntaxdiag_value (yyctx, yysyntaxdiag_caps[#{index}].last))#{".#{tag}" if tag})"
            end
          end
          body = ["#line #{clause.action_line} #{@path.dump}", "{#{code}}", "#line [@oline@] [@ofile@]"]
          (declarations.values + locations.values + body).join("\n")
        end

        # @rbs (String name, Array[Machine::Pattern] patterns, Hash[String, String] declarations) -> String
        def capture_index(name, patterns, declarations)
          slots = patterns.map { |pattern| pattern.captures.fetch(name) }
          return slots.fetch(0).to_s if slots.uniq.size == 1
          table = "yysyntaxdiag_slots_#{name}"
          declarations[table] = "static const int #{table}[] = {#{slots.join(', ')}};"
          "#{table}[yysyntaxdiag_pattern - #{patterns.fetch(0).id + 1}]"
        end

        # @rbs (String name, String index, Array[Integer] reduced, Integer count,
        #       Hash[String, String] declarations, Hash[String, String] locations) -> String
        def location_reference(name, index, reduced, count, declarations, locations)
          pointer = "yysyntaxdiag_location (yyctx, yysyntaxdiag_caps[#{index}].last)"
          return "(*#{pointer})" if reduced.empty?

          range = "yysyntaxdiag_range_#{name}"
          declarations[range] = "YYLTYPE #{range};"
          setup = range_location(range, index)
          if reduced.size == count
            locations[name] = setup
            return range
          end

          location = "yysyntaxdiag_loc_#{name}"
          declarations[location] = "const YYLTYPE *#{location};"
          condition = reduced.map { |id| "yysyntaxdiag_pattern == #{id}" }.join(" || ")
          locations[name] = <<~C
            if (#{condition})
              {
                #{setup}
                #{location} = &#{range};
              }
            else
              #{location} = #{pointer};
          C
          "(*#{location})"
        end

        # @rbs (Array[Machine::Pattern] patterns, String name, Syntax::Clause clause) -> String?
        def inferred_tag(patterns, name, clause)
          tags = patterns.flat_map { |p| Array(p.capture_symbols[name]) }.uniq.map { |n| @view.symbol_tag(n) }.uniq
          error(clause.line, "ambiguous type for $#{name}; use an explicit tag") if tags.size > 1
          tags.first
        end

        # @rbs (String range, String index) -> String
        def range_location(range, index)
          <<~C
            {
              YYPTRDIFF_T yysyntaxdiag_first = yysyntaxdiag_caps[#{index}].first;
              YYPTRDIFF_T yysyntaxdiag_last = yysyntaxdiag_caps[#{index}].last;
              YYLTYPE yysyntaxdiag_rhs[3];
              yysyntaxdiag_rhs[0] = *yysyntaxdiag_location (yyctx, yysyntaxdiag_first > 0 ? yysyntaxdiag_first - 1 : 0);
              if (yysyntaxdiag_first <= yysyntaxdiag_last)
                {
                  yysyntaxdiag_rhs[1] = *yysyntaxdiag_location (yyctx, yysyntaxdiag_first);
                  yysyntaxdiag_rhs[2] = *yysyntaxdiag_location (yyctx, yysyntaxdiag_last);
                  YYLLOC_DEFAULT (#{range}, yysyntaxdiag_rhs, 2);
                }
              else
                {
                  YYLLOC_DEFAULT (#{range}, yysyntaxdiag_rhs, 0);
                }
            }
          C
        end
      end
    end
  end
end
