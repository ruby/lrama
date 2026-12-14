import Exist

/-!
Bottom-up implementation of the exact scan for a single fixed token.

1. Each original stack push updates a vector of complete answers. A finite
   closed list of modes has at most 3^n vectors, so updates can be tabulated.
2. An independent certificate checker verifies a possibly smaller graph of
   product IDs. Only selected continuations need to be present in each row.
   No recursive scan or parse is required to read an ID's published answer.
-/

namespace Static.Product
open Lac

variable {M : Machine} {t i j q : Nat} {F : Summary} {rank : Rank}
         {s : Stack} {m : Mode} {b : Bool}

abbrev Answers := Mode → Option Bool

/-- Before pushing q, 'old' gives all answers on the stack below q. -/
def paste (F : Summary) (old : Answers) (q : Nat) : Answers :=
  fun m => match F q m with
  | .done v => some v
  | .blocked => none
  | .pop d => old d

def cache (F : Summary) (s : Stack) : Answers :=
  s.reverse.foldl (paste F) (fun _ => none)

theorem cache_eq_scan (F : Summary) (s : Stack) : cache F s = scan F s := by
  induction s with
  | nil => rfl
  | cons q s ih =>
    have e : cache F (q :: s) = paste F (cache F s) q := by
      simp [cache, List.foldl_append]
    rw [e,ih]
    funext d; cases e : F q d <;> simp [paste,scan,e]

/-! A finite construction, without minimization. -/
abbrev Word := List (Option Bool)

/-- The finite state space of all words of length n. -/
def words : Nat → List Word
  | 0 => [[]]
  | n+1 =>
    let ws := words n
    ws.map (List.cons none) ++ ws.map (List.cons (some false)) ++
      ws.map (List.cons (some true))

theorem words_size (n : Nat) : (words n).length = 3^n := by
  induction n with
  | zero => rfl
  | succ n ih => simp [words, ih, Nat.pow_succ]; omega

theorem words_cover (w : Word) : w ∈ words w.length := by
  induction w with
  | nil => simp [words]
  | cons v w ih =>
    have h : v :: w ∈ (words w.length).map (List.cons v) := List.mem_map_of_mem ih
    simp only [List.length_cons,words,List.mem_append]
    match v with
    | none => exact .inl (.inl h)
    | some false => exact .inl (.inr h)
    | some true => exact .inr h

def decode : List Mode → Word → Answers
  | m :: ms, v :: vs => fun d => if d = m then v else decode ms vs d
  | _, _ => fun _ => none

theorem decode_map {ms : List Mode} (a : Answers) (mem : m ∈ ms) :
    decode ms (ms.map a) m = a m := by
  induction ms with
  | nil => simp at mem
  | cons d ds ih =>
    by_cases he : m = d
    · simp [decode,he]
    · simp [decode, he, ih ((List.mem_cons.mp mem).resolve_left he)]

def update (F : Summary) (ms : List Mode) (old : Word) (q : Nat) : Word :=
  ms.map (paste F (decode ms old) q)

def encode (F : Summary) (ms : List Mode) (s : Stack) : Word :=
  s.reverse.foldl (update F ms) (ms.map (fun _ => none))

/-- Every requested continuation belongs to the finite list of modes. -/
def Closed (F : Summary) (states : List Nat) (ms : List Mode) : Prop :=
  ∀ q ∈ states, ∀ m ∈ ms, ∀ d, F q m = .pop d → d ∈ ms

variable {states : List Nat} {ms : List Mode}

theorem encode_eq (cl : Closed F states ms) (input : ∀ q ∈ s, q ∈ states) :
    encode F ms s = ms.map (scan F s) := by
  induction s with
  | nil => rfl
  | cons q s ih =>
    have e : encode F ms (q :: s) = update F ms (encode F ms s) q := by
      simp [encode, List.foldl_append]
    rw [e, ih (fun p hp => input p (List.mem_cons_of_mem q hp))]
    apply List.map_congr_left
    intro m hm
    cases e : F q m with
    | pop d =>
      have md := cl q (input q (by simp)) m hm d e
      simp [paste, scan, e, decode_map _ md]
    | _ => simp [paste, scan, e]

