import Exact

/-!
Build exact summary tables for deterministic LR machines. An iteration never
replaces a definite result. On a finite table of state/mode pairs, at most
one change per cell is possible. The global limit is just an intermediate
mathematical object, not a procedure for use at parse time.
-/

namespace Static
open Lac

def approx (M : Machine) (t : Nat) : Nat → Summary
  | 0 => fun _ _ => .blocked
  | n + 1 => fun q m => transfer (approx M t n) q (step M t q m)

variable {M : Machine} {t n k q r : Nat} {m d : Mode}

private def Extends (F G : Summary) : Prop :=
  ∀ q m, F q m ≠ .blocked → G q m = F q m

private theorem transfer_mono {F G : Summary} (h : Extends F G)
    (q : Nat) (op : Step) (h0 : transfer F q op ≠ .blocked) :
    transfer G q op = transfer F q op := by
  cases op with
  | push r =>
    have h1 : F r .look ≠ .blocked := by
      intro eq
      simp [transfer,eq] at h0
    rw [transfer, h r .look h1, transfer]
    cases eq : F r .look with
    | pop d => exact h q d (by simpa [transfer,eq] using h0)
    | _ => rfl
  | _ => rfl

private theorem next_extends (n : Nat) : Extends (approx M t n) (approx M t (n+1)) := by
  induction n with
  | zero => exact fun _ _ h => False.elim (h rfl)
  | succ n ih => exact fun q m h => transfer_mono ih q (step M t q m) h

theorem approx_stable (le : k ≤ n) (h : approx M t k q m ≠ .blocked) :
    approx M t n q m = approx M t k q m := by
  induction le with
  | refl => rfl
  | step prev ih =>
    apply Eq.trans _ ih
    exact next_extends _ q m (by rwa [ih])

private theorem least_or_never (p : Nat → Prop) :
    ∃ k, (∀ n, p n → k ≤ n) ∧ ((∃ n, p n) → p k) := by
  by_cases hex : ∃ n, p n
  · obtain ⟨n,hn⟩ := hex
    induction n using Nat.strongRecOn with
    | ind n ih =>
      by_cases h : ∃ i, i < n ∧ p i
      · obtain ⟨i,lt,hp⟩ := h
        exact ih i lt hp
      · exact ⟨n,fun j hj => Nat.le_of_not_lt (fun lt => h ⟨j,lt,hj⟩),fun _ => hn⟩
  · exact ⟨0,fun _ _ => Nat.zero_le _,fun e => False.elim (hex e)⟩

/-- For a defined cell, the first round in which it acquired an answer. -/
noncomputable def firstRank (M : Machine) (t : Nat) : Rank :=
  fun q m => Classical.choose (least_or_never (fun n => approx M t n q m ≠ .blocked))

noncomputable def solution (M : Machine) (t : Nat) : Summary :=
  fun q m => approx M t (firstRank M t q m) q m

private theorem minimal (h : approx M t n q m ≠ .blocked) : firstRank M t q m ≤ n :=
  (Classical.choose_spec (least_or_never (fun i => approx M t i q m ≠ .blocked))).1 n h

private theorem stable (le : firstRank M t q m ≤ n) :
    approx M t n q m = solution M t q m := by
  by_cases h : ∃ i, approx M t i q m ≠ .blocked
  · exact approx_stable le
      ((Classical.choose_spec (least_or_never (fun i => approx M t i q m ≠ .blocked))).2 h)
  · simp at h
    rw [solution, h, h]

private theorem push_prev (hs : step M t q m = .push r) (h : solution M t q m ≠ .blocked)
    (e : firstRank M t q m = n + 1) :
    approx M t n r .look ≠ .blocked ∧
    ∀ d, solution M t r .look = .pop d → approx M t n q d ≠ .blocked := by
  simp only [solution,e,approx,hs] at h
  have hv : approx M t n r .look ≠ .blocked := by
    intro hv
    simp [transfer,hv] at h
  refine ⟨hv,fun d hd => ?_⟩
  simpa [transfer,stable (minimal hv),hd] using h

