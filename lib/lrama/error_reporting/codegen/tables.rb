# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  module ErrorReporting
    module Codegen
      class Tables
        # @rbs (Array[Machine::Pattern] patterns) -> void
        def initialize(patterns)
          @data = [] #: Array[Integer]
          @offsets = {} #: Hash[Array[Integer], Integer]
          @rows = [] #: Array[Integer]
          @patterns = patterns.map { |pattern| pack(pattern) }
        end

        # @rbs () -> String
        def render
          tables = { "data" => @data, "rows" => @rows, "patterns" => @patterns.flatten }
          declarations = tables.map do |name, numbers|
            numbers = [0] if numbers.empty?
            type = case numbers.max
                   when 0..255 then "yytype_uint8"
                   when 256..65535 then "yytype_uint16"
                   else "int"
                   end
            rows = numbers.each_slice(14).map { |xs| "  " + xs.join(", ") }.join(",\n")
            "static const #{type} yysyntaxdiag_#{name}[] = {\n#{rows}\n};\n"
          end
          runtime = File.read(File.expand_path("../../../../template/bison/_syntax_diagnostic.c", File.dirname(__FILE__)))
          declarations.join("\n") + "\n" + runtime
        end

        private

        # @rbs (Array[Integer] values) -> Integer
        def record(values)
          @offsets[values] ||= begin
            start = @data.size
            @data.concat(values)
            start
          end
        end

        # @rbs (Machine::Pattern pattern) -> Array[Integer]
        def pack(pattern)
          dfa = pattern.dfa
          first = @rows.size
          count = pattern.captures.size
          edges = dfa.transitions.map do |destination, moves|
            writes = count.zero? ? [] : moves #: Array[Dfa::move]
            # Keep destinations relative to the pattern so different DFAs can share rows.
            # Encodings 0 and 1 represent acceptance and failure.
            record([destination + 2, writes.size] + writes.flat_map { |source, tags| [source, tags.size] + tags })
          end
          dfa.rows.each do |default, exceptions|
            ranges = exceptions.flat_map { |low, high, edge| [low, high, edges.fetch(edge)] }
            @rows << record([edges.fetch(default), exceptions.size] + ranges)
          end
          allowed = pattern.lookahead
          [first, count, count * dfa.width, allowed ? record(allowed) : 0, allowed ? allowed.size + 1 : 0]
        end
      end
    end
  end
end
