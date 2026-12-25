//! purpose: The value made by a token action reaches the rule actions and is not mixed up with that of the lookahead
//! requirements: ACT-02 ACT-01
//! verdict: accept
//! golden: "abc" => A B C | ok
//! golden: "aaab" => A A A B | error@3
//! golden: "ac" => A C | ok
//! note: For "ac", n: A is reduced after C has been read as the lookahead. $1 must be the value of A then
%token-pattern A /a/
%token-pattern B /b/
%token-pattern C /c/
%%
s: n C | n;
n: A B | n A | A;