/-- Every deterministic machine admits a global rank-certified solution. -/
theorem solution_ok (M : Machine) (t : Nat) :
    WellFormed M t (solution M t) (firstRank M t) := by
  constructor
  · intro q m
    have helper (op : Step) : ∃ n, firstRank M t q m ≤ n ∧
        transfer (approx M t n) q op = transfer (solution M t) q op := by
      cases op with
      | push r =>
        let d := match solution M t r .look with | .pop a => a | _ => Mode.look
        let n := firstRank M t q m + firstRank M t r .look + firstRank M t q d
        refine ⟨n, by unfold n; omega, ?_⟩
        have er : approx M t n r .look = solution M t r .look :=
          stable (by unfold n; omega)
        have ed : approx M t n q d = solution M t q d := stable (by unfold n; omega)
        rw [transfer, er, transfer]
        cases e : solution M t r .look with
        | pop a => simpa [d,e] using ed
        | _ => rfl
      | _ => exact ⟨_,Nat.le_refl _,rfl⟩
    obtain ⟨n,le,eq⟩ := helper (step M t q m)
    rw [← stable (Nat.le.step le)]
    exact eq
  · intro q m r hs h
    cases e : firstRank M t q m with
    | zero => simp [solution, e, approx] at h
    | succ n => exact Nat.lt_succ_of_le (minimal (push_prev hs h e).1)
  · intro q m r d hs h hd
    cases e : firstRank M t q m with
    | zero => simp [solution, e, approx] at h
    | succ n => exact Nat.lt_succ_of_le (minimal ((push_prev hs h e).2 d hd))

/-- State/mode table, with any duplicates allowed in the bound. -/
abbrev Cells := List (Nat × Mode)

/-- Closed under exactly the dependencies of a push. -/
structure Closed (M : Machine) (t : Nat) (L : Cells) : Prop where
  deps : ∀ q m r, (q,m) ∈ L → step M t q m = .push r →
    (r,Mode.look) ∈ L ∧
    ∀ n d, approx M t n r .look = .pop d → (q,d) ∈ L

def Agrees (L : Cells) (F G : Summary) : Prop :=
  ∀ q m, (q,m) ∈ L → F q m = G q m

private def filled (F : Summary) : Cells → Nat
  | [] => 0
  | (q,m) :: L => (if F q m = .blocked then 0 else 1) + filled F L

private theorem filled_bound (F : Summary) (L : Cells) : filled F L ≤ L.length := by
  induction L with
  | nil => exact Nat.le_refl _
  | cons x xs ih => cases x; simp only [filled, List.length_cons]; split <;> omega

private theorem progress {F G : Summary} (h : Extends F G) (L : Cells) :
    filled F L ≤ filled G L ∧ (filled F L = filled G L → Agrees L F G) := by
  induction L with
  | nil => exact ⟨Nat.le_refl _,fun _ _ _ hv => False.elim (List.not_mem_nil hv)⟩
  | cons x L ih =>
    rcases x with ⟨p,d⟩
    obtain ⟨le,eq⟩ := ih
    have point :
        (if F p d = .blocked then 0 else 1 : Nat) ≤
          (if G p d = .blocked then 0 else 1 : Nat) ∧
        ((if F p d = .blocked then 0 else 1 : Nat) =
          (if G p d = .blocked then 0 else 1 : Nat) → F p d = G p d) := by
      by_cases e : F p d = .blocked
      · by_cases e' : G p d = .blocked <;> simp [e,e']
      · simp [h p d e]
    obtain ⟨le',eq'⟩ := point
    simp only [filled]
    constructor
    · omega
    · intro e q m hv
      rcases List.mem_cons.mp hv with he|he
      · cases he; exact eq' (by omega)
      · exact eq (by omega) q m he

variable {L : Cells}

/-- Some adjacent pair among rounds 0 through |L|+1 agrees on L.
    This pigeonhole step does not even require closure. -/
theorem plateau (M : Machine) (t : Nat) (L : Cells) :
    ∃ n ≤ L.length, Agrees L (approx M t n) (approx M t (n+1)) := by
  by_cases h : ∃ n ≤ L.length, Agrees L (approx M t n) (approx M t (n+1))
  · exact h
  · have grow (n : Nat) (le : n ≤ L.length + 1) : n ≤ filled (approx M t n) L := by
      induction n with
      | zero => exact Nat.zero_le _
      | succ n ih =>
        have prev := ih (by omega)
        obtain ⟨mono,agree⟩ := progress (next_extends (M := M) (t := t) n) L
        have ne : filled (approx M t n) L ≠ filled (approx M t (n+1)) L :=
          fun he => h ⟨n, by omega, agree he⟩
        omega
    have bad := Nat.le_trans (grow _ (Nat.le_refl _)) (filled_bound _ _)
    omega

