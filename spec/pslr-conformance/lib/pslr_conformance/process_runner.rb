# frozen_string_literal: true

require "open3"

module PslrConformance
  # Talks to a generated parser which reads inputs from stdin, each with its length in four
  # bytes (little endian), and prints one event per line:
  #
  #   T number lexeme layout    a token for the parser, with the layout text before it
  #   L number text             a skipped layout token
  #   R rule value...           a reduction, with the values of the tokens on the right side
  #                             which are not literals. The action of a token must make the
  #                             number of tokens before it its value. Without the values one
  #                             check is left out.
  #   E offset number...        a syntax error and the tokens which were expected
  #   A                         accepted
  #   .                         the end of the events for one input
  #
  # Tokens are numbers: 0 is the end of the input, then the tokens in the order of the
  # grammar, and -1 is a character which no pattern matches. Texts are in hexadecimal, and
  # `-` is the empty text.
  class ProcessRunner
    TIMEOUT = 120
    CRASHED = ["crashed"].freeze

    def initialize(command, terminals)
      @command = command
      @terminals = terminals
    end

    def run_all(inputs)
      results = []
      # After a crash or an endless loop the rest is tried again without that input.
      while results.size < inputs.size
        finished = batch(inputs.drop(results.size))
        results.concat(finished)
        results << [CRASHED] if results.size < inputs.size
      end
      results
    end

    private

    def batch(inputs)
      data = inputs.map { |i| [i.bytesize].pack("V") + i.b }.join
      output = "".b
      Open3.popen2(*@command, err: File::NULL) do |stdin, stdout, thread|
        writer = Thread.new do
          stdin.binmode.write(data)
          stdin.close
        rescue Errno::EPIPE, IOError
          nil
        end
        reader = Thread.new { stdout.binmode.read }
        unless reader.join(TIMEOUT)
          Process.kill("KILL", thread.pid)
          reader.join
        end
        output = reader.value
        writer.kill
      end
      output.split(/^\.\n/, -1)[0...-1].map { |text| text.lines.map { |line| event(line.chomp) } }
    end

    def event(line)
      kind, *rest = line.split(" ")
      case kind
      when "T" then ["T", name(rest[0]), text(rest[1]), text(rest[2])]
      when "L" then ["L", name(rest[0]), text(rest[1])]
      when "R" then ["R", Integer(rest[0]), rest.drop(1).map { |v| Integer(v) }]
      when "E" then ["E", Integer(rest[0]), rest.drop(1).map { |n| name(n) }.sort]
      else [kind]
      end
    end

    def name(number)
      number == "-1" ? "$undefined" : @terminals.fetch(Integer(number))
    end

    def text(hex)
      hex == "-" ? "" : hex
    end
  end
end
