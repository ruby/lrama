# frozen_string_literal: true

module PslrConformance
  # Token patterns as terms over bytes, matched with Brzozowski derivatives. Most
  # generators use Thompson's construction, so that a shared mistake is unlikely.
  #
  # A term is one of [:empty], [:eps], [:set, 256-bit mask], [:cat, a, b],
  # [:alt, [terms]] and [:star, a]. The constructors below keep terms normalized.
  module Regex
    class Error < StandardError; end

    ALL = (1 << 256) - 1
    EMPTY = [:empty].freeze
    EPS = [:eps].freeze

    def self.mask(bytes)
      bytes.reduce(0) { |m, b| m | (1 << b) }
    end

    DIGIT = mask([*48..57])
    WORD = mask([*48..57, *65..90, *97..122, 95])
    SPACE = mask([32, 9, 10, 13, 12, 11])
    DOT = ALL & ~mask([10])
    CONTROL = { "n" => 10, "t" => 9, "r" => 13, "f" => 12, "v" => 11 }.freeze
    CLASSES = { "d" => DIGIT, "w" => WORD, "s" => SPACE }.freeze

    def self.set(mask)
      mask.zero? ? EMPTY : [:set, mask]
    end

    def self.cat(a, b)
      return EMPTY if a == EMPTY || b == EMPTY
      return b if a == EPS
      return a if b == EPS
      a[0] == :cat ? [:cat, a[1], cat(a[2], b)] : [:cat, a, b]
    end

    def self.alt(*terms)
      terms = terms.flat_map { |t| t[0] == :alt ? t[1] : [t] }.uniq - [EMPTY]
      sets, rest = terms.partition { |t| t[0] == :set }
      rest << [:set, sets.map(&:last).reduce(:|)] unless sets.empty?
      return EMPTY if rest.empty?
      rest.size == 1 ? rest[0] : [:alt, rest.sort_by(&:inspect)]
    end

    def self.star(a)
      return EPS if a == EMPTY || a == EPS
      a[0] == :star ? a : [:star, a]
    end

    def self.nullable?(r)
      case r[0]
      when :empty, :set then false
      when :eps, :star then true
      when :cat then nullable?(r[1]) && nullable?(r[2])
      when :alt then r[1].any? { |t| nullable?(t) }
      end
    end

    def self.derive(r, byte)
      case r[0]
      when :empty, :eps then EMPTY
      when :set then r[1][byte] == 1 ? EPS : EMPTY
      when :cat
        first = cat(derive(r[1], byte), r[2])
        nullable?(r[1]) ? alt(first, derive(r[2], byte)) : first
      when :alt then alt(*r[1].map { |t| derive(t, byte) })
      when :star then cat(derive(r[1], byte), r)
      end
    end

    # The masks which can decide the next derivative.
    def self.first_masks(r)
      case r[0]
      when :empty, :eps then []
      when :set then [r[1]]
      when :cat then first_masks(r[1]) + (nullable?(r[1]) ? first_masks(r[2]) : [])
      when :alt then r[1].flat_map { |t| first_masks(t) }
      when :star then first_masks(r[1])
      end
    end

    # Parses the dialect of %token-pattern: literals, escapes, classes, `.`, groups,
    # `|`, `*`, `+`, `?` and {NAME} for an earlier pattern.
    class Parser
      def initialize(source, named = {})
        @source = source
        @named = named
        @pos = 0
      end

      def parse
        term = alternation
        raise Error, "unexpected #{@source[@pos].inspect} at #{@pos}" if @pos < @source.size
        term
      end

      private

      def peek
        @source[@pos]
      end

      def take
        char = @source[@pos] or raise Error, "unexpected end of pattern"
        @pos += 1
        char
      end

      def alternation
        terms = [sequence]
        while peek == "|"
          take
          terms << sequence
        end
        Regex.alt(*terms)
      end

      def sequence
        parts = []
        parts << quantified while peek && peek != "|" && peek != ")"
        raise Error, "empty pattern" if parts.empty?
        parts.reverse.reduce { |rest, part| Regex.cat(part, rest) }
      end

      def quantified
        term = atom
        case peek
        when "*" then take && term = Regex.star(term)
        when "+" then take && term = Regex.cat(term, Regex.star(term))
        when "?" then take && term = Regex.alt(EPS, term)
        end
        raise Error, "consecutive quantifiers at #{@pos}" if peek && "*+?".include?(peek)
        term
      end

      def atom
        case char = take
        when "("
          term = alternation
          raise Error, "unclosed group" unless peek == ")"
          take
          term
        when "[" then Regex.set(char_class)
        when "." then Regex.set(DOT)
        when "\\" then Regex.set(escape)
        when "{" then reference
        when "*", "+", "?", "]", "}", "^", "$" then raise Error, "unexpected #{char.inspect} at #{@pos - 1}"
        else Regex.set(byte(char))
        end
      end

      def reference
        close = @source.index("}", @pos) or raise Error, "unclosed reference"
        name = @source[@pos...close]
        @pos = close + 1
        @named.fetch(name) { raise Error, "unknown pattern {#{name}}" }
      end

      def byte(char)
        raise Error, "not ASCII: #{char.inspect}" if char.ord > 127
        1 << char.ord
      end

      def escape
        char = take
        return CLASSES[char] if CLASSES.key?(char)
        return 1 << CONTROL[char] if CONTROL.key?(char)
        raise Error, "unsupported escape \\#{char}" if char =~ /[[:alnum:]]/
        byte(char)
      end

      def char_class
        negated = peek == "^"
        take if negated
        mask = 0
        raise Error, "empty class" if peek == "]"
        until peek == "]"
          low = element
          if peek == "-" && @source[@pos + 1] != "]"
            take
            mask |= range(low, element)
          else
            mask |= low
          end
        end
        take
        negated ? ALL & ~mask : mask
      end

      def element
        char = take
        char == "\\" ? escape : byte(char)
      end

      def range(low, high)
        first, last = [low, high].map { |m| m.bit_length - 1 }
        raise Error, "bad range" if [low, high].any? { |m| m.digits(2).sum != 1 } || first > last
        Regex.mask([*first..last])
      end
    end
  end

  # One deterministic automaton for all tokens. `accepts[q]` is the mask of the token
  # indices whose pattern matches what was read, which is acc(ss) of Definition 3.2.12.
  class Dfa
    class TooLarge < StandardError; end

    attr_reader :transitions, :accepts

    # Bytes which no state tells apart, each class as a list of bytes.
    attr_reader :classes

    def initialize(terms, limit: 5000)
      start = terms
      ids = { start => 0 }
      queue = [start]
      @transitions = []
      @accepts = []
      queue.each do |vector| # grows while iterating
        @accepts << vector.each_with_index.reduce(0) { |m, (r, i)| Regex.nullable?(r) ? m | (1 << i) : m }
        masks = vector.flat_map { |r| Regex.first_masks(r) }.uniq
        targets = Array.new(256)
        (0..255).group_by { |b| masks.map { |m| m[b] } }.each_value do |bytes|
          following = vector.map { |r| Regex.derive(r, bytes[0]) }
          next if following.all? { |r| r == Regex::EMPTY }
          id = ids[following]
          unless id
            raise TooLarge, "more than #{limit} scanner states" if queue.size >= limit
            id = ids[following] = queue.size
            queue << following
          end
          bytes.each { |b| targets[b] = id }
        end
        @transitions << targets
      end
      @classes = Dfa.byte_classes(@transitions)
    end

    def self.byte_classes(*tables)
      (0..255).group_by { |b| tables.map { |t| t.map { |row| row[b] } } }.values
    end

    def size
      @transitions.size
    end
  end
end
