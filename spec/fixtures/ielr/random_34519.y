%define lr.type ielr
%token b c
%nonassoc b
%right c
%%
n0: b | c n0 n0 | c n0;
