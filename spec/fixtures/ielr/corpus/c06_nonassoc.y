/* An error by %nonassoc depends on the context. */
%token X Y Z
%nonassoc X
%%
top: X pair X | Y pair Y | Z alt ;
pair: X X | X ;
alt: X Y | pair ;
