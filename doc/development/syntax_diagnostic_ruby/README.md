# Trying syntax diagnostics in CRuby

This experiment gives CRuby's `parse.y` parser ten diagnostics for errors such as a missing hash value or an integer where a method name belongs. The clauses check LR items to distinguish a missing hash value from a rightward assignment and a conditional `if` from a method named `if`. Unmatched errors and Ripper use CRuby's verbose reporter. The patch reuses `yyerror1` for source locations and error recovery. [CRuby revision used for the experiment](https://github.com/ruby/ruby/commit/7ea7b74f6c2b29ea7e12e2afc735446dfa27951c)

## Build and compare

Run these commands from a Lrama checkout with the CRuby build dependencies installed. Both builds use the same Lrama checkout and CRuby revision. [Building CRuby](https://github.com/ruby/ruby/blob/7ea7b74f6c2b29ea7e12e2afc735446dfa27951c/doc/contributing/building_ruby.md)

```sh
lrama=$(pwd)
poc="$lrama/doc/development/syntax_diagnostic_ruby"
work=$(mktemp -d)
git init "$work/ruby"
cd "$work/ruby"
git fetch --depth=1 https://github.com/ruby/ruby.git 7ea7b74f6c2b29ea7e12e2afc735446dfa27951c
git checkout --detach FETCH_HEAD
mkdir -p tool/lrama
cp -R "$lrama/exe" "$lrama/lib" "$lrama/template" tool/lrama/
./autogen.sh
mkdir build
cd build
../configure --disable-install-doc --disable-dtrace --disable-yjit --disable-zjit --with-parser=parse.y
make -j8
cp miniruby "$work/miniruby-base"
cp parse.c "$work/parse-base.c"
ruby ../tool/runruby.rb --extout=.ext -- "$poc/verify.rb" --ripper > "$work/ripper-base"

git -C .. apply "$poc/parser.patch"
cp "$poc/parse.errors" ..
make -j8
ruby "$poc/verify.rb" "$work/miniruby-base" ./miniruby
ruby ../tool/runruby.rb --extout=.ext -- "$poc/verify.rb" --ripper > "$work/ripper-spec"
diff -u "$work/ripper-base" "$work/ripper-spec"
make -j8 btest RUN_OPTS=--parser=parse.y
make -j1 test-all RUN_OPTS=--parser=parse.y TESTS='../test/ruby/test_syntax.rb ../test/ruby/test_parse.rb ../test/ripper'
```

The final command loads the Ripper test files into one process because several files define tests on the same class. The verification script prints each input and its actual diagnostic from both builds. It also compares complete output and exit status for valid inputs and errors that share tokens with the selected clauses, including `def self.if then` and `proc { x => }`. For example, `{1 => }` changes from `syntax error, unexpected '}'` to `expected a hash value after '=>'`. The unmatched `x.(` still reports `syntax error, unexpected end-of-input, expecting ')'`. [Ten input and message pairs](verify.rb)

## Results

On arm64 macOS with Apple Clang 21 and BASERUBY 3.4.13, the patched build passed all 2,148 bootstrap tests. The syntax, parse and Ripper suites passed 742 tests with 13,494 assertions. Ripper's line, column and message matched the original build for all 20 parse-error callbacks from the 19 invalid inputs.

Each clause in this specification needs only the last shifted state and captures no values or locations. The generated parser records that state on a shift. The table compares it with the original verbose parser. Generation timings cover Lrama after CRuby's token preprocessing. The syntax check uses `miniruby --disable-gems --parser=parse.y -c` on 50 concatenated copies of CRuby's `lib/rubygems/specification.rb` (3,629,250 bytes).

| Measurement | Original | With specification |
| --- | ---: | ---: |
| Generated `parse.c` | 1,092,694 bytes | 1,108,386 bytes |
| Parser generation, median of 3 runs | 0.667 s | 0.746 s |
| Syntax check, elapsed time, median of 240 runs | 92.91 ms | 93.57 ms |
| Syntax check, child CPU time, median of 240 runs | 79.35 ms | 79.86 ms |

The benchmark ran four warmups per binary and randomized the order within each pair. Over 240 pairs the median increase was 0.76% in elapsed time (95% bootstrap interval 0.42% to 1.11%) and 0.73% in child CPU time (0.51% to 0.96%). An earlier 80-pair run of the same binaries measured a 1.26% increase in elapsed time (0.70% to 1.80%). Both elapsed-time intervals include the 1% design target.

Run the following commands from the build directory to repeat the measurements.

```sh
wc -c "$work/parse-base.c" parse.c
ruby "$poc/measure.rb" "$work/miniruby-base" ./miniruby ..
```

The ten clauses deliberately leave other errors to the verbose reporter. An earlier run exceeded the 15-second analysis budget. With the current reachability search, the command below returned `complete: true` in 4.28 seconds on arm64 macOS with Ruby 3.4.9. The input examples above were checked directly against the compiled CRuby parser.

```sh
ruby ../tool/id2token.rb ../parse.y > "$work/preprocessed.y"
ruby ../tool/lrama/exe/lrama list-errors --format=json --timeout=15 \
  -s ../parse.errors "$work/preprocessed.y"
```

### Capturing a location

The 0.76% result above applies only to the specification without captures.
To measure a location capture, replace the missing hash value clause in
`parse.errors` with the following clause and pass `--locations` to Lrama.

```
| open=tLBRACE; _* / assoc: arg_value tASSOC . arg_value @ '}'
    { yyerror1(&@open, "expected a hash value after '=>'"); }
```

This points to the opening brace. For the last row, also pass
`-Dparse.error.snapshot-aliases=true` to Lrama. That setting preserves
writes through pointers retained across shifts by copying the range of
exposed frames on each shift.

| Parser | Median elapsed time | Median paired change from original |
| --- | ---: | ---: |
| Original verbose parser | 92.77 ms | — |
| Ten clauses without captures | 91.03 ms | −0.67% |
| With `@open` | 93.26 ms | +1.51% |
| With `@open` and alias snapshots | 100.70 ms | +8.35% |

These are separate measurements on the same corpus and CRuby revision,
with Apple Clang 21 and BASERUBY 3.4.9 on arm64 macOS. Each of 40 rounds
ran all four binaries in randomized order after four warmups per binary.
The 95% bootstrap interval for the paired change with `@open` was −1.48%
to +2.63% by default and +6.48% to +10.22% with alias snapshots.

## Proposed use in CRuby

Review the ten messages with CRuby's parser maintainers and choose which ones merit regression tests in CRuby. The examples exercise the `--parser=parse.y` backend. Prism has its own diagnostics. The rules can be evaluated individually without changing the grammar productions.
