//! purpose: A grammar whose conflicts are resolved by precedence behaves like canonical LR(1), too (the form which motivated the paper on IELR(1))
//! requirements: LR-01
//! verdict: accept
//! golden: "aaa" => A A A | ok
//! golden: "aaaa" => A A A A | error@3
//! golden: "bab" => B A B | ok
//! golden: "baab" => B A A B | ok
%token-pattern A /a/
%token-pattern B /b/
%left A
%%
s: A n A | B n B;
n: A | A A;
