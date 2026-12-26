%{
#include <stdio.h>
%}
%code provides {
  static int yylex(YYSTYPE *, YYLTYPE *);
  static void yyerror(YYLTYPE *, const char *);
}
%expect 0
%locations
%union { int i; }
%token <i> NUM
%rule second(X, Y) : X Y { $$ = $2; };
%rule %inline angled : '<' NUM '>' { $$ = $2; };
%rule bracketed(X) : delimited('[', X, ']') { $$ = $1; };

%%
start: 'd' delimited('(', NUM, ')') NUM { printf("%d %d", $2, $3); }
     | 'm' preceded('+', terminated(NUM, ';')) { printf("%d ", $2); } NUM { printf("%d %d", $2, $4); }
     | 'b' bracketed(NUM) { printf("%d", $2); }
     | 'u' second(NUM, untyped) { printf("%d", $<i>2); }
     | 'a' angled { printf("%d", $2); }
     ;
untyped: NUM { $<i>$ = $1; };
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
