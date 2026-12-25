//! purpose: A `%lex-prec` which decides no conflict is reported, and one which decides a conflict is not
//! requirements: RES-06
//! verdict: accept
%token-pattern P /p/
%token-pattern Q /q/
%token-pattern ID /[a-f]+/
%token-pattern IF /fee/
%token-pattern N1 /1/
%token-pattern N2 /12/
%lex-prec ID <~ IF
%lex-prec N1 -~ N2
%lex-prec P -~ Q
%%
s: P N1 | Q N2 | ID | IF;