private theorem repeat_round (hc : Closed M t L)
    (agree : Agrees L (approx M t k) (approx M t (k+1))) :
    Agrees L (approx M t (k+1)) (approx M t (k+2)) := by
  intro q m h
  change transfer (approx M t k) q (step M t q m) =
         transfer (approx M t (k+1)) q (step M t q m)
  cases hs : step M t q m with
  | push r =>
    obtain ⟨child,cont⟩ := hc.deps q m r h hs
    rw [transfer, transfer, ← agree r .look child]
    cases e : approx M t k r .look with
    | pop d => exact agree q d (cont k d e)
    | _ => rfl
  | _ => rfl

theorem plateau_stable (hc : Closed M t L)
    (agree : Agrees L (approx M t k) (approx M t (k+1))) (le : k ≤ n) :
    Agrees L (approx M t k) (approx M t n) ∧
    Agrees L (approx M t n) (approx M t (n+1)) := by
  induction le with
  | refl => exact ⟨fun _ _ _ => rfl,agree⟩
  | step _ ih =>
    exact ⟨fun p a hp => (ih.1 p a hp).trans (ih.2 p a hp), repeat_round hc ih.2⟩

/-- Uniform generation-time bound. No depth of the input stack appears here. -/
theorem finite_solution (hc : Closed M t L) :
    Agrees L (approx M t L.length) (solution M t) := by
  obtain ⟨i,hi,eq⟩ := plateau M t L
  have h := (plateau_stable hc eq hi).2
  intro q m hm
  exact ((plateau_stable hc h (Nat.le_add_right L.length (firstRank M t q m))).1 q m hm).trans
    (stable (Nat.le_add_left _ _))

/-- Q contains all destinations of its defined GOTO operations. -/
def GotoClosed (M : Machine) (Q : List Nat) : Prop :=
  ∀ q a r, q ∈ Q → M.go q a = some r → r ∈ Q

/-- Pending continuations of a rule with k symbols need only 0 through k−1. -/
def modes (M : Machine) (t : Nat) (Q : List Nat) : List Mode :=
  .look :: Q.flatMap (fun q => match M.act q t with
    | .reduce a k => (List.range k).map (Mode.pending a)
    | _ => [])

def cells (M : Machine) (t : Nat) (Q : List Nat) : Cells :=
  Q.flatMap fun q => (modes M t Q).map (fun d => (q,d))

variable {Q : List Nat} {a : Nat}

theorem mem_cells :
    (q,m) ∈ cells M t Q ↔ q ∈ Q ∧ m ∈ modes M t Q := by
  simp [cells]

private theorem mem_pending :
    Mode.pending a k ∈ modes M t Q ↔ ∃ p ∈ Q, ∃ w, M.act p t = .reduce a w ∧ k < w := by
  constructor
  · intro h
    obtain ⟨p,hp,ha⟩ := List.mem_flatMap.mp ((List.mem_cons.mp h).resolve_left (by simp))
    cases he : M.act p t with
    | reduce a' w =>
      simp [he] at ha
      obtain ⟨hw,rfl⟩ := ha
      exact ⟨p,hp,w,he,hw⟩
    | _ => simp [he] at ha
  · rintro ⟨p,hp,w,he,hw⟩
    exact List.mem_cons.mpr (.inr (List.mem_flatMap.mpr ⟨p,hp,by simp [he,hw]⟩))

private theorem step_pop (hq : q ∈ Q) (hm : m ∈ modes M t Q) (hs : step M t q m = .pop d) :
    d ∈ modes M t Q := by
  cases m with
  | pending a k =>
    cases k with
    | zero => simp [step,toGoto] at hs; split at hs <;> contradiction
    | succ k =>
      simp [step] at hs
      subst d
      obtain ⟨p,hp,w,he,hw⟩ := mem_pending.mp hm
      exact mem_pending.mpr ⟨p,hp,w,he,by omega⟩
  | look =>
    cases he : M.act q t with
    | reduce a k =>
      cases k with
      | zero => simp [step,he,toGoto] at hs; split at hs <;> contradiction
      | succ k =>
        simp [step,he] at hs
        subst d
        exact mem_pending.mpr ⟨q,hq,k+1,he,by omega⟩
    | _ => simp [step,he] at hs

