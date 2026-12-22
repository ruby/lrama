%define lr.type ielr
%token a c
%left a
%nonassoc c
%%
s: n2 a;
n0: c | n0 c n2 | n2;
n2: n0 c | a;
