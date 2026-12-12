typedef struct
{
  YYPTRDIFF_T first, last;
} yysyntaxdiag_capture;

/* Each row stores its default edge followed by disjoint state intervals.  */
static int
yysyntaxdiag_edge (int row, int state)
{
  int base = yysyntaxdiag_rows[row];
  int low = 0, high = yysyntaxdiag_data[base + 1];
  while (low < high)
    {
      int mid = low + (high - low) / 2;
      int entry = base + 2 + 3 * mid;
      if (state < yysyntaxdiag_data[entry])
        high = mid;
      else if (state > yysyntaxdiag_data[entry + 1])
        low = mid + 1;
      else
        return yysyntaxdiag_data[entry + 2];
    }
  return yysyntaxdiag_data[base];
}

/* The DFA advances once per original frame. Copy and update the capture
   registers attached to each surviving thread before moving down the stack.  */
YY_ATTRIBUTE_UNUSED
static int
yysyntaxdiag_match (const yypcontext_t *ctx, int pattern, yysyntaxdiag_capture *result,
              YYPTRDIFF_T *end_frame)
{
  int entry = 5 * pattern;
  int first_row = yysyntaxdiag_patterns[entry], row = 0;
  int count = yysyntaxdiag_patterns[entry + 1], slots = yysyntaxdiag_patterns[entry + 2];
  int tokens = yysyntaxdiag_patterns[entry + 3], n = yysyntaxdiag_patterns[entry + 4] - 1;
  int i, matched = 0;
  YYPTRDIFF_T frame;
  yysyntaxdiag_capture local[32];
  yysyntaxdiag_capture *memory = local, *current, *next;

  if (n >= 0)
    {
      for (i = 0; i < n; ++i)
        if (yysyntaxdiag_data[tokens + i] == yypcontext_token (ctx))
          break;
      if (i == n)
        return 0;
    }
  if (slots > 16)
    {
      if (YYSIZE_MAXIMUM / (2 * YYSIZEOF (yysyntaxdiag_capture)) < YY_CAST (YYPTRDIFF_T, slots))
        return YYENOMEM;
      memory = YY_CAST (yysyntaxdiag_capture *, YYMALLOC (2 * sizeof *memory * YY_CAST (YYSIZE_T, slots)));
      if (!memory)
        return YYENOMEM;
    }
  current = memory;
  next = memory + slots;
  for (i = 0; i < count; ++i)
    current[i].first = current[i].last = -1;

  for (frame = yysyntaxdiag_top (ctx); frame >= 0; --frame)
    {
      int pc = yysyntaxdiag_edge (first_row + row, yysyntaxdiag_state (ctx, frame));
      int moves, j;
      yysyntaxdiag_capture *swap;
      row = yysyntaxdiag_data[pc++] - 2;
      if (row == -1)
        break;
      moves = yysyntaxdiag_data[pc++];
      for (j = 0; j < moves; ++j)
        {
          const yysyntaxdiag_capture *from = current + yysyntaxdiag_data[pc++] * count;
          int writes = yysyntaxdiag_data[pc++];
          yysyntaxdiag_capture *to = row == -2 ? result : next + j * count;
          for (i = 0; i < count; ++i)
            to[i] = from[i];
          while (writes-- > 0)
            {
              int tag = yysyntaxdiag_data[pc++];
              if (tag % 2)
                to[tag / 2].last = frame;
              else
                to[tag / 2].first = frame + 1;
            }
        }
      if (row == -2)
        {
          *end_frame = frame;
          matched = 1;
          break;
        }
      swap = current;
      current = next;
      next = swap;
    }
  if (memory != local)
    YYFREE (memory);
  return matched;
}

/* Alternatives share an action. The shortest match leaves the most frames
   on the stack. Equal lengths retain the first alternative.  */
YY_ATTRIBUTE_UNUSED
static int
yysyntaxdiag_choose (const yypcontext_t *ctx, int first, int count,
               yysyntaxdiag_capture *winner, yysyntaxdiag_capture *candidate)
{
  int pattern, selected = 0;
  YYPTRDIFF_T best = -1;
  for (pattern = first; pattern < first + count; ++pattern)
    {
      YYPTRDIFF_T frame = -1;
      int status = yysyntaxdiag_match (ctx, pattern, candidate, &frame);
      if (status < 0)
        return status;
      if (status && frame > best)
        {
          int slots = yysyntaxdiag_patterns[5 * pattern + 1];
          int i;
          if (winner != candidate)
            for (i = 0; i < slots; ++i)
              winner[i] = candidate[i];
          selected = pattern + 1;
          best = frame;
          if (frame == yysyntaxdiag_top (ctx))
            break;
        }
    }
  return selected;
}
