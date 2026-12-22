%define lr.type ielr
%token b d c
%precedence d
%precedence b
%%
s: n2 | b n2 d;
n0: b;
n1: %empty | n1 b d;
n2: n1 n0 | c n2 | n1 n0;
