# frozen_string_literal: true

require "rbconfig"

# The cache hooks `require`, so it is used in other processes.
RSpec.describe "LRAMA_ISEQ_CACHE", if: RUBY_ENGINE == "ruby" do
  def generate(dir, env)
    Dir.mkdir(dir)
    Dir.chdir(dir) do
      expect(system(env, RbConfig.ruby, exe_path("lrama"), "-o", "y.tab.c", fixture_path("integration/calculator.y"))).to be true
      File.read("y.tab.c")
    end
  end

  it "keeps compiled code in the directory and generates the same parser with it" do
    Dir.mktmpdir do |dir|
      cache = File.join(dir, "cache")
      Dir.mkdir(cache)
      env = { "LRAMA_ISEQ_CACHE" => cache }

      expected = generate(File.join(dir, "0"), { "LRAMA_ISEQ_CACHE" => nil })
      expect(Dir.children(cache)).to eq([])

      # The first run writes the cache, and the second run loads it.
      expect(generate(File.join(dir, "1"), env)).to eq(expected)
      files = Dir.children(cache)
      expect(files.size).to eq(1)
      expect(files.first).to match(/\Alrama-.*\.iseq\z/)
      written = File.binread(File.join(cache, files.first))

      expect(generate(File.join(dir, "2"), env)).to eq(expected)
      expect(File.binread(File.join(cache, files.first))).to eq(written)
    end
  end

  it "ignores a cache file which is broken" do
    Dir.mktmpdir do |dir|
      cache = File.join(dir, "cache")
      Dir.mkdir(cache)
      env = { "LRAMA_ISEQ_CACHE" => cache }

      expected = generate(File.join(dir, "1"), env)
      file = File.join(cache, Dir.children(cache).first)
      File.binwrite(file, "broken")

      expect(generate(File.join(dir, "2"), env)).to eq(expected)
      expect(File.binread(file)).not_to eq("broken")
    end
  end

  it "does not use a directory which everyone can write to", unless: Gem.win_platform? do
    Dir.mktmpdir do |dir|
      cache = File.join(dir, "cache")
      Dir.mkdir(cache)
      File.chmod(0o777, cache)

      generate(File.join(dir, "1"), { "LRAMA_ISEQ_CACHE" => cache })

      expect(Dir.children(cache)).to eq([])
    end
  end

  it "creates the directory" do
    Dir.mktmpdir do |dir|
      cache = File.join(dir, "cache")

      generate(File.join(dir, "1"), { "LRAMA_ISEQ_CACHE" => cache })

      expect(Dir.children(cache).size).to eq(1)
    end
  end

  it "generates a parser when the directory does not exist and cannot be created" do
    Dir.mktmpdir do |dir|
      env = { "LRAMA_ISEQ_CACHE" => File.join(dir, "missing", "cache") }

      generate(File.join(dir, "1"), env)

      expect(File.exist?(File.join(dir, "missing"))).to be false
    end
  end
end
