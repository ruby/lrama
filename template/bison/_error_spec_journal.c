#if !defined YYMALLOC || !defined YYFREE
# include <stdlib.h>
# ifndef YYMALLOC
#  define YYMALLOC malloc
# endif
# ifndef YYFREE
#  define YYFREE free
# endif
#endif
#ifdef __cplusplus
# include <new>
#endif

typedef struct
{
  yy_state_t state;
<%- if output.error_spec.needs_values? -%>
  YYSTYPE value;
<%- end -%>
<%- if output.error_spec.needs_locations? -%>
  YYLTYPE location;
<%- end -%>
} yyerrspec_frame;

typedef struct
{
  YYPTRDIFF_T top;
  /* Frames below low are still available in the parser stacks.  */
  YYPTRDIFF_T low;
  YYPTRDIFF_T capacity;
  yyerrspec_frame *frames;
} yyerrspec_journal;

static void
yyerrspec_free (yyerrspec_journal *journal)
{
#ifdef __cplusplus
  for (YYPTRDIFF_T i = 0; i < journal->capacity; ++i)
    journal->frames[i].~yyerrspec_frame ();
#endif
  if (journal->frames)
    YYFREE (journal->frames);
}

static int
yyerrspec_grow (yyerrspec_journal *journal, YYPTRDIFF_T needed)
{
  YYPTRDIFF_T i;
  YYPTRDIFF_T limit = YYSIZE_MAXIMUM / YYSIZEOF (yyerrspec_frame);
  YYPTRDIFF_T capacity = needed;
  yyerrspec_frame *frames;
  if (limit < needed)
    return YYENOMEM;
  if (journal->capacity <= limit / 2 && needed < journal->capacity * 2)
    capacity = journal->capacity * 2;
  frames = YY_CAST (yyerrspec_frame *, YYMALLOC (YY_CAST (YYSIZE_T, capacity) * sizeof *frames));
  if (!frames)
    return YYENOMEM;
#ifdef __cplusplus
  for (i = 0; i < capacity; ++i)
    new (frames + i) yyerrspec_frame;
#endif
  for (i = 0; i <= journal->top - journal->low; ++i)
    frames[i] = journal->frames[i];
  yyerrspec_free (journal);
  journal->frames = frames;
  journal->capacity = capacity;
  return 0;
}

static int
yyerrspec_save (yyerrspec_journal *journal, YYPTRDIFF_T base, const yy_state_t *states,
            const YYSTYPE *values, const YYLTYPE *locations)
{
  YYPTRDIFF_T needed = journal->top - base + 1;
  YY_USE (values);
  YY_USE (locations);
  if (YY_UNLIKELY (needed > journal->capacity)
      && yyerrspec_grow (journal, needed) == YYENOMEM)
    return YYENOMEM;
  while (base < journal->low)
    {
      YYPTRDIFF_T i = --journal->low;
      yyerrspec_frame *frame = &journal->frames[journal->top - i];
      frame->state = states[i];
<%- if output.error_spec.needs_values? -%>
      frame->value = values[i];
<%- end -%>
<%- if output.error_spec.needs_locations? -%>
      frame->location = locations[i];
<%- end -%>
    }
  return 0;
}
