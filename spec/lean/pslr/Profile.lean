import Std

/-!
A finite per-frame peak sequence is ordered from the top of the original
stack towards the bottom. A peak counts successful speculative pushes above
the current original frame. Each original frame discarded by the walk adds
one to the available headroom. Exceeding the headroom stops the walk at the
first attempted out-of-bounds push, with the peak of *successful* pushes
still available for allocation accounting.
-/
namespace Profile

abbrev Summary := Nat × List Nat
abbrev Result := Bool × Nat

/-- Direct evaluation for headroom a. The flag means depth overflow. -/
def eval : List Nat → Nat → Result
  | [], _ => (false, 0)
  | p :: ps, a =>
    if a < p then (true, a)
    else
      let tail := eval ps (a + 1)
      (tail.1, max p tail.2)

/-- Add a higher frame. The second component contains only overflow cases. -/
def prepend (p : Nat) (s : Summary) : Summary :=
  (max p s.1, List.range p ++ s.2.drop (p + 1))

def compile : List Nat → Summary
  | [] => (0, [])
  | p :: ps => prepend p (compile ps)

def lookup (s : Summary) (a : Nat) : Result :=
  match s.2[a]? with
  | none => (false, s.1)
  | some v => (true, v)

theorem overflow_entry (p a : Nat) (s : Summary) :
    (prepend p s).2[a]? = if a < p then some a else s.2[a+1]? := by
  simp only [prepend, List.getElem?_append, List.length_range]
  split
  · exact List.getElem?_range (by omega)
  · rw [List.getElem?_drop, show p + 1 + (a - p) = a + 1 by omega]

/-- The number of strict-overflow entries cannot exceed the unbounded peak.
Each entry is at least its headroom and is strictly below that peak. -/
def Valid (s : Summary) : Prop :=
  s.2.length ≤ s.1 ∧ ∀ i v : Nat, s.2[i]? = some v → i ≤ v ∧ v < s.1

theorem prepend_valid {s : Summary} (h : Valid s) (p : Nat) : Valid (prepend p s) := by
  obtain ⟨len, val⟩ := h
  constructor
  · simp only [prepend, List.length_append, List.length_range, List.length_drop]
    omega
  · intro i v he
    rw [overflow_entry] at he
    simp only [prepend]
    split at he
    · have eq := Option.some.inj he
      constructor <;> omega
    · have hv := val (i+1) v he
      constructor <;> omega

theorem valid (ps : List Nat) : Valid (compile ps) := by
  induction ps with
  | nil => simp [Valid,compile]
  | cons p ps ih => exact prepend_valid ih p

/-- The tail peak needs no explicit max when it reports overflow.
The head has then fit, and the tail has used at least a + 1 slots. -/
theorem lookup_prepend {s : Summary} (h : Valid s) (p a : Nat) :
    lookup (prepend p s) a =
      if a < p then (true, a)
      else ((lookup s (a+1)).1, max p (lookup s (a+1)).2) := by
  unfold lookup
  rw [overflow_entry]
  by_cases t : a < p
  · simp [t]
  · rw [if_neg t, if_neg t]
    cases he : s.2[a+1]? with
    | none => rfl
    | some v =>
      have lo := (h.2 (a+1) v he).1
      simp [Nat.max_eq_right (show p ≤ v by omega)]

theorem exact_lookup (ps : List Nat) (a : Nat) : lookup (compile ps) a = eval ps a := by
  induction ps generalizing a with
  | nil => rfl
  | cons p ps ih =>
    rw [compile, lookup_prepend (valid ps), ih, eval]

/-- Exactness for all initial heights, including height = maximum. -/
theorem height_exact (ps : List Nat) (M h a : Nat) (fits : h ≤ M) (room : a = M - h) :
    lookup (compile ps) a = eval ps (M - h) ∧ h + a = M := by
  exact ⟨by rw [room, exact_lookup], by omega⟩

theorem maximum (ps : List Nat) : (compile ps).1 = ps.foldr max 0 := by
  induction ps with
  | nil => rfl
  | cons p ps ih => simp only [compile,prepend,List.foldr_cons,ih]

theorem length_bound (ps : List Nat) : (compile ps).2.length ≤ ps.foldr max 0 := by
  rw [← maximum]
  exact (valid ps).1

theorem entry_bound (ps : List Nat) (i : Nat) (hi : i < (compile ps).2.length) :
    i ≤ (compile ps).2[i] ∧ (compile ps).2[i] < ps.foldr max 0 := by
  rw [← maximum]
  exact (valid ps).2 i _ (List.getElem?_eq_getElem hi)

end Profile
