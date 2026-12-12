%{
#include <stdio.h>
#include <string.h>
#ifndef YYINITDEPTH
# define YYINITDEPTH 2
#endif
#ifndef TEST_FRAME_OFFSET
# define TEST_FRAME_OFFSET 0
#endif
static int *saved_value;
static int *saved_column;
#ifdef TEST_JOURNAL_OOM
# include <stdlib.h>
static int journal_allocations;
# define YYSTACK_USE_ALLOCA 1
# define YYMALLOC(Size) (journal_allocations++ < TEST_JOURNAL_OOM ? malloc(Size) : NULL)
#endif
%}
%define parse.error custom
%locations
%code provides {
  static int yylex(YYSTYPE *, YYLTYPE *);
  static void yyerror(YYLTYPE *, const char *);
}
%token A BAD

%%

lines: %empty | lines item 'b' ';' | lines error ';' { yyerrok; };
item: group { $$ = 777; } padding;
padding: %empty;
group: A { $1 = 888; @1.first_column = 999; $$ = 888; }
     | '(' group ')' | '[' group ']'
     | '<' A[left] { $left = 888; @left.first_column = 999; } '>'
     | '{' A inherited '}'
     | 'v' A[left] {
           saved_value = &$left;
           saved_column = &@left.first_column;
           ++*saved_value;
           ++*saved_column;
       } '+' { *saved_value = 888; *saved_column = 999; } tail;
tail: '>' | '+' tail;
inherited: %empty { $0 = 888; @0.first_column = 999; };

%%

static const char *input;
static int cursor;

static int yylex(YYSTYPE *value, YYLTYPE *loc)
{
  int c = input[cursor];
  *value = cursor + 10;
  loc->first_column = cursor + 1;
  loc->last_column = cursor + 2;
  if (c) ++cursor;
  if (c == 'a') return A;
  if (c == '!') return BAD;
  return c;
}

static void yyerror(YYLTYPE *loc, const char *message)
{
  (void)loc;
  puts(message);
}

static int yyreport_syntax_error(const yypcontext_t *ctx)
{
#ifdef TEST_STATE_MATCHER
  return yysyntax_diagnostic_diagnose(ctx) < 0 ? YYENOMEM : 0;
#else
  YYPTRDIFF_T i;
  for (i = 0; i <= yysyntaxdiag_top(ctx); ++i)
    printf("%s%d", i ? "," : "", (int)yysyntaxdiag_state(ctx, i));
  printf("/%d", (int)yypcontext_token(ctx));
  i = yysyntaxdiag_top(ctx) - TEST_FRAME_OFFSET;
  if (i > 0)
    printf(" %d:%d", *yysyntaxdiag_value(ctx, i), yysyntaxdiag_location(ctx, i)->first_column);
  putchar('\n');
  return 0;
#endif
}

int main(int argc, char **argv)
{
  char line[256];
  if (argc == 2) {
    input = argv[1];
    return yyparse();
  }
  while (fgets(line, sizeof line, stdin)) {
    line[strcspn(line, "\n")] = 0;
    input = line;
    cursor = 0;
    yyparse();
    puts("--");
  }
  return 0;
}
