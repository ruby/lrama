/* A small programming language whose accessors, signatures and ranges need splits. */
%token ID NUM STR CHAR TRUE FALSE NIL
%token MODULE IMPORT AS EXPORT CONST VAR TYPE FUNC GET SET STRUCT ENUM ARRAY MAP
%token IF ELSE WHILE FOR IN DO SWITCH CASE DEFAULT RETURN BREAK CONTINUE TRY CATCH FINALLY THROW
%token STEP UPTO DOWNTO
%token ADD_EQ SUB_EQ MUL_EQ DIV_EQ OROR ANDAND EQ NE LE GE SHL SHR ARROW
%right '=' ADD_EQ SUB_EQ MUL_EQ DIV_EQ
%right '?' ':'
%left OROR
%left ANDAND
%left '|'
%left '^'
%left '&'
%nonassoc EQ NE
%nonassoc '<' '>' LE GE
%left SHL SHR
%left '+' '-'
%left '*' '/' '%'
%right UNARY
%left STEP
%nonassoc THEN
%nonassoc ELSE
%%
program: header imports items ;
header: %empty | MODULE path ';' ;
path: ID | path '.' ID ;
imports: %empty | imports import ;
import: IMPORT path ';' | IMPORT path AS ID ';' ;
items: %empty | items item ;
item: declaration | EXPORT declaration | function | accessor | signature | range ;

/* The names of an accessor end after three tokens. What follows depends on the keyword. */
accessor: GET field ';' | GET method '(' ')' ';' | SET field '(' ID ')' ';' | SET method ';' ;
field: ID ARROW ID ;
method: ID ARROW ID ;

/* A name is a label or a type, and the token after the next one decides it. */
signature: TYPE parameters result ',' ';' ;
parameters: kind | labels ':' kind ;
result: kind | label ':' kind ;
kind: ID ;
label: ID ;
labels: label | label ',' labels ;

/* Whether STEP belongs to the pair depends on the keyword. */
range: UPTO STEP steps STEP ';' | UPTO DOWNTO steps DOWNTO ';' | UPTO IN single ';' ;
steps: STEP STEP | STEP ;
single: STEP DOWNTO | steps ;

declaration: CONST binding ';' | VAR variables ';' | structure | enumeration ;
binding: ID annotation '=' expr ;
variables: variable | variables ',' variable ;
variable: ID annotation | ID annotation '=' expr ;
annotation: %empty | ':' type ;
type: path | ARRAY '<' type_item '>' | MAP '<' type_item ',' type_item '>' | FUNC '(' types ')' ARROW type ;
type_item: path | ARRAY | MAP ;
types: %empty | type_list ;
type_list: type | type_list ',' type ;
structure: STRUCT ID '{' members '}' ;
members: %empty | members member ;
member: ID ':' type ';' | function ;
enumeration: ENUM ID '{' enumerators '}' ;
enumerators: enumerator | enumerators ',' enumerator ;
enumerator: ID | ID '=' NUM ;

function: FUNC ID '(' formals ')' returns block ;
formals: %empty | formal_list ;
formal_list: formal | formal_list ',' formal ;
formal: ID ':' type | ID ':' type '=' literal ;
returns: %empty | ARROW type ;
block: '{' statements '}' ;
statements: %empty | statements statement ;

statement: ';' | block | declaration | expr ';' | conditional | loop | switch | jump | protected ;
conditional: IF '(' expr ')' statement %prec THEN | IF '(' expr ')' statement ELSE statement ;
loop: WHILE '(' expr ')' statement
    | DO statement WHILE '(' expr ')' ';'
    | FOR '(' ID IN expr ')' statement
    | FOR '(' optional ';' optional ';' optional ')' statement ;
optional: %empty | expr ;
switch: SWITCH '(' expr ')' '{' cases '}' ;
cases: %empty | cases case ;
case: CASE literal ':' statements | DEFAULT ':' statements ;
jump: RETURN optional ';' | BREAK ';' | CONTINUE ';' | THROW expr ';' ;
protected: TRY block handlers | TRY block handlers FINALLY block ;
handlers: %empty | handlers CATCH '(' ID ':' path ')' block ;

expr: assignment | binary | unary | postfix | expr '?' expr ':' expr ;
assignment: postfix '=' expr | postfix ADD_EQ expr | postfix SUB_EQ expr | postfix MUL_EQ expr | postfix DIV_EQ expr ;
binary: expr OROR expr | expr ANDAND expr | expr '|' expr | expr '^' expr | expr '&' expr
      | expr EQ expr | expr NE expr | expr '<' expr | expr '>' expr | expr LE expr | expr GE expr
      | expr SHL expr | expr SHR expr | expr '+' expr | expr '-' expr
      | expr '*' expr | expr '/' expr | expr '%' expr ;
unary: '-' expr %prec UNARY | '!' expr %prec UNARY | '~' expr %prec UNARY ;
postfix: primary | postfix '(' arguments ')' | postfix '[' expr ']' | postfix '.' ID ;
arguments: %empty | argument_list ;
argument_list: expr | argument_list ',' expr ;
primary: ID | literal | '(' expr ')' | '[' arguments ']' ;
literal: NUM | STR | CHAR | TRUE | FALSE | NIL ;
