%define lr.type ielr
%token b c
%%
s: n1 n1 n1;
n0: b | n1 n0 c | n0 n0;
n1: n0 n0 | b n0 n0;
