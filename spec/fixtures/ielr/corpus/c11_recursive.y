/* Lanes inside recursive lists and parentheses. */
%token X
%%
start: 'a' seq 'd' | 'b' seq 'e';
seq: item | seq ',' item;
item: 'a' left 'd' | 'a' right 'e'
    | 'b' left 'e' | 'b' right 'd'
    | '(' seq ')';
left: X X X;
right: X X X;