theorem encode_mem (cl : Closed F states ms) (input : ∀ q ∈ s, q ∈ states) :
    encode F ms s ∈ words ms.length := by
  rw [encode_eq cl input]
  simpa only [List.length_map] using words_cover (ms.map (scan F s))

theorem encode_iff_run (wf : WellFormed M t F rank) (cl : Closed F states ms)
    (input : ∀ q ∈ s, q ∈ states) (look : Mode.look ∈ ms) :
    decode ms (encode F ms s) .look = some b ↔ ∃ ks, Run M t s ks b := by
  rw [encode_eq cl input, decode_map _ look, scan_iff_run wf]

/-! Independent validation of a compressed product graph. -/
abbrev Slot := Mode × Option Bool

structure Row where
  state : Nat
  answer : Option Bool
  extra : List Slot
  deriving Repr

def Row.slots (r : Row) : List Slot := (.look, r.answer) :: r.extra

abbrev Rows := List Row

def row (G : Rows) (i : Nat) : Row := G[i]?.getD ⟨0, none, []⟩

structure Arc where
  src : Nat
  state : Nat
  dst : Nat
  deriving DecidableEq, Repr

/-- One obligation per incoming arc and slot. At the root the parent list
    is empty, so no slot requiring a return below the bottom can pass. -/
def checkSlot (F : Summary) (q : Nat) (parent : List Slot) (x : Slot) : Bool :=
  match F q x.1 with
  | .done v => decide (x.2 = some v)
  | .blocked => decide (x.2 = none)
  | .pop d => decide ((d, x.2) ∈ parent)

def checkArc (F : Summary) (G : Rows) (a : Arc) : Bool :=
  decide (a.src < G.length ∧ a.dst < G.length ∧ (row G a.dst).state = a.state) &&
    (row G a.dst).slots.all (checkSlot F a.state (row G a.src).slots)

def check (F : Summary) (G : Rows) (E : List Arc) : Bool :=
  decide (0 < G.length ∧ (row G 0).state = 0) &&
  (row G 0).slots.all (checkSlot F 0 []) &&
  E.all (checkArc F G)

inductive Path (E : List Arc) : Nat → Stack → Prop where
  | start : Path E 0 [0]
  | push {i j q : Nat} {s : Stack}
      (past : Path E i s) (arc : Arc.mk i q j ∈ E) : Path E j (q :: s)

variable {G : Rows} {E : List Arc}

private theorem slot_sound {x : Slot} {parent : List Slot}
    (h : checkSlot F q parent x = true)
    (ih : ∀ y ∈ parent, scan F s y.1 = y.2) : scan F (q :: s) x.1 = x.2 := by
  cases e : F q x.1 with
  | pop d =>
    have hp : (d, x.2) ∈ parent := by simpa [checkSlot,e] using h
    simpa [scan,e] using ih (d, x.2) hp
  | _ => simp [checkSlot,e] at h; simp [scan,e,h]

theorem slots_sound (ok : check F G E = true) (path : Path E i s) :
    ∀ x ∈ (row G i).slots, scan F s x.1 = x.2 := by
  simp only [check, Bool.and_eq_true, List.all_eq_true] at ok
  induction path with
  | start =>
    intro x hx
    exact slot_sound (ok.1.2 x hx) (by simp)
  | @push i j q s _ arc ih =>
    have ha := ok.2 ⟨i,q,j⟩ arc
    simp only [checkArc, Bool.and_eq_true, List.all_eq_true] at ha
    exact fun x hx => slot_sound (ha.2 x hx) ih

theorem answer_eq (ok : check F G E = true) (path : Path E i s) :
    (row G i).answer = scan F s .look :=
  (slots_sound ok path (.look, (row G i).answer) (by simp [Row.slots])).symm

