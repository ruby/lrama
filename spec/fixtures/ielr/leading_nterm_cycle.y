%define lr.type ielr
%token b a c
%%
s: n0 n0 n3;
n0: n0 %prec b | a n3 %prec c | a error | a n3 %prec c | a %prec b;
n1: n0 | %empty | b n0;
n2: a | n1 | n3 c | n3 c;
n3: n0 n1 n0 | %empty | n3 a n2;
