/* A conflict resolved by %left depends on the context. */
%token X Y Z
%left X
%%
top: X pair X | Y pair Y | Z alt ;
pair: X X | X ;
alt: X Y | pair ;
