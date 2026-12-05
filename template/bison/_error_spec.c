typedef struct
{
  YYPTRDIFF_T first, last;
} yyerrspec_capture;

/* Read a base-128 offset from a packed row header.  */
static int
yyerrspec_unsigned (const yytype_uint8 **bytes)
{
  int value = 0, shift = 0;
  int byte;
  do
    {
      byte = *(*bytes)++;
      value |= (byte & 127) << shift;
      shift += 7;
    }
  while (byte & 128);
  return value;
}

static int
yyerrspec_edge (int row, int state)
{
  int key = yyerrspec_alphabet[state];
  const yytype_uint8 *data = yyerrspec_bytes + yyerrspec_offsets[yyerrspec_rows[row]];
  int palette = yyerrspec_unsigned (&data);
  int width = *data++, n = yyerrspec_unsigned (&data);
  int index = 0, i, slot = 0;
  if (n)
    {
      int low = 0, high = n - 2;
      while (low <= high)
        {
          int mid = low + (high - low) / 2, x = 0;
          for (i = YYERRSPEC_KEY_BYTES; i > 0; --i)
            x = 256 * x + data[mid * YYERRSPEC_KEY_BYTES + i - 1];
          if (key == x)
            break;
          if (key < x)
            high = mid - 1;
          else
            low = mid + 1;
        }
      if (low > high)
        return yyerrspec_palette[palette];
      index = low + (high - low) / 2;
      data += (n - 1) * YYERRSPEC_KEY_BYTES;
    }
  else
    {
      int bit = 1 << (key % 8), byte;
      if (!(data[key / 8] & bit))
        return yyerrspec_palette[palette];
      for (i = 0; i <= key / 8; ++i)
        {
          byte = data[i];
          if (i == key / 8)
            byte &= bit - 1;
          while (byte)
            {
              ++index;
              byte &= byte - 1;
            }
        }
      data += YYERRSPEC_MASK_BYTES;
    }
  for (i = 0; i < width; ++i)
    {
      YYSIZE_T pos = YY_CAST (YYSIZE_T, index) * YY_CAST (YYSIZE_T, width) + YY_CAST (YYSIZE_T, i);
      slot |= ((data[pos / 8] >> (pos % 8)) & 1) << i;
    }
  return yyerrspec_palette[palette + 1 + slot];
}

#if !YYERRSPEC_SHIFTED_STATE_ONLY
static YYPTRDIFF_T
yyerrspec_register (const YYPTRDIFF_T *current, int source, YYPTRDIFF_T frame)
{
  return source < 2 ? frame + source : current[source - 2];
}

#endif

/* The DFA advances once per original frame. Copy and update the capture
   registers attached to each surviving thread before moving down the stack.  */
YY_ATTRIBUTE_UNUSED
static int
yyerrspec_match (const yypcontext_t *ctx, int pattern, yyerrspec_capture *result,
              YYPTRDIFF_T *length)
{
  int entry = 4 * pattern, first = yyerrspec_entries[pattern];
  int tokens = yyerrspec_patterns[entry + 2], n = yyerrspec_patterns[entry + 3] - 1;
  int i;
#if !YYERRSPEC_SHIFTED_STATE_ONLY
  int count = yyerrspec_patterns[entry], slots = yyerrspec_patterns[entry + 1];
  int row = 0, matched = 0;
  YYPTRDIFF_T frame;
  YYPTRDIFF_T local[64];
  YYPTRDIFF_T *memory = local, *current, *next;


#endif
  if (n >= 0)
    {
      for (i = 0; i < n; ++i)
        if (yyerrspec_data[tokens + i] == yypcontext_token (ctx))
          break;
      if (i == n)
        return 0;
    }
#if YYERRSPEC_SHIFTED_STATE_ONLY
  {
    int code = yyerrspec_actions[yyerrspec_edge (first, ctx->last_shift)];
    YY_USE (result);
    *length = code - 1;
    return code != 0;
  }
#else
  if (slots > 32)
    {
      if (YYSIZE_MAXIMUM / (2 * YYSIZEOF (*memory)) < YY_CAST (YYPTRDIFF_T, slots))
        return YYENOMEM;
      memory = YY_CAST (YYPTRDIFF_T *, YYMALLOC (2 * sizeof *memory * YY_CAST (YYSIZE_T, slots)));
      if (!memory)
        return YYENOMEM;
    }
  current = memory;
  next = memory + slots;
  for (i = 0; i < slots; ++i)
    current[i] = -1;

  for (frame = yyerrspec_top (ctx); frame >= 0; --frame)
    {
      int edge = yyerrspec_edge (first + row, yyerrspec_state (ctx, frame));
      int action = yyerrspec_actions[edge], pc = action / 2, accept = action % 2;
      int moves;
      YYPTRDIFF_T *swap;
      row = yyerrspec_destinations[edge] - 2;
      if (row == -1)
        break;
      if (accept)
        {
          for (i = 0; i < count; ++i)
            {
              result[i].first = yyerrspec_register (current, yyerrspec_data[pc++], frame);
              result[i].last = yyerrspec_register (current, yyerrspec_data[pc++], frame);
            }
          *length = yyerrspec_top (ctx) - frame;
          matched = 1;
        }
      moves = yyerrspec_data[pc++];
      for (i = 0; i < moves; ++i)
        next[i] = yyerrspec_register (current, yyerrspec_data[pc++], frame);
      if (row == -2)
        break;
      swap = current;
      current = next;
      next = swap;
    }
  if (memory != local)
    YYFREE (memory);
  return matched;
#endif
}

/* Alternatives share an action. The shortest match leaves the most frames
   on the stack. Equal lengths retain the first alternative.  */
YY_ATTRIBUTE_UNUSED
static int
yyerrspec_choose (const yypcontext_t *ctx, int first, int count,
               yyerrspec_capture *winner, yyerrspec_capture *candidate)
{
  int pattern, selected = 0;
  YYPTRDIFF_T best = -1;
  for (pattern = first; pattern < first + count; ++pattern)
    {
      YYPTRDIFF_T length = -1;
      int status = yyerrspec_match (ctx, pattern, candidate, &length);
      if (status < 0)
        return status;
      if (status && (best < 0 || length < best))
        {
          int slots = yyerrspec_patterns[4 * pattern];
          int i;
          if (winner != candidate)
            for (i = 0; i < slots; ++i)
              winner[i] = candidate[i];
          selected = pattern + 1;
          best = length;
          if (!length)
            break;
        }
    }
  return selected;
}
