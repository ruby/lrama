//! purpose: acc contains the lookaheads of reductions and the tokens which a default reduction removes from the tables
//! requirements: ACC-01 ACC-03
//! verdict: accept
//! golden: "xif" => X IF | ok
//! golden: "xyif" => X Y IF | ok
//! golden: "zif" => Z ID | ok
%token-pattern ID /[a-w]+/
%token-pattern IF /if/
%token-pattern X /x/
%token-pattern Y /y/
%token-pattern Z /z/
%%
s: a IF | Z ID;
a: X | X Y;
