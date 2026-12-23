%define lr.type ielr
%token c b a
%nonassoc a
%%
s: n3 | n1 c b b | n0 a c b;
n0: b a | n1 a %prec b | a;
n1: n1 n3 | a n3;
n2: a | %empty | error b n0 n4;
n3: n4 %prec c | n2 | b n2;
n4: n2 n2 | a | %empty;
