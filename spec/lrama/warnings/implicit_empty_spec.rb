# frozen_string_literal: true

RSpec.describe Lrama::Warnings::ImplicitEmpty do
  describe "#warn" do
    let(:y) do
      <<~STR
        %{
        // Prologue
        %}
        %union {
            int i;
        }
        %token <i> tNUMBER
        %%
        program: /* empty */
                | tNUMBER
                ;
      STR
    end

    context "when --no-inline is specified" do
      def warn_for_inline_alternative(alternative)
        Dir.mktmpdir do |dir|
          path = File.join(dir, "inline.y")
          File.write(path, <<~GRAMMAR)
            %token A
            %%
            program: prefix A ;
            %rule %inline prefix: #{alternative} ;
          GRAMMAR
          Lrama::Command.new(["--no-inline", "-W", "-o", File::NULL, path]).run
        end
      end

      it "accepts an explicitly empty inline alternative without a warning" do
        expect { warn_for_inline_alternative("%empty") }.not_to output.to_stderr_from_any_process
      end

      it "warns with the source location for an implicitly empty inline alternative" do
        expect { warn_for_inline_alternative("") }.to output(
          /inline\.y:4:0: empty rule for prefix without %empty/
        ).to_stderr_from_any_process
      end

      it "rejects a semantic reference to the empty alternative's nonexistent first component" do
        expect {
          expect { warn_for_inline_alternative('%empty { (void)$1; }') }.to raise_error(SystemExit)
        }.to output(/Can not refer following component/).to_stderr_from_any_process
      end
    end

    context "when warnings true" do
      it "warns with the rule location" do
        grammar = Lrama::Parser.new(y, "states/empty.y").parse
        grammar.prepare
        grammar.validate!
        states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
        states.compute
        out = StringIO.new
        logger = Lrama::Logger.new(out)
        Lrama::Warnings.new(logger, true).warn(grammar, states)
        expect(out.string).to eq(<<~WARNING)
          warning: states/empty.y:9:0: empty rule for program without %empty
             9 | program: /* empty */
               | ^~~~~~~
        WARNING
      end
    end

    context "when warnings false" do
      it "has not warns for parameterized rule redefined" do
        grammar = Lrama::Parser.new(y, "states/empty.y").parse
        grammar.prepare
        grammar.validate!
        states = Lrama::States.new(grammar, Lrama::Tracer.new(Lrama::Logger.new))
        states.compute
        logger = Lrama::Logger.new
        allow(logger).to receive(:warn)
        Lrama::Warnings.new(logger, false).warn(grammar, states)
        expect(logger).not_to have_received(:warn)
      end
    end
  end
end