theorem answer_iff_run (wf : WellFormed M t F rank)
    (ok : check F G E = true) (path : Path E i s) :
    (row G i).answer = some b ↔ ∃ ks, Run M t s ks b := by
  rw [answer_eq ok path, scan_iff_run wf]

theorem answer_none_iff (wf : WellFormed M t F rank)
    (ok : check F G E = true) (path : Path E i s) :
    (row G i).answer = none ↔ ¬ ∃ ks b, Run M t s ks b := by
  rw [answer_eq ok path, scan_none_iff wf]

/-- Projection and valid indices for every retained ID. -/
theorem projects (ok : check F G E = true) (path : Path E i s) :
    i < G.length ∧ s.head? = some (row G i).state := by
  simp only [check, Bool.and_eq_true, List.all_eq_true, decide_eq_true_eq] at ok
  cases path with
  | start => exact ⟨ok.1.1.1, by simp [ok.1.1.2]⟩
  | @push i j q s past arc =>
    have ha := ok.2 ⟨i,q,_⟩ arc
    simp only [checkArc, Bool.and_eq_true, decide_eq_true_eq] at ha
    exact ⟨ha.1.2.1, by simp [ha.1.2.2]⟩

/-- If the implementation relies entirely on IDs, require coverage of
    all successors, in addition to validating the retained arcs. -/
def covers (next : Nat → List Nat) (G : Rows) (E : List Arc) : Bool :=
  (List.range G.length).all fun i =>
    (next (row G i).state).all fun q =>
      E.any (fun a => decide (a.src = i ∧ a.state = q))

inductive Walk (next : Nat → List Nat) : Nat → Stack → Prop where
  | start : Walk next 0 [0]
  | push {q r : Nat} {s : Stack}
      (past : Walk next q s) (step : r ∈ next q) : Walk next r (r :: s)

variable {next : Nat → List Nat}

theorem covered (ok : check F G E = true) (full : covers next G E = true)
    (walk : Walk next q s) : ∃ i, Path E i s ∧ (row G i).state = q := by
  simp only [covers, List.all_eq_true, List.any_eq_true, decide_eq_true_eq] at full
  induction walk with
  | start =>
    have h := (projects ok .start).2
    exact ⟨0, .start, by simpa using h.symm⟩
  | @push q r s past step ih =>
    obtain ⟨i,hp,eq⟩ := ih
    obtain ⟨⟨u,v,j⟩,ha,hu,hv⟩ :=
      full i (List.mem_range.mpr (projects ok hp).1) r (eq.symm ▸ step)
    change u = i at hu
    change v = r at hv
    subst u; subst v
    have path : Path E j (r :: s) := .push hp ha
    exact ⟨j, path, by simpa using (projects ok path).2.symm⟩

theorem covered_iff_run (wf : WellFormed M t F rank) (ok : check F G E = true)
    (full : covers next G E = true) (walk : Walk next q s) :
    ∃ i, Path E i s ∧ ∀ v, ((row G i).answer = some v ↔ ∃ ks, Run M t s ks v) := by
  obtain ⟨i,path,_⟩ := covered ok full walk
  exact ⟨i,path,fun _ => answer_iff_run wf ok path⟩

/-! Instantiate the construction with the executable finite table. -/
theorem emitted_closed (t : Nat) (hg : GotoClosed M states) :
    Closed (readTab (emit M t states)) states (modes M t states) :=
  fun _ hq _ hm _ h => table_pop hg hq hm h

theorem emitted_encode_iff_run (hg : GotoClosed M states) (hs : ∀ q ∈ s, q ∈ states) :
    decode (modes M t states)
      (encode (readTab (emit M t states)) (modes M t states) s) .look = some b ↔
      ∃ ks, Run M t s ks b := by
  rw [encode_eq (emitted_closed t hg) hs, decode_map _ (by simp [modes])]
  exact table_scan_iff_run hg hs

theorem emitted_answer_iff_run (hg : GotoClosed M states) (hs : ∀ q ∈ s, q ∈ states)
    (ok : check (readTab (emit M t states)) G E = true) (path : Path E i s) :
    (row G i).answer = some b ↔ ∃ ks, Run M t s ks b := by
  rw [answer_eq ok path]
  exact table_scan_iff_run hg hs

