%define lr.type ielr
%token a e n4
%nonassoc e
%%
s: n1 | a n1 e;
n1: n2 n1 | n3;
n2: n4 | n2 e;
n3: e | e e;
