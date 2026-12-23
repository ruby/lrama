/* A small schema and query language whose hooks, columns and bounds need splits. */
%token ID NUM STR
%token CREATE DROP ALTER TABLE VIEW INDEX ON ADD COLUMN RENAME TO PRIMARY UNIQUE KEY REFERENCES CHECK
%token NOT NULL_ DEFAULT INT TEXT DATE DECIMAL
%token SELECT DISTINCT FROM WHERE GROUP HAVING ORDER BY ASC DESC LIMIT OFFSET JOIN LEFT INNER AS UNION ALL
%token INSERT INTO VALUES UPDATE SET DELETE BEGIN_ COMMIT ROLLBACK
%token AND OR IN IS LIKE BETWEEN CASE WHEN THEN ELSE END EXISTS
%token HOOK BEFORE AFTER CALL SKIP LINK COPY MOVE BOUND LOW HIGH ANY NE LE GE
%left UNION
%left OR
%left AND
%right NOT
%nonassoc '=' NE '<' '>' LE GE LIKE IN IS BETWEEN
%left '+' '-'
%left '*' '/'
%right UMINUS
%nonassoc LOW
%%
script: %empty | script command ';' ;
command: definition | query | change | transaction | hook | link | bound ;

/* The action before the end makes an empty rule, which is reduced by the next token. */
hook: HOOK BEFORE call ON | HOOK AFTER skip ON | HOOK BEFORE skip TO | HOOK AFTER call TO ;
call: ID { } done ;
skip: ID { } done ;
done: %empty ;

/* Optional words at the end of a source and of a target are not written most of the time. */
link: LINK COPY source INTO | LINK COPY target FROM | LINK MOVE source FROM | LINK MOVE target INTO ;
source: STR all distinct ;
target: STR any unique ;
all: %empty | ALL ;
distinct: %empty ;
any: %empty | ANY ;
unique: %empty ;

/* Two LOW in a row are an error only after some keywords. */
bound: BOUND LOW lows LOW | BOUND HIGH lows HIGH | BOUND ANY limits ;
lows: LOW LOW | LOW ;
limits: LOW HIGH | lows ;

definition: CREATE TABLE ID '(' columns ')'
          | CREATE VIEW ID AS query
          | CREATE index ID ON ID '(' names ')'
          | DROP TABLE ID | DROP VIEW ID | DROP INDEX ID
          | ALTER TABLE ID alteration ;
index: INDEX | UNIQUE INDEX ;
alteration: ADD COLUMN column | DROP COLUMN ID | RENAME TO ID | RENAME COLUMN ID TO ID ;
columns: column_item | columns ',' column_item ;
column_item: column | constraint ;
column: ID type attributes ;
type: INT | TEXT | DATE | DECIMAL | DECIMAL '(' NUM ')' | DECIMAL '(' NUM ',' NUM ')' ;
attributes: %empty | attributes attribute ;
attribute: NOT NULL_ | NULL_ | PRIMARY KEY | UNIQUE | DEFAULT literal | REFERENCES ID '(' ID ')' ;
constraint: PRIMARY KEY '(' names ')' | UNIQUE '(' names ')' | CHECK '(' expr ')' ;
names: ID | names ',' ID ;

query: select | query UNION select | query UNION ALL select ;
select: SELECT quantifier outputs from where group order limit ;
quantifier: %empty | DISTINCT | ALL ;
outputs: '*' | output_list ;
output_list: output | output_list ',' output ;
output: expr | expr AS ID ;
from: %empty | FROM tables ;
tables: table | tables ',' table | tables join table ON expr ;
join: JOIN | LEFT JOIN | INNER JOIN ;
table: ID | ID AS ID | '(' query ')' AS ID ;
where: %empty | WHERE expr ;
group: %empty | GROUP BY exprs having ;
having: %empty | HAVING expr ;
order: %empty | ORDER BY sorts ;
sorts: sort | sorts ',' sort ;
sort: expr | expr ASC | expr DESC ;
limit: %empty | LIMIT NUM | LIMIT NUM OFFSET NUM ;

change: INSERT INTO ID fields VALUES rows
      | INSERT INTO ID fields query
      | UPDATE ID SET settings where
      | DELETE FROM ID where ;
fields: %empty | '(' names ')' ;
rows: row | rows ',' row ;
row: '(' exprs ')' ;
settings: setting | settings ',' setting ;
setting: ID '=' expr ;
transaction: BEGIN_ | COMMIT | ROLLBACK ;

exprs: expr | exprs ',' expr ;
expr: expr OR expr | expr AND expr | NOT expr
    | expr '=' expr | expr NE expr | expr '<' expr | expr '>' expr | expr LE expr | expr GE expr
    | expr LIKE expr | expr IS NULL_ | expr IS NOT NULL_ | expr IN '(' exprs ')'
    | expr '+' expr | expr '-' expr | expr '*' expr | expr '/' expr | '-' expr %prec UMINUS
    | EXISTS '(' query ')' | operand ;
operand: name | literal | ID '(' ')' | ID '(' exprs ')' | '(' expr ')' | choice ;
name: ID | ID '.' ID ;
choice: CASE whens END | CASE whens ELSE expr END ;
whens: when | whens when ;
when: WHEN expr THEN expr ;
literal: NUM | STR | NULL_ ;
