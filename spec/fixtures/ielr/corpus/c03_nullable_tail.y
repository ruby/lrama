/* Lookaheads pass through a list of nullable symbols. */
%token X
%%
start: 'a' left 'd' | 'a' right 'e'
     | 'b' left 'e' | 'b' right 'd';
left: X o1 o1b;
right: X o2 o2b;
o1: %empty | 'p';
o2: %empty | 'q';
o1b: %empty;
o2b: %empty;
