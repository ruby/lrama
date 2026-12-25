# frozen_string_literal: true

require "fileutils"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "../lib/pslr_conformance/model"
require_relative "../lib/pslr_conformance/process_runner"

module PslrConformance
  module Adapters
    # Lrama with `%define lr.type pslr` in pure mode. Reads the tables from the generated C
    # source and the reports from what the command prints, so that the output stage is
    # checked, too. The parser is observed only through hooks which Lrama documents.
    class Lrama
      # `timeout` is for one grammar, in seconds.
      def initialize(root:, defines: [], run: true, keep: nil, timeout: 30)
        @timeout = timeout
        @root = File.expand_path(root)
        raise ArgumentError, "no Lrama in #{@root}" unless File.file?(File.join(@root, "lib/lrama.rb"))
        @defines = defines
        @run = run
        @keep = keep
        @directory = keep || Dir.mktmpdir("pslr-lrama-")
        at_exit { FileUtils.rm_rf(@directory) } unless keep
        @count = 0
        start
      end

      def name
        "Lrama #{@root}"
      end

      # Whether `pslr.tables` exists, which switches merging off
      def canonical?
        File.read(File.join(@root, "lib/lrama/grammar.rb")).include?("canonical-lr")
      end

      def generate(spec, canonical: false, run: @run)
        directory = File.join(@directory, format("%05d-%s", @count += 1, spec.name.gsub(/[^\w-]/, "_")))
        FileUtils.mkdir_p(directory)
        files = %w[parser.y parser.c stderr acceptable.json parser].map { |n| [n, File.join(directory, n)] }.to_h
        File.binwrite(files["parser.y"], source(spec))
        defines = @defines + (canonical ? ["pslr.tables=canonical-lr"] : [])
        arguments = [*defines.map { |d| "-D#{d}" }, "-o", files["parser.c"], files["parser.y"]]
        answer = request("arguments" => arguments, "stderr" => files["stderr"], "acceptable" => files["acceptable.json"], "timeout" => @timeout)
        messages = File.binread(files["stderr"]).force_encoding("UTF-8").scrub
        failed = failure(answer, messages)
        return failed if failed
        tables = tables(spec, File.binread(files["parser.c"]), JSON.parse(File.read(files["acceptable.json"])))
        Product.new(:ok, messages, diagnostics(messages), tables, run ? build(spec, files) : nil)
      ensure
        FileUtils.rm_rf(directory) if directory && !run && @keep.nil?
      end

      # Ends the worker.
      def close
        @input.close
      end

      private

      def failure(answer, messages)
        return Product.new(:crashed, answer["timeout"] ? "timeout" : messages) if answer["timeout"] || answer["signal"] || crash?(answer, messages)
        return Product.new(:rejected, messages, {}) if answer["exit"] == 70
        Product.new(:rejected, messages, diagnostics(messages)) unless answer["exit"].zero?
      end

      def start
        worker = File.join(__dir__, "lrama_worker.rb")
        @input, @output, = Open3.popen2(RbConfig.ruby, "-I", File.join(@root, "lib"), worker)
        raise "the worker did not start" unless @output.gets == "ready\n"
      end

      def request(data)
        @input.puts(JSON.generate(data))
        JSON.parse(@output.gets || raise("the worker died"))
      end

      # Lrama refuses some declarations by an exception which nobody rescues. The message is
      # meant for the user, unlike that of an error in Lrama itself.
      def crash?(answer, messages)
        answer["exit"] == 70 && messages !~ /\A(?:RuntimeError|Lrama::\S+Error): .*(?:%token-pattern|%lex-prec|%lex-tie|%lex-no-tie)/
      end

      # ---- grammar ------------------------------------------------------------------

      def source(spec)
        <<~GRAMMAR
          %define lr.type pslr
          %define api.pslr.lexer generated
          %locations
          %code requires {
          #define YYPSLR_SET_LOCATION(Loc, FirstLine, FirstColumn, LastLine, LastColumn) \\
            trace_token (yypslr_token, yypslr_lexer->input.cursor - yypslr_length, yypslr_length, \\
                         YYPSLR_LAYOUT_TEXT, YYPSLR_LAYOUT_LENGTH, (Loc).first_column = (FirstColumn))
          #define YYSETSTATE_CONTEXT(State) (trace_top = yyssp)
          }
          %code provides {
          #include <stdio.h>
          #include <stdlib.h>
          #include <string.h>
          static const void *trace_top;
          static void trace_token (int, const char *, int, const char *, int, int);
          static int trace_action (int, const char *, int);
          static void trace_layout (int, const char *, int);
          static int yyerror (YYLTYPE *, const char *);
          }
          #{declarations(spec)}
          #{actions(spec)}
          %%
          #{spec.rules.drop(1).map { |r| rule(spec, r) }.join("\n")}
          %%
          #{driver(spec)}
        GRAMMAR
      end

      # The declarations are written again from what was read, so that both notations may
      # differ in details.
      def declarations(spec)
        lines = spec.tokens.reject { |t| t.name.start_with?("'") }.map { |t| t.source ? "%token-pattern #{t.name} /#{t.source}/" : "%token #{t.name}" }
        lines += spec.symbol_sets.map { |name, list| "%symbol-set #{name} #{list.join(' ')}" }
        lines += spec.precedence.group_by { |_, (level, _)| level }.sort.map { |_, list| "%#{list[0][1][1]} #{list.map(&:first).join(' ')}" }
        lines += spec.prec_declarations.map { |list| "%lex-prec #{list.join(' ')}" }
        lines += spec.tie_declarations.map { |kind, list| "%lex-#{kind == :tie ? 'tie' : 'no-tie'} #{list.join(' ')}" }
        (lines << "%start #{spec.rules[0].rhs[0]}").join("\n")
      end

      # A literal can not have an action. Its events come from the location hook.
      def actions(spec)
        spec.terminals.each_with_index.reject { |t, _| t.start_with?("'") }.map do |token, i|
          kind = spec.layout_names.include?(token) ? "layout" : "action"
          "%token-action #{token == Spec::END_TOKEN ? 'YYEOF' : token} { #{'yylval = ' if kind == 'action'}trace_#{kind} (#{i}, yytext, yyleng); }"
        end.join("\n")
      end

      def rule(spec, rule)
        # The default of %prec is the last token with or without a pattern, as everywhere.
        prec = rule.prec && rule.prec != rule.rhs.reverse.find { |s| s == rule.prec } ? "%prec #{rule.prec} " : ""
        prec = "%prec #{rule.prec} " if rule.prec && rule.rhs.reverse.find { |s| s =~ /\A(?:[A-Z']|YYLAYOUT)/ } != rule.prec
        values = spec.token_values(rule.index, rule.rhs.each_index.map { |i| "$#{i + 1}" })
        "#{rule.lhs}: #{rule.rhs.empty? ? '%empty' : rule.rhs.join(' ')} #{prec}{ printf (#{["\"R #{rule.index}#{' %d' * values.size}\\n\"", *values].join(', ')}); };"
      end

      def driver(spec)
        numbers = spec.terminals.each_with_index.map { |t, i| [t == Spec::END_TOKEN ? "YYEOF" : t, i] }
        <<~C
          static const char *trace_input;
          static int trace_offset;
          static int trace_count;

          static void
          trace_hex (const char *text, int length)
          {
            putchar (' ');
            if (!length)
              putchar ('-');
            for (int i = 0; i < length; ++i)
              printf ("%02x", (unsigned char) text[i]);
          }

          static int
          trace_number (int token)
          {
            switch (token)
              {
          #{numbers.map { |t, i| "      case #{t}: return #{i};" }.join("\n")}
              }
            return -1;
          }

          static void
          trace_event (int number, const char *text, int length, const char *layout, int layout_length)
          {
            printf ("T %d", number);
            trace_hex (text, length);
            trace_hex (layout, layout_length);
            putchar ('\\n');
            ++trace_count;
          }

          static int trace_from_action;

          static int
          trace_action (int number, const char *text, int length)
          {
            trace_event (number, text, length, YYPSLR_LAYOUT_TEXT, YYPSLR_LAYOUT_LENGTH);
            trace_from_action = 1;
            return trace_count - 1;
          }

          static void
          trace_token (int token, const char *text, int length, const char *layout, int layout_length, int unused)
          {
            (void) unused;
            trace_offset = (int) (text - trace_input);
            if (!trace_from_action)
              trace_event (trace_number (token), text, length, layout, layout_length);
            trace_from_action = 0;
          }

          static void
          trace_layout (int number, const char *text, int length)
          {
            printf ("L %d", number);
            trace_hex (text, length);
            putchar ('\\n');
          }

          static int
          yyerror (YYLTYPE *location, const char *message)
          {
            static const struct { int number; yysymbol_kind_t kind; } terminals[] = {
          #{numbers.map { |t, i| "    { #{i}, YYTRANSLATE (#{t}) }," }.join("\n")}
            };
            yysymbol_kind_t list[YYNTOKENS];
            yypcontext_t context = { (yy_state_t *) trace_top, YYSYMBOL_YYEMPTY, location };
            int count = yypcontext_expected_tokens (&context, list, YYNTOKENS);
            (void) message;
            printf ("E %d", trace_offset);
            for (int i = 0; i < count; ++i)
              for (size_t j = 0; j < sizeof terminals / sizeof *terminals; ++j)
                if (list[i] == terminals[j].kind)
                  printf (" %d", terminals[j].number);
            putchar ('\\n');
            return 0;
          }

          int
          main (void)
          {
            unsigned char size[4];
            while (fread (size, 1, 4, stdin) == 4)
              {
                size_t length = size[0] | size[1] << 8 | size[2] << 16 | (size_t) size[3] << 24;
                char *input = malloc (length + 1);
                if (fread (input, 1, length, stdin) != length)
                  return 3;
                /* Reading beyond the end shows up as a wrong token. */
                input[length] = 'a';
                trace_input = input;
                trace_count = 0;
                yypslr_set_input (input, length);
                puts (yyparse () ? "." : "A\\n.");
                fflush (stdout);
                free (input);
              }
            return 0;
          }
        C
      end

      # ---- results ------------------------------------------------------------------

      def diagnostics(messages)
        names = ->(text) { text == "(none)" ? [] : text.split(", ") }
        conflict = /conflict in state (\w+),.*?(?: witness input: (".*?");)? shorter matches: (.*?); selected shorter token: (.*?); current matches: (.*?); add an/
        { conflicts: messages.scan(conflict).map { |state, input, a, best, b| [names.call(a), names.call(b), state, best, input && input.undump] },
          useless: messages.scan(/useless %lex-prec rule at line \d+: (\S+) (\S+) (\S+) does not/),
          tie_candidates: messages.scan(/PSLR lexical tie candidate: (\S+) and (\S+) have/).map(&:sort) }
      end

      def tables(spec, source, acceptable)
        array = ->(name) { source[/^static const [\w ]+ #{name}\[[^=]*=\s*\{(.*?)\n?\};/m, 1].gsub(%r{/\*.*?\*/}m, "") }
        numbers = ->(name) { array.call(name).scan(/-?\d+/).map(&:to_i) }
        matrix = ->(name) { array.call(name).scan(/\{([^{}]*)\}/).map { |(row)| row.scan(/-?\d+/).map(&:to_i) } }
        macro = ->(name) { Integer(source[/^#define #{name}\s+\(?(-?\d+)/, 1]) }
        pact, defact, table, check, r1, rbase, rgoto = %w[yypact yydefact yytable yycheck yyr1 yyrbase yyrgoto].map(&numbers)
        translate = numbers.call("yytranslate")
        last, ninf, error, token_count, final = %w[YYLAST YYPACT_NINF YYTABLE_NINF YYNTOKENS YYFINAL].map(&macro)
        names = source[/yytname\[\] =\s*\{(.*?)\};/m, 1].scan(/"((?:\\.|[^"\\])*)"/).map { |(s)| s.gsub(/\\(.)/) { $1 } }
        names[0] = Spec::END_TOKEN
        terminals = (0...token_count).select { |i| spec.terminal?(names[i]) }
        entry = lambda do |base, column|
          index = base + column
          index.between?(0, last) && check[index] == column ? table[index] : nil
        end
        raise "#{r1.size - 1} rules in the parser, #{spec.rules.size} in the grammar" unless r1.size - 1 == spec.rules.size

        # The tables have the gotos of a symbol once for each of its rules.
        goto_rows = (1...r1.size).group_by { |r| r1[r] }.sort.map do |symbol, rules|
          rows = rules.map { |r| [rbase[r], rgoto[r]] }.uniq
          raise "the rules of #{names[symbol]} differ in their gotos" unless rows.size == 1
          [names[symbol], *rows[0]]
        end

        accept = matrix.call("yyaccept")
        accepts = numbers.call("yyacceptrow").map { |row| ->(t) { accept[row][t / 8][t % 8] == 1 } }
        actions = pact.each_with_index.map do |base, state|
          terminals.map do |t|
            value = base == ninf ? nil : entry.call(base, t)
            # A default reduction happens only on a token which the state accepts.
            next [names[t], ["error"]] if base != ninf && value.nil? && !accepts[state].call(t)
            next unless value
            action = value > 0 ? (value == final ? ["accept"] : ["shift", value]) : value.zero? || value == error ? ["error"] : ["reduce", -value - 1]
            [names[t], action]
          end.compact.to_h
        end
        gotos = pact.each_index.map do |state|
          goto_rows.map do |name, base, default|
            index = base + state
            [name, index.between?(0, last) && check[index] == state ? table[index] : default]
          end.to_h
        end
        patterns = numbers.call("yy_token_pattern_to_token_id").map { |id| names[translate.fetch(id)] }
        accepting = numbers.call("yy_state_to_accepting").each_with_index.reject { |a, _| a < 0 }.map(&:last)
        shared = matrix.call("yy_scanner_accepts").map do |row|
          row.each_with_index.reject { |p, _| p < 0 }.map { |p, i| [accepting[i].to_s, patterns[p]] }.to_h
        end
        rows = numbers.call("yy_scanner_row").map { |row| shared[row] }
        lengths = matrix.call("yy_pslr_length_precedes")
        Tables.new(spec,
                   "format" => Tables::FORMAT, "actions" => actions,
                   "defaults" => defact.map { |r| r.zero? ? nil : r - 1 },
                   "reads_token" => pact.map { |base| base != ninf },
                   "gotos" => gotos,
                   "scanner" => matrix.call("yy_scanner_transition").map { |row| row.each_with_index.reject { |t, _| t < 0 }.map { |t, b| [b.to_s, t] }.to_h },
                   "rows" => rows,
                   "length_precedences" => patterns.each_index.to_a.product(patterns.each_index.to_a).select { |a, b| lengths[a][b] == 1 }.map { |a, b| [patterns[a], patterns[b]] },
                   "acceptable" => acceptable.map { |list| list.map { |n| n == "YYEOF" ? Spec::END_TOKEN : n } })
      end

      def build(spec, files)
        output, status = Open3.capture2e(ENV.fetch("CC", "cc"), "-std=gnu11", "-w", "-o", files["parser"], files["parser.c"])
        raise "the generated parser does not compile: #{output.lines.first(5).join}" unless status.success?
        ProcessRunner.new(files["parser"], spec.terminals)
      end
    end
  end
end
