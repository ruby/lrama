# frozen_string_literal: true

require "benchmark"
require "tmpdir"

baseline, candidate, source = ARGV.map { |arg| File.expand_path(arg) }
abort "Usage: ruby #{$PROGRAM_NAME} baseline/miniruby candidate/miniruby cruby-source" unless ARGV.size == 3

def median(values)
  sorted = values.sort
  n = sorted.size
  (sorted[(n - 1) / 2] + sorted[n / 2]) / 2.0
end

def measure(samples, warmups, commands, **options)
  times = [[], []]
  random = Random.new(19)
  warmups.times { commands.each { |cmd| system(*cmd, **options, exception: true) } }
  samples.times do
    [0, 1].shuffle(random: random).each do |i|
      times[i] << Benchmark.measure { system(*commands[i], **options, exception: true) }
    end
  end
  times
end

def report(label, measurements, interval: false)
  times = measurements.map { |runs| runs.map { |run| yield(run) } }
  changes = times[0].zip(times[1]).map { |before, after| 100 * (after / before - 1) }
  printf "%s, median of %d pairs: %.5f s -> %.5f s, paired change %+.2f%%\n",
         label, changes.size, median(times[0]), median(times[1]), median(changes)
  return unless interval

  random = Random.new(23)
  medians = Array.new(2_000) { median(Array.new(changes.size) { changes.sample(random: random) }) }.sort
  printf "95%% bootstrap interval for paired change: %+.2f%% to %+.2f%%\n", medians[49], medians[1_949]
end

Dir.mktmpdir do |dir|
  corpus = File.join(dir, "corpus.rb")
  File.binwrite(corpus, File.binread(File.join(source, "lib/rubygems/specification.rb")) * 50)
  commands = [baseline, candidate].map { |ruby| [ruby, "--disable-gems", "--parser=parse.y", "-c", corpus] }
  runtime = measure(240, 4, commands, out: File::NULL)
  report("Syntax check (elapsed)", runtime, interval: true, &:real)
  report("Syntax check (child CPU)", runtime, interval: true) { |run| run.cutime + run.cstime }

  original = File.join(dir, "original.y")
  system("git", "-C", source, "show", "HEAD:parse.y", out: original, exception: true)
  grammars = [original, File.join(source, "parse.y")]
  commands = grammars.each_with_index.map do |grammar, i|
    input = File.join(dir, "grammar-#{i}.y")
    system(RbConfig.ruby, File.join(source, "tool/id2token.rb"), grammar, out: input, exception: true)
    command = [RbConfig.ruby, "--disable-gems", File.join(source, "tool/lrama/exe/lrama")]
    command << "--error-messages=#{File.join(source, "parse.errors")}" if i == 1
    command + ["-oparse.c", "-Hparse.h", input]
  end
  report("Parser generation", measure(3, 0, commands, chdir: dir), &:real)
end
