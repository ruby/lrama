%define lr.type ielr
%token c b a
%%
s: n0 n0 n1 n1;
n0: n1 c | b a c | b a c;
n1: n1 n1 | c n1 n0 %prec b | c n1 n0 | %empty;
