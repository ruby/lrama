%{
#include <stdio.h>
%}
%code provides {
  static int yylex(YYSTYPE *, YYLTYPE *);
  static void yyerror(YYLTYPE *, const char *);
}
%expect 0
%locations
%union { int i; struct { int count; int sum; } list; }
%token <i> NUM
%type <i> fallback optional marker enclosed trailing closed
%type <list> none

%rule %inline list_new(X) <list> : X { $$.count = 1; $$.sum = $1; };
%rule %inline list_add(items, X) <list> : items X { $$ = $1; ++$$.count; $$.sum += $2; };
%rule second(X, Y) : X Y { $$ = $2; };
%rule %inline angled : '<' NUM '>' { $$ = $2; };
%rule %inline negative <i> : | '-' NUM { $$ = -$2; };
%rule bracketed(X) : delimited('[', X, ']') { $$ = $1; };

%%
start: 'd' delimited('(', NUM, ')') NUM { printf("%d %d", $2, $3); }
     | 'm' preceded('+', terminated(NUM, ';')) { printf("%d ", $2); } NUM { printf("%d %d", $2, $4); }
     | 'b' bracketed(NUM) { printf("%d", $2); }
     | 'u' second(NUM, untyped) { printf("%d", $<i>2); }
     | 'a' angled { printf("%d", $2); }
     | 'o' option(preceded('=', NUM))<i> { printf("%d", $2); }
     | 'f' option(NUM, fallback) { printf("%d", $2); }
     | 'w' optional { printf("%d", $2); }
     | 'i' ioption(NUM)<i> '!' { printf("%d", $2); }
     | 'e' enclosed { printf("%d", $2); }
     | 't' trailing { printf("%d", $2); }
     | 'c' closed { printf("%d", $2); }
     | 'z' angled negative '!' { printf("%d", $3); }
     | 's' delimited('(', option(separated_nonempty_list(',', NUM, list_new, list_add), none), ')')
         { printf("%d %d", $2.count, $2.sum); }
     | 'v' '(' separated_list(',', NUM, none, list_new, list_add) ')' { printf("%d %d", $3.count, $3.sum); }
     | 'l' list(terminated(NUM, ';'), none, list_add) { printf("%d %d", $2.count, $2.sum); }
     | 'n' nonempty_list(NUM, list_new, list_add) { printf("%d %d", $2.count, $2.sum); }
     ;
untyped: NUM { $<i>$ = $1; };
fallback: %empty { $$ = 42; };
optional: ioption(NUM) marker;
marker: '!' { $$ = 99; };
enclosed: delimited('(', ioption(NUM), ')');
trailing: preceded('=', ioption(NUM));
closed: terminated(ioption(NUM), ';');
none: %empty { $$.count = $$.sum = 0; };
%%
static const char *input;
static int column;

static int yylex(YYSTYPE *value, YYLTYPE *location) {
  int c = input[column];
  if (!c) return 0;
  ++column;
  if (c >= '0' && c <= '9') {
    value->i = c - '0';
    return NUM;
  }
  value->i = c;
  return c;
}

static void yyerror(YYLTYPE *location, const char *message) {
  fprintf(stderr, "%s\n", message);
}

int main(int argc, char **argv) {
  if (argc != 2) return 2;
  input = argv[1];
  return yyparse();
}