private theorem step_push (hg : GotoClosed M Q) (hq : q ∈ Q) (hs : step M t q m = .push r) :
    r ∈ Q := by
  have go (a : Nat) (h : toGoto M q a = .push r) : r ∈ Q := by
    cases e : M.go q a with
    | some u => simp [toGoto,e] at h; subst u; exact hg q a r hq e
    | none => simp [toGoto,e] at h
  cases m with
  | pending a k =>
    cases k with
    | zero => exact go a hs
    | succ k => simp [step] at hs
  | look =>
    cases he : M.act q t with
    | reduce a k =>
      cases k with
      | zero => exact go a (by simpa [step,he] using hs)
      | succ k => simp [step,he] at hs
    | _ => simp [step,he] at hs

theorem approx_pop (hg : GotoClosed M Q) (hq : q ∈ Q) (hm : m ∈ modes M t Q)
    (h : approx M t n q m = .pop d) : d ∈ modes M t Q := by
  induction n generalizing q m d with
  | zero => simp [approx] at h
  | succ n ih =>
    change transfer (approx M t n) q (step M t q m) = .pop d at h
    cases hs : step M t q m with
    | pop d' =>
      simp [transfer,hs] at h
      subst d'
      exact step_pop hq hm hs
    | push r =>
      cases hr : approx M t n r .look with
      | pop a =>
        have ha := ih (step_push hg hq hs) (by simp [modes]) hr
        exact ih hq ha (by simpa [transfer,hs,hr] using h)
      | _ => simp [transfer,hs,hr] at h
    | _ => simp [transfer,hs] at h

theorem cells_closed (hg : GotoClosed M Q) (t : Nat) : Closed M t (cells M t Q) := by
  constructor
  intro q m r h hs
  obtain ⟨hq,_⟩ := mem_cells.mp h
  have hr := step_push hg hq hs
  have look : Mode.look ∈ modes M t Q := by simp [modes]
  exact ⟨mem_cells.mpr ⟨hr,look⟩,
    fun _ _ h' => mem_cells.mpr ⟨hq,approx_pop hg hr look h'⟩⟩

/-- An executable finite approximant, intended to be tabulated once, at generation time. -/
def compile (M : Machine) (t : Nat) (Q : List Nat) : Summary :=
  approx M t (cells M t Q).length

variable {s : Stack} {b : Bool}

theorem compiled_scan (hg : GotoClosed M Q) (hs : ∀ q ∈ s, q ∈ Q) (hm : m ∈ modes M t Q) :
    scan (compile M t Q) s m = scan (solution M t) s m := by
  induction s generalizing m with
  | nil => rfl
  | cons q s ih =>
    have hq := hs q (by simp)
    have eq : compile M t Q q m = solution M t q m :=
      finite_solution (cells_closed hg t) q m (mem_cells.mpr ⟨hq,hm⟩)
    rw [scan,scan,← eq]
    cases e : compile M t Q q m with
    | pop d => exact ih (fun p hp => hs p (by simp [hp])) (approx_pop hg hq hm e)
    | _ => rfl

/-- All finite answers agree, for any length of the initial stack. -/
theorem finite_scan_iff_run (hg : GotoClosed M Q) (hs : ∀ q ∈ s, q ∈ Q) :
    scan (compile M t Q) s .look = some b ↔ ∃ ks, Run M t s ks b := by
  rw [compiled_scan hg hs (by simp [modes])]
  exact scan_iff_run (solution_ok M t)

/-- The third value signifies exactly absence of a finite Boolean answer. -/
theorem finite_scan_none_iff (hg : GotoClosed M Q) (hs : ∀ q ∈ s, q ∈ Q) :
    scan (compile M t Q) s .look = none ↔ ¬ ∃ ks b, Run M t s ks b := by
  rw [compiled_scan hg hs (by simp [modes])]
  exact scan_none_iff (solution_ok M t)


