%define lr.type ielr
%token a b c d
%%
s: a a n1 | n3;
n0: n3 n2 | b;
n1: c n2;
n2: n0 a d | n0 a d | b c n1;
n3: n2;
