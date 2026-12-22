%define lr.type ielr
%token a b c
%%
s: a error b | a n c;
n: %empty;
