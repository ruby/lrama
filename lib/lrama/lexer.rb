# rbs_inline: enabled
# frozen_string_literal: true

require_relative "lexer/grammar_file"
require_relative "lexer/location"
require_relative "lexer/token"
require_relative "lexer/grammar_scanner"

module Lrama
  class Lexer
    # @rbs!
    #
    #   type token = lexer_token | c_token
    #
    #   type lexer_token = [String, Token::Token]  |
    #                      [::Symbol, Token::Tag]  |
    #                      [::Symbol, Token::Char] |
    #                      [::Symbol, Token::Str]  |
    #                      [::Symbol, Token::Int]  |
    #                      [::Symbol, Token::Ident]
    #
    #   type c_token = [:C_DECLARATION, Token::UserCode]

    attr_accessor :status #: :initial | :c_declaration
    attr_accessor :end_symbol #: String?

    TAG_PATTERN = GrammarScanner::TAG_PATTERN #: Regexp
    PERCENT_TOKENS = GrammarScanner::PERCENT_TOKENS #: Array[String]
    IDENTIFIER_PATTERN = GrammarScanner::IDENTIFIER #: Regexp
    # Existing callers can use SYMBOLS as escaped regexp alternatives.
    SYMBOLS = GrammarScanner::PUNCTUATION.map { |symbol| "[](),|".include?(symbol) ? "\\#{symbol}" : symbol }.freeze #: Array[String]
    SYMBOL_PATTERN = Regexp.new(SYMBOLS.join('|')) #: Regexp
    PERCENT_TOKEN_PATTERN = Regexp.new("(?:#{PERCENT_TOKENS.join('|')})(?![-a-zA-Z0-9_.])") #: Regexp

    # @rbs (GrammarFile grammar_file) -> void
    def initialize(grammar_file)
      @scanner = GrammarScanner.new(grammar_file)
      @status = :initial
    end

    # @rbs () -> token?
    def next_token
      case status
      when :initial then lex_token
      when :c_declaration then lex_c_code
      end
    end

    # @rbs () -> lexer_token?
    def lex_token
      @scanner.lex_token
    end

    # @rbs () -> c_token
    def lex_c_code
      @scanner.lex_c_code(end_symbol)
    end

    # @rbs () -> Integer
    def head_line
      @scanner.head_line
    end

    # @rbs () -> Integer
    def head_column
      @scanner.head_column
    end

    # @rbs () -> Integer
    def line
      @scanner.grammar_line
    end

    # @rbs () -> Integer
    def column
      @scanner.grammar_column
    end

    # @rbs () -> Location
    def location
      @scanner.current_location
    end
  end
end
