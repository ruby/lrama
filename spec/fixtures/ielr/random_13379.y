%define lr.type ielr
%token c a
%right a
%left c
%%
s: n3;
n0: c n2 | a;
n1: c;
n2: n3 | n4 n0;
n3: c n1 a | n0;
n4: c c | n1 c;
