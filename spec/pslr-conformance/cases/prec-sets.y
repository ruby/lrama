//! purpose: `%symbol-set` and `yyall` stand for all pairs of tokens, including literals
//! requirements: PREC-12
//! verdict: accept
//! golden: "if" => IF | ok
//! golden: "else" => ELSE | ok
//! golden: "elsei" => ID | ok
//! golden: "+++" => INC '+' | ok
%token-pattern ID /[a-z]+/
%token-pattern IF /if/
%token-pattern ELSE /else/
%token-pattern INC /\+\+/
%symbol-set keywords IF ELSE
%lex-prec yyall -~ yyall
%lex-prec ID <- keywords
%%
s: item | s item;
item: ID | IF | ELSE | INC | '+';
