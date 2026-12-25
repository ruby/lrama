//! purpose: `-s` selects the shorter match in whichever direction it is written, and can relate a token with itself
//! requirements: PREC-06 PREC-08 SCAN-02 SCAN-04
//! verdict: accept
//! golden: "aa" => A1 A1 | ok
//! golden: "cc" => C1 C1 | ok
//! golden: "<x>x>" => COM X GT | ok
%token-pattern A1 /a/
%token-pattern A2 /aa/
%token-pattern C1 /c/
%token-pattern C2 /cc/
%token-pattern COM /<(.|\n)*>/
%token-pattern X /x/
%token-pattern GT />/
%lex-prec A1 -s A2
%lex-prec C2 -s C1
%lex-prec COM -s COM
%%
s: item | s item;
item: A1 | A2 | C1 | C2 | COM | X | GT;
