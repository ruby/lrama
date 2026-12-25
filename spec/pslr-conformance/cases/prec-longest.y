//! purpose: `-~` selects the longer match in whichever direction it is written
//! requirements: PREC-02 SCAN-02 SCAN-04
//! verdict: accept
//! golden: "aaa" => A2 A1 | ok
//! golden: "ccc" => C2 C1 | ok
%token-pattern A1 /a/
%token-pattern A2 /aa/
%token-pattern C1 /c/
%token-pattern C2 /cc/
%lex-prec A1 -~ A2
%lex-prec C2 -~ C1
%%
s: item | s item;
item: A1 | A2 | C1 | C2;
