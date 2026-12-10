# rbs_inline: enabled
# frozen_string_literal: true

module Lrama
  class Lexer
    module Token
      class UserCode < Base
        attr_accessor :tag #: Lexer::Token::Tag?

        # @rbs () -> Array[Lrama::Grammar::Reference]
        def references
          scan_user_code[0]
        end

        # @rbs () -> bool
        def empty?
          scan_user_code[1]
        end

        # Returning nil preserves the reference as it was written.
        # @rbs () { (Lrama::Grammar::Reference) -> String? } -> String
        def replace_references
          code = s_value.dup
          references.reverse_each do |ref|
            if (replacement = yield ref)
              code[ref.first_column...ref.last_column] = replacement
            end
          end
          code
        end

        private

        # @rbs () -> [Array[Lrama::Grammar::Reference], bool]
        def scan_user_code
          @scan_user_code ||= GrammarScanner.new(GrammarFile.new("(user code)", s_value)).scan_user_code(inline: generated_inline?)
        end

        # @rbs () -> bool
        def generated_inline?
          false
        end
      end
    end
  end
end
