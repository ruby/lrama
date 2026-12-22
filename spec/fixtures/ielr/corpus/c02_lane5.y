/* Lane of five states. */
%token X
%%
start: 'a' left 'd' | 'a' right 'e'
     | 'b' left 'e' | 'b' right 'd';
left: X X X X X;
right: X X X X X;
