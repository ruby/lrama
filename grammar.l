%x C REF

IDENTIFIER      [a-zA-Z_.][-a-zA-Z0-9_.]*
BLOCK_COMMENT   \/\*(?:[^*]|\*+[^*/])*\*+\/
LINE_COMMENT    \/\/[^\n]*
TRIVIA          (?:\s|{BLOCK_COMMENT}|{LINE_COMMENT}\n)*
RULE_LABEL      \[{TRIVIA}{IDENTIFIER}{TRIVIA}\]
RULE_COLON      {TRIVIA}(?:{RULE_LABEL}{TRIVIA})?:

PUNCTUATION     "%{"|"%}"|"%%"|"{"|"}"|"["|"]"|"("|")"|","|":"|"|"|";"
PERCENT_TOKENS  "%union"|"%token"|"%type"|"%nterm"|"%left"|\
                "%right"|"%nonassoc"|"%expect"|"%define"|"%require"|\
                "%printer"|"%destructor"|"%param"|"%lex-param"|"%parse-param"|\
                "%initial-action"|"%precedence"|"%prec"|"%error-token"|"%before-reduce"|\
                "%after-reduce"|"%after-shift-error-token"|"%after-shift"|"%after-pop-stack"|"%empty"|\
                "%code"|"%rule"|"%no-stdlib"|"%inline"|"%locations"|\
                "%categories"|"%start"

C_IDENT         [a-zA-Z_][a-zA-Z0-9_]*
TAG_PATTERN     <{C_IDENT}(?:(?:\.|->){C_IDENT})*>
C_LINE_COMMENT  \/\/(?:\\\r?\n|[^\n])*
C_QUOTED        (?m:\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*')
ESCAPED_CHAR    '\\(?:['\"?\\abfnrtv]|[0-7]{1,3}|x[0-9a-fA-F]+|u[0-9a-fA-F]{4}|U[0-9a-fA-F]{8})'
REF_TARGET      (?<number>[0-9]+)|(?<name>{C_IDENT})|\[(?<label>{IDENTIFIER})\]|\$

%%
\n\s*                                          consume_trivia
[^\S\n]+                                       skip
{LINE_COMMENT}                                 skip
{BLOCK_COMMENT}                                consume_trivia
"/*"                                           unterminated_grammar_comment

{PUNCTUATION}                                  token
[?+*]                                          token
{PERCENT_TOKENS}(?![-a-zA-Z0-9_.])             token
%[-a-zA-Z0-9_.]+                               grammar_error("Unexpected token")
{TAG_PATTERN}                                  token :TAG
\"(?:\\.|[^\"\\\n])*\"                         token :STRING, "#{source_text}"
{ESCAPED_CHAR}                                 token :CHARACTER
'[^'\\\n]+'                                    character_token
[0-9]+                                         token :INTEGER
{IDENTIFIER}/{RULE_COLON}                      token :IDENT_COLON
{IDENTIFIER}                                   token :IDENTIFIER
(?m:.)                                         grammar_error("Unexpected token")

