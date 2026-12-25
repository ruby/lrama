//! purpose: The resolution ends for patterns with repetition, too
//! requirements: RES-05 RES-01
//! verdict: accept
//! golden: "ababa" => ODD | ok
//! golden: "abab" => EVEN | ok
//! golden: "abc" => MIX | ok
%token-pattern EVEN /(ab)+/
%token-pattern ODD /a(ba)*/
%token-pattern MIX /(a|b)*c/
%lex-prec EVEN -~ ODD
%lex-prec EVEN -~ MIX
%lex-prec ODD -~ MIX
%%
s: EVEN | ODD | MIX;
