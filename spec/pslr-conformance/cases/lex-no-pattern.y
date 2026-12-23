//! purpose: A token which is used in a rule but has no pattern is refused
//! requirements: LEX-05
//! verdict: reject
%token B
%token-pattern A /a/
%%
s: A B;
