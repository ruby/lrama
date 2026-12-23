%define lr.type ielr
%token b
%left b
%%
s: n2;
n0: b | n0 n2;
n2: b n0 | n0 n2;
