//! purpose: `<~` selects the right token for the same length and the longer match for different lengths
//! requirements: PREC-03 PREC-08 SCAN-02
//! verdict: accept
//! golden: "if" => IF | ok
//! golden: "ifx" => ID | ok
//! golden: "i" => ID | ok
//! golden: "ab" => ABC2 | ok
//! golden: "abc" => ABC2 | ok
%token-pattern ID /[ifx]+/
%token-pattern IF /if/
%token-pattern ABC1 /ab|a/
%token-pattern ABC2 /ab|abc/
%lex-prec ID <~ IF
%lex-prec ABC1 <~ ABC2
%%
s: ID | IF | ABC1 | ABC2;
