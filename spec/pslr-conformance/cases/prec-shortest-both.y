//! purpose: `<s` selects the right token for the same length and the shorter match for different lengths
//! requirements: PREC-07
//! verdict: accept
//! golden: "ab" => B1 X | ok
//! golden: "a" => B1 | ok
//! golden: "cd" => D1 X | ok
%token-pattern A1 /a|ab/
%token-pattern B1 /a/
%token-pattern C1 /c/
%token-pattern D1 /c|cd/
%token-pattern X /b|d/
%lex-prec A1 <s B1
%lex-prec C1 <s D1
%lex-prec D1 -s D1
%%
s: item | s item;
item: A1 | B1 | C1 | D1 | X;