<C>"{"                                         @c_depth += 1
<C>"}"                                         c_right_brace
<C>"%}"                                        c_percent_brace
<C>\n                                          c_newline
<C>{BLOCK_COMMENT}                             close_at_custom_end
<C>"/*"                                        c_unterminated_comment
<C>{C_LINE_COMMENT}                            close_at_custom_end
<C>{C_QUOTED}                                  close_at_custom_end
<C>[^{}\"'\/%\n]+|[\/%]                        close_at_custom_end(true)
<C>(?m:.)                                      close_at_custom_end
<C><<EOF>>                                     c_eof

<REF>"(yyvsp[1 + $:"(?<number>[0-9]+)"])"      stack_value_reference
<REF>\$(?<tag>{TAG_PATTERN})?{REF_TARGET}      emit_reference(:dollar)
<REF>@{REF_TARGET}                             emit_reference(:at)
<REF>\$:{REF_TARGET}                           emit_reference(:index)
<REF>\/\*(?:[^*]|\*+[^*/])*\**\/?              skip
<REF>{C_LINE_COMMENT}                          skip
<REF>(?m:\"(?:\\.|[^\"\\])*\"?|'(?:\\.|[^'\\])*'?)  @has_code = true
<REF>\s+                                       skip
<REF>[^($@\"'\/]+                              @has_code = true
<REF>(?m:.)                                    @has_code = true

%%
module Lrama
  class Lexer
    class GrammarScanner < Flexr::Lexer
      encoding Encoding::BINARY

      def start_c
        raise "end_symbol is not set" unless @end_symbol
        @custom_end = nil
        unless ['}', '%}', '\Z'].include?(@end_symbol)
          @custom_end = /\A(?:#{Regexp.new(@end_symbol)})/
          @plain_end = nil
        end

        mark_token_start
        @c_start = byte_pos
        if byte_pos == @source.bytesize
          raise_at("Unexpected code: ", byte_pos) unless @end_symbol == '\Z'
          return empty_c_token
        end
        return empty_c_token if at_previous_c_boundary?

        @c_depth = 0
        begin_state(:C)
        nil
      end

      def at_previous_c_boundary?
        return false unless @last_c_offset == byte_pos
        return true if @last_c_terminator == @end_symbol
        return false if @last_c_terminator == "}"

        pattern = @custom_end || /\A(?:#{@end_symbol})/
        pattern.match?(@source.byteslice(byte_pos..-1))
      end

      def empty_c_token
        [:C_DECLARATION, Token::UserCode.new(s_value: +'', location: current_location)]
      end

      def close_at_custom_end(plain = false)
        return false unless @custom_end
        start = byte_pos - text_bytesize
        continued = plain && start == @plain_end
        @plain_end = byte_pos if plain
        return false if continued || !@custom_end.match?(@source.byteslice(start..-1))

        less(0)
        close_c
        true
      end

      def close_c
        begin_state(:initial)
        @last_c_offset = byte_pos
        @last_c_terminator = @end_symbol.dup
        advance_location(@c_start, byte_pos)
        finish_c
      end

      def c_right_brace
        if @c_depth.zero? && @end_symbol == "}"
          less(0)
          close_c
        else
          @c_depth -= 1
        end
      end

      def c_percent_brace
        if @end_symbol == "%}"
          less(0)
          close_c
        elsif !close_at_custom_end
          less(1)
        end
      end

      def c_newline
        if @end_symbol == '\Z' && byte_pos == @source.bytesize
          less(0)
          close_c
        else
          close_at_custom_end
        end
      end

      def c_unterminated_comment
        unless close_at_custom_end
          advance_location(@c_start, byte_pos)
          raise_at("Unterminated comment", byte_pos)
        end
      end

      def c_eof
        if @end_symbol == '\Z'
          close_c
        else
          advance_location(@c_start, byte_pos)
          code = @source.byteslice(@c_start, byte_pos - @c_start)
          raise_at("Unexpected code: #{code}", byte_pos)
        end
      end

      def scan_user_code(inline:)
        begin_state(:REF)
        @inline = inline
        @has_code = false
        @reference_byte = @reference_column = 0
        result = []
        while (token = next_token)
          result << token.last
        end
        [result, result.empty? && !@has_code]
      end

      def stack_value_reference
        if @inline
          emit_reference(:stack_value)
        else
          less(1)
          @has_code = true
        end
      end

      def emit_reference(type)
        if @byte_columns
          @reference_column = byte_pos
        else
          @reference_column += @source.byteslice(@reference_byte, byte_pos - @reference_byte).length
          @reference_byte = byte_pos
        end
        tag = reference_capture(:tag)
        reference = Grammar::Reference.new(type: type, first_column: @reference_column - text_bytesize,
                                           last_column: @reference_column, ex_tag: tag && Token::Tag.new(s_value: tag))
        if type == :stack_value
          reference.index = captures.fetch(:number).to_i
        elsif (number = captures[:number])
          reference.number = reference.index = Integer(number)
        else
          reference.name = reference_capture(:name) || reference_capture(:label) || "$"
        end
        emit(:REFERENCE, reference)
      end

      def reference_capture(name)
        value = captures[name]
        value.dup.force_encoding(@source.encoding) if value
      end

      def scan_input(source)
        return source if source.encoding == Encoding::UTF_8 || source.encoding == Encoding::BINARY
        return source if !source.encoding.ascii_compatible? || source.ascii_only? || !source.valid_encoding?

        # Trail bytes can look like quotes or escapes. Keep byte offsets into the original input.
        masked = "".b
        padding = 128.chr
        source.each_char do |char|
          masked << (char.bytesize == 1 ? char.b : padding * char.bytesize)
        end
        masked
      end

      def next_token
        unless @checked_source_encoding
          source = @source
          /\A/.match?(source) unless source.empty?
          @checked_source_encoding = true
        end
        super
      end

      attr_reader :head_line, :head_column, :grammar_line

      def lex_token
        token = next_token
        mark_token_start unless token
        token
      end

      def lex_c_code(terminator)
        @end_symbol = terminator
        start_c || next_token
      end

      def initialize(grammar_file)
        @grammar_file = grammar_file
        @source = String.new(grammar_file.text).freeze
        @byte_columns = @source.ascii_only? || @source.encoding == Encoding::BINARY
        @grammar_line = @head_line = 1
        @line_start = @head_column = 0
        input = scan_input(@source)
        super(input)
      end

      def grammar_column(offset = byte_pos)
        byte_length = offset - @line_start
        @byte_columns ? byte_length : @source.byteslice(@line_start, byte_length).length
      end

      def mark_token_start(offset = byte_pos)
        @head_line = @grammar_line
        @head_column = grammar_column(offset)
      end

      def current_location(finish = byte_pos)
        Location.new(grammar_file: @grammar_file, first_line: @head_line, first_column: @head_column,
                     last_line: @grammar_line, last_column: grammar_column(finish))
      end

      def source_text
        @source.byteslice(byte_pos - text_bytesize, text_bytesize)
      end

      def token_class(kind)
        case kind
        when :IDENTIFIER, :IDENT_COLON then Token::Ident
        when :INTEGER then Token::Int
        when :CHARACTER then Token::Char
        when :STRING then Token::Str
        when :TAG then Token::Tag
        else Token::Token
        end
      end

      def character_token
        value = source_text
        grammar_error("Unexpected token") unless value.length == 3
        token :CHARACTER, value
      end

      def token(kind = nil, value = source_text)
        mark_token_start(byte_pos - text_bytesize)
        type = kind || value.dup
        value = Integer(value) if kind == :INTEGER
        emit(type, token_class(kind).new(s_value: value, location: current_location))
      end

      def advance_location(start, finish)
        fragment = @source.byteslice(start, finish - start)
        fragment.force_encoding(Encoding::BINARY) unless @byte_columns
        if (last = fragment.rindex("\n"))
          @grammar_line += fragment.count("\n")
          @line_start = start + last + 1
        end
      end

      def consume_trivia
        advance_location(byte_pos - text_bytesize, byte_pos)
      end

      def raise_at(message, finish)
        raise ParseError, current_location(finish).generate_error_message(message)
      end

      def grammar_error(message)
        less(0)
        mark_token_start
        raise_at(message, byte_pos)
      end

      def unterminated_grammar_comment
        raise_at("Unterminated comment", byte_pos)
      end

      def finish_c
        code = @source.byteslice(@c_start, byte_pos - @c_start)
        code.force_encoding(Encoding::UTF_8) if code.encoding != Encoding::UTF_8 && code.ascii_only?
        emit(:C_DECLARATION, Token::UserCode.new(s_value: code, location: current_location))
      end
    end
  end
end