/-! Concrete, finite storage. All objects needed to answer queries are now lists.
    A real backend can replace association-list lookups by dense indices. -/
abbrev Tab := List ((Nat × Mode) × Exit)

def readTab (A : Tab) : Summary := fun q m => (A.lookup (q,m)).getD .blocked

private def materialize (L : Cells) (F : Summary) : Tab :=
  L.map (fun p => (p,F p.1 p.2))

private theorem read_materialize (L : Cells) (F : Summary) :
    Agrees L (readTab (materialize L F)) F := by
  intro q m h
  induction L with
  | nil => simp at h
  | cons x xs ih =>
    by_cases he : (q,m) = x
    · subst x
      simp [materialize, readTab]
    · have ih' := ih ((List.mem_cons.mp h).resolve_left he)
      simpa [materialize,readTab,List.lookup_cons,show ((q,m) == x) = false from
        beq_eq_false_iff_ne.mpr he] using ih'

/-- Each pass uses only the preceding finite table. Missing entries in
    round zero mean bottom. Subsequent passes write all declared entries. -/
def build (M : Machine) (t : Nat) (L : Cells) : Nat → Tab
  | 0 => []
  | k+1 =>
    let prev := build M t L k
    materialize L (fun q m => transfer (readTab prev) q (step M t q m))

theorem build_correct (hc : Closed M t L) (n : Nat) :
    Agrees L (readTab (build M t L n)) (approx M t n) := by
  induction n with
  | zero => exact fun _ _ _ => rfl
  | succ n ih =>
    intro q m h
    apply Eq.trans (read_materialize L
      (fun q m => transfer (readTab (build M t L n)) q (step M t q m)) q m h)
    change transfer (readTab (build M t L n)) q (step M t q m) =
      transfer (approx M t n) q (step M t q m)
    cases hs : step M t q m with
    | push r =>
      obtain ⟨hr,hd⟩ := hc.deps q m r h hs
      rw [transfer,transfer,ih r .look hr]
      cases e : approx M t n r .look with
      | pop d => exact ih q d (hd n d e)
      | _ => rfl
    | _ => rfl

def emit (M : Machine) (t : Nat) (Q : List Nat) : Tab :=
  let L := cells M t Q
  build M t L L.length

theorem table_entry (hg : GotoClosed M Q) (hq : q ∈ Q) (hm : m ∈ modes M t Q) :
    readTab (emit M t Q) q m = compile M t Q q m :=
  build_correct (cells_closed hg t) _ q m (mem_cells.mpr ⟨hq, hm⟩)

theorem table_pop (hg : GotoClosed M Q) (hq : q ∈ Q) (hm : m ∈ modes M t Q)
    (h : readTab (emit M t Q) q m = .pop d) : d ∈ modes M t Q := by
  rw [table_entry hg hq hm] at h
  exact approx_pop hg hq hm h

theorem table_scan (hg : GotoClosed M Q) (hs : ∀ q ∈ s, q ∈ Q) (hm : m ∈ modes M t Q) :
    scan (readTab (emit M t Q)) s m = scan (compile M t Q) s m := by
  induction s generalizing m with
  | nil => rfl
  | cons q s ih =>
    have hq := hs q (by simp)
    rw [scan,scan,table_entry hg hq hm]
    cases e : compile M t Q q m with
    | pop d => exact ih (fun p hp => hs p (by simp [hp])) (approx_pop hg hq hm e)
    | _ => rfl

theorem table_scan_iff_run (hg : GotoClosed M Q) (hs : ∀ q ∈ s, q ∈ Q) :
    scan (readTab (emit M t Q)) s .look = some b ↔ ∃ ks, Run M t s ks b := by
  rw [table_scan hg hs (by simp [modes])]
  exact finite_scan_iff_run hg hs

theorem table_scan_none_iff (hg : GotoClosed M Q) (hs : ∀ q ∈ s, q ∈ Q) :
    scan (readTab (emit M t Q)) s .look = none ↔ ¬ ∃ ks b, Run M t s ks b := by
  rw [table_scan hg hs (by simp [modes])]
  exact finite_scan_none_iff hg hs

end Static
