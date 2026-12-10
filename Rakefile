# frozen_string_literal: true

require "bundler/gem_tasks"

namespace "build" do
  desc "build parser from parser.y"
  task :parser do
    sh "bundle exec racc parser.y --embedded --frozen -o lib/lrama/parser.rb -t --log-file=parser.output"
  end

  desc "build the lexer from grammar.l"
  task :lexer do
    sh "bundle exec flexr generate grammar.l --standalone --ruby-regexp --target-ruby 2.5 -o lib/lrama/lexer/grammar_scanner.rb"
  end
end

require 'rspec/core/rake_task'
RSpec::Core::RakeTask.new(:spec) do |spec|
  spec.pattern = FileList['spec/**/*_spec.rb']
end
task :spec => "build:parser"

require "rdoc/task"
RDoc::Task.new do |rdoc|
  rdoc.title = "Lrama Documentation"
  rdoc.main = "Index.md"
  rdoc.rdoc_dir = "_site"
end

desc "Build the single-page manual into _site/manual.html"
task :manual do
  require "erb"
  require "fileutils"
  require_relative "lib/lrama/version"

  formatter = if Gem::Version.new(RDoc::VERSION) >= Gem::Version.new("8")
    RDoc::Markup::ToHtml.new
  else
    RDoc::Markup::ToHtml.new(RDoc::Options.new)
  end
  html = RDoc::Markdown.parse(File.read("doc/manual/manual.md")).accept(formatter)
  html = html.gsub(%r{<span id="label-[^"]*" class="legacy-anchor"></span>\n}, "")
  title = html[%r{<h1 id="[^"]*"><a [^>]*>(.*?)</a></h1>}, 1]
  html = html.sub(%r{<h1 .*?</h1>\n}, "")

  counters = [0, 0]
  toc = []
  html = html.gsub(%r{<h([23]) id="([^"]*)"><a href="#[^"]*">(.*?)</a></h\1>}) do
    level, id, text = $1.to_i - 2, $2, $3
    counters[level] += 1
    counters[1] = 0 if level == 0
    number = counters[0..level].join(".")
    entry = { id: id, number: number, text: text, children: [] }
    level == 0 ? toc << entry : toc.last[:children] << entry
    %(<h#{level + 2} id="#{id}"><a href="##{id}"><span class="secno">#{number}</span>#{text}</a></h#{level + 2}>)
  end

  FileUtils.mkdir_p("_site")
  File.write("_site/manual.html", ERB.new(File.read("doc/manual/template.html.erb"), trim_mode: "-").result(binding))
end
Rake::Task[:rdoc].enhance { Rake::Task[:manual].invoke }

desc "steep check"
task :steep do
  sh "bundle exec steep check"
end
task :steep => :rbs_inline

desc "Run rbs-inline"
task :rbs_inline do
  sh "bundle exec rbs-inline --output lib/"
end

task default: %i[spec steep]
