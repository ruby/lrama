//! purpose: Ties are symmetric and transitive, and tied tokens are added to acc
//! requirements: TIE-01 TIE-02
//! verdict: accept
//! golden: "pint" => P INT | error@1
//! golden: "pin" => P ID | ok
//! golden: "qa" => Q C | error@1
//! golden: "qint" => Q INT | error@1
//! note: Only A is accepted after Q. The ties A-B and B-C add C, and "a" is a C
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern INT /int/
%token-pattern ID /[int]+/
%token-pattern A /a/
%token-pattern B /b/
%token-pattern C /a|c/
%lex-tie INT ID
%lex-tie A B
%lex-tie B C
%lex-prec ID <~ INT
%lex-prec A <- C
%%
s: P ID | Q A | B INT | C;
