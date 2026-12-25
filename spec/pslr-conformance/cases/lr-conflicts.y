//! purpose: Tables whose parser conflicts are resolved by the rules of yacc behave like canonical LR(1), too
//! requirements: LR-01
//! verdict: accept
//! golden: "i^i^i" => ID POW ID POW ID | ok
//! golden: "?i?ii:i" => IF ID IF ID ID ELSE ID | ok
//! golden: "k" => KEY | ok
//! note: Contains `%right`, an ELSE without precedence (the shift wins) and reductions of key and value (the earlier rule wins)
%token-pattern ID /i/
%token-pattern POW /\^/
%token-pattern IF /\?/
%token-pattern ELSE /:/
%token-pattern KEY /k/
%right POW
%%
s: e;
e: ID | e POW e | IF e e | IF e e ELSE e | key | value;
key: KEY;
value: KEY;
