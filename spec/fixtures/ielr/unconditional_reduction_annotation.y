%define lr.type ielr
%token a b c
%left c
%left a
%right b
%%
s: n3 | a a a a;
n0: n5 n0 | b;
n1: %empty | c b c;
n2: %empty %prec a | c | c n5 n1;
n3: n5 n3 n2 | %empty;
n4: b n0 n5 | c error a;
n5: n5 n0 n2 | %empty;
