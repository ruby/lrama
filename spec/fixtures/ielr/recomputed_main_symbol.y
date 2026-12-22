%define lr.type ielr
%token a c
%%
s: a n1 | c n1 n0;
n0: c c | c n1;
n1: c | n1 a n0;