/-! Tabulate the vector update itself. This exhaustive construction demonstrates
    existence. Practical emitters can instead build the reachable part only. -/
private def index {α : Type} [DecidableEq α] (v : α) : List α → Nat
  | [] => 0
  | x :: xs => if v = x then 0 else (index v xs) + 1

private theorem index_hit {α : Type} [DecidableEq α] {v : α} {xs : List α}
    (h : v ∈ xs) : xs[index v xs]? = some v := by
  induction xs with
  | nil => simp at h
  | cons x xs ih =>
    by_cases eq : v = x
    · simp [index, eq]
    · simp [index, eq, ih ((List.mem_cons.mp h).resolve_left eq)]

structure DFA where
  alphabet : List Nat
  initial : Nat
  transitions : List (List Nat)
  output : List (Option Bool)

/-- For dense LR states ordered from 0, the alphabet column is simply q. -/
def DFA.advance (D : DFA) (id q : Nat) : Nat :=
  ((D.transitions[id]?).getD [])[index q D.alphabet]?.getD 0

def DFA.id (D : DFA) (s : Stack) : Nat :=
  s.reverse.foldl D.advance D.initial

def DFA.observe (D : DFA) (s : Stack) : Option Bool :=
  D.output[D.id s]?.getD none

def tabulate (F : Summary) (states : List Nat) (ms : List Mode) : DFA :=
  let ws := words ms.length
  ⟨states, index (ms.map (fun _ => none)) ws,
    ws.map (fun w => states.map (fun q => index (update F ms w q) ws)),
    ws.map (fun w => decode ms w .look)⟩

theorem id_eq (cl : Closed F states ms) (hs : ∀ q ∈ s, q ∈ states) :
    (tabulate F states ms).id s = index (encode F ms s) (words ms.length) := by
  induction s with
  | nil => rfl
  | cons q s ih =>
    have tail := fun p (hp : p ∈ s) => hs p (List.mem_cons_of_mem q hp)
    have e (D : DFA) : D.id (q :: s) = D.advance (D.id s) q := by
      simp [DFA.id,List.foldl_append]
    have f : encode F ms (q :: s) = update F ms (encode F ms s) q := by
      simp [encode,List.foldl_append]
    rw [e,ih tail,f]
    simp [DFA.advance,tabulate,List.getElem?_map,index_hit (encode_mem cl tail),
          index_hit (hs q (by simp))]

theorem observe_eq (cl : Closed F states ms) (hs : ∀ q ∈ s, q ∈ states)
    (look : Mode.look ∈ ms) :
    (tabulate F states ms).observe s = scan F s .look := by
  rw [DFA.observe,id_eq cl hs]
  simp [tabulate,List.getElem?_map,index_hit (encode_mem cl hs)]
  rw [encode_eq cl hs,decode_map _ look]

def generate (M : Machine) (t : Nat) (states : List Nat) : DFA :=
  tabulate (readTab (emit M t states)) states (modes M t states)

theorem dfa_size (M : Machine) (t : Nat) (states : List Nat) :
    (generate M t states).transitions.length = 3^(modes M t states).length := by
  simp [generate,tabulate,words_size]

theorem dfa_iff_run (hg : GotoClosed M states) (hs : ∀ q ∈ s, q ∈ states) :
    (generate M t states).observe s = some b ↔ ∃ ks, Run M t s ks b := by
  rw [generate,observe_eq (emitted_closed t hg) hs (by simp [modes])]
  exact table_scan_iff_run hg hs

theorem dfa_none_iff (hg : GotoClosed M states) (hs : ∀ q ∈ s, q ∈ states) :
    (generate M t states).observe s = none ↔ ¬ ∃ ks b, Run M t s ks b := by
  rw [generate,observe_eq (emitted_closed t hg) hs (by simp [modes])]
  exact table_scan_none_iff hg hs

end Static.Product
