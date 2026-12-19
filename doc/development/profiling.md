# Profiling Lrama

To help improve Lrama's processing speed and reduce its memory usage, Lrama supports two profiling options:

* Call-stack profiling using the stackprof gem
* Memory profiling using the memory_profiler gem

## Call-stack Profiling Lrama

### 1. Create parse.tmp.y in ruby/ruby

```shell
$ ruby tool/id2token.rb parse.y > parse.tmp.y
$ cp parse.tmp.y dir/lrama/tmp
```

### 2. Run Lrama

```shell
$ exe/lrama -o parse.tmp.c --header=parse.tmp.h --profile=call-stack tmp/parse.tmp.y
```

### 3. Generate Flamegraph

```shell
$ stackprof --d3-flamegraph tmp/stackprof-cpu-myapp.dump > tmp/flamegraph.html
```

## Memory Profiling Lrama

### 1. Create parse.tmp.y in ruby/ruby

```shell
$ ruby tool/id2token.rb parse.y > parse.tmp.y
$ cp parse.tmp.y dir/lrama/tmp
```

### 2. Run Lrama

```shell
$ exe/lrama -o parse.tmp.c --header=parse.tmp.h --profile=memory tmp/parse.tmp.y
```

Then "tmp/memory_profiler.txt" is generated.

## Syntax diagnostic matcher generation

To measure the cost of generating a matcher for 100 clauses on CRuby's grammar,
use the preprocessed grammar from step 1.

```sh
ruby doc/development/syntax_diagnostic_benchmark.rb tmp/parse.tmp.y
```

The timer starts after Lrama builds the parser tables. The script prints the
matcher generation time and the bytes occupied by the matcher and parser
integer tables. Pass a second argument to change the number of clauses.

With Ruby 3.1.0 and the 1,446-state grammar used in the CRuby experiment, the
100-clause matcher took 3.918 s to generate (median of three runs). Its tables
used 7,865 bytes, or 9.46% of the parser's 83,177 bytes of integer tables.
For measurements of the compiled Ruby parser on valid input, see the
[ten-diagnostic CRuby experiment](syntax_diagnostic_ruby/README.md).
