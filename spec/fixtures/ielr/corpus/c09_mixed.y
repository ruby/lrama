/* A conflict which IELR removes and one which it must keep. */
%token a b c d e IF ELSE X
%%
s: a l d | b r d | a r e | b l e | i;
l: c;
r: c;
i: IF i | IF i ELSE i | X;
