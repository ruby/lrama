# Lrama

Lrama is a Ruby implementation of a LALR(1) parser generator. It reads a Bison-style grammar file, builds parser tables, and emits a C parser. Its primary goal is to support CRuby parser development, including Bison-compatible grammar files, error-tolerant parsing work, parameterized grammar rules, inlining, syntax diagrams, and a toolchain that can run as part of Ruby's build.

## Quick Start

Install the released gem:

```shell
$ gem install lrama
$ lrama --version
```

From a checkout of this repository:

```shell
$ bundle install
$ bundle exec ruby exe/lrama --version
```

Generate and run the calculator sample:

```shell
$ bundle exec ruby exe/lrama -d sample/calc.y -o /tmp/calc.c
$ gcc -Wall /tmp/calc.c -o /tmp/calc
$ /tmp/calc
```

Generate a state report and a syntax diagram while developing a grammar:

```shell
$ bundle exec ruby exe/lrama -v --report-file=/tmp/calc.output sample/calc.y
$ bundle exec ruby exe/lrama --diagram=/tmp/calc.html sample/calc.y
```

## Reference Manual

The [Lrama Reference Manual](manual.html) describes the grammar format, the command line, the generated parser, and every Lrama extension on a single page.

## Development Documents

- [Profiling](development/profiling.md)
- [Compressed state table](development/compressed_state_table/main.md)

## Supported Ruby Version

Lrama is executed with BASERUBY when building Ruby from source. For that reason, Lrama must run on the BASERUBY version used by Ruby and must work with default gems only, because BASERUBY is executed with `--disable=gems`.

## License

See [LEGAL.md](../LEGAL.md) for the authoritative legal notice for this repository.
