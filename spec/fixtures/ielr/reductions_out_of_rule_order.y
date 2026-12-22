%define lr.type ielr
%token c b a
%left a
%left b
%right c
%%
s: error c c n1 n0 | n0 n0;
n0: %empty | %empty | c n1 %prec b;
n1: a a n3 | %empty | a n1;
n2: %empty %prec c | n1 | %empty;
n3: n1 n1 %prec b | c n0 | c n3 b;
