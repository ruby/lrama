%define lr.type ielr
%token a c e
%%
n0: e n1 | a | n1;
n1: e c n0 c | e e n0 a n0 | n0 e n1;
