# frozen_string_literal: true

# usage: ruby spec/ielr/large_grammar.rb [GROUPS=100] [LENGTH=20] > large.y
# Writes a grammar with many splits (C13 of the corpus). Each group has the shape of
# c02_lane2.y with its own tokens for the contexts. With the defaults LALR has 3,103
# states and IELR 5,103. RSpec does not run it, because it takes too long.
groups, length = ARGV.map { |argument| Integer(argument) }
groups ||= 100
length ||= 20
tail = (["X"] * length).join(" ")
puts "%token X", "%token #{(0...groups).flat_map { |i| ["a#{i}", "b#{i}"] }.join(' ')}", "%%"
puts "start: #{(0...groups).map { |i| "group#{i}" }.join(' | ')};"
groups.times do |i|
  puts "group#{i}: a#{i} left#{i} 'd' | a#{i} right#{i} 'e' | b#{i} left#{i} 'e' | b#{i} right#{i} 'd';"
  puts "left#{i}: #{tail};", "right#{i}: #{tail};"
end
