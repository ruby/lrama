/* Declarations: the famous LR(1) but not LALR(1) shape. */
%token ID
%%
decl: args result ',' ;
args: kind | names ':' kind ;
result: kind | label ':' kind ;
kind: ID ;
label: ID ;
names: label | label ',' names ;
