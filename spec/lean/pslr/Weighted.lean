import Exact
import Profile

namespace Static
open Lac

/-- Remaining headroom counts additional states permitted above the current stack. -/
inductive Fits (M : Machine) (t : Nat) : Nat → Mode → Stack → Bool → Prop where
  | done {a q m s b} (act : step M t q m = .done b) : Fits M t a m (q :: s) b
  | pop {a q m s d b} (act : step M t q m = .pop d) (tail : Fits M t (a+1) d s b) :
      Fits M t a m (q :: s) b
  | push {a q m s r b} (act : step M t q m = .push r)
      (tail : Fits M t a .look (r :: q :: s) b) : Fits M t (a+1) m (q :: s) b

abbrev Peaks := Nat → Mode → Nat

def peakStep (F : Summary) (P : Peaks) (q : Nat) : Step → Nat
  | .push r =>
    match F r .look with
    | .pop d => max (P r .look + 1) (P q d)
    | _ => P r .look + 1
  | _ => 0

def PeakOK (M : Machine) (t : Nat) (F : Summary) (P : Peaks) : Prop :=
  ∀ q m, F q m ≠ .blocked → P q m = peakStep F P q (step M t q m)

def tracePeaks (F : Summary) (P : Peaks) : Stack → Mode → List Nat
  | [], _ => []
  | q :: s, m =>
    P q m :: (match F q m with
    | .pop d => tracePeaks F P s d
    | _ => [])

def within (F : Summary) (P : Peaks) (a : Nat) (s : Stack) (m : Mode) : Prop :=
  (Profile.eval (tracePeaks F P s m) a).1 = false

variable {M : Machine} {t q r a : Nat} {F : Summary} {rank : Rank} {P : Peaks}
         {s : Stack} {m : Mode} {b : Bool}

private theorem within_cons :
    within F P a (q :: s) m ↔ P q m ≤ a ∧
      match F q m with
      | .pop d => within F P (a+1) s d
      | _ => True := by
  unfold within
  rw [tracePeaks,Profile.eval]
  split
  · rename_i lt
    simp [Nat.not_le_of_lt lt]
  · rename_i le
    cases e : F q m <;> simp [Nat.le_of_not_lt le, Profile.eval]

private theorem fits_exec (h : Fits M t a m s b) : Exec M t m s b := by
  induction h with
  | done act => exact .done act
  | pop act _ ih => exact .pop act ih
  | push act _ ih => exact .push act ih

private theorem exec_active (wf : WellFormed M t F rank) (h : Exec M t m (q :: s) b) :
    F q m ≠ .blocked := by
  intro e
  have answer := scan_complete wf.eqn h
  simp [scan,e] at answer

/-- Expanding one push consumes one unit of headroom. If the pushed
    frame returns, the resumed frame regains that unit. -/
private theorem expand_peak (wf : WellFormed M t F rank) (pk : PeakOK M t F P)
    (act : step M t q m = .push r) (h : Exec M t m (q :: s) b) :
    within F P (a+1) (q :: s) m ↔ within F P a (r :: q :: s) .look := by
  have he := wf.eqn q m
  have hp := pk q m (exec_active wf h)
  rw [act] at he hp
  rw [within_cons, within_cons]
  cases child : F r .look with
  | pop d =>
    simp [peakStep,transfer,child] at he hp
    simp only [child,he,hp,Nat.max_le,Nat.succ_le_succ_iff]
    rw [within_cons]
    exact and_assoc
  | _ =>
    simp [peakStep,transfer,child] at he hp
    simp [child,he,hp]

theorem fits_within (wf : WellFormed M t F rank) (pk : PeakOK M t F P)
    (h : Exec M t m s b) : Fits M t a m s b ↔ within F P a s m := by
  induction h generalizing a with
  | @done q m s b act =>
    have he := wf.eqn q m
    have hp := pk q m (exec_active wf (.done (s := s) act))
    rw [act] at he hp
    exact ⟨fun _ => by simp [within_cons,he,hp,transfer,peakStep],fun _ => .done act⟩
  | @pop q m s d b act tail ih =>
    have he := wf.eqn q m
    have hp := pk q m (exec_active wf (.pop act tail))
    rw [act] at he hp
    simp only [within_cons,he,hp,transfer,peakStep,Nat.zero_le,true_and]
    constructor
    · intro f
      cases f with
      | done e => simp [act] at e
      | push e => simp [act] at e
      | pop e ft =>
        rw [act] at e
        cases e
        exact ih.mp ft
    · exact fun ok => .pop act (ih.mpr ok)
  | @push q m s r b act tail ih =>
    cases a with
    | zero =>
      have hp := pk q m (exec_active wf (.push act tail))
      rw [act] at hp
      have bad : ¬ within F P 0 (q :: s) m := by
        intro ok
        have lo := (within_cons.mp ok).1
        cases child : F r .look <;> simp [peakStep,child] at hp <;> omega
      refine ⟨fun f => ?_,fun ok => False.elim (bad ok)⟩
      cases f <;> simp_all
    | succ a =>
      rw [expand_peak wf pk act (.push act tail), ← ih]
      constructor
      · intro f
        cases f with
        | done e => simp [act] at e
        | pop e => simp [act] at e
        | push e ft =>
          rw [act] at e
          cases e
          exact ft
      · exact fun f => .push act f

def weighted (F : Summary) (P : Peaks) (a : Nat) (s : Stack) (m : Mode) : Option Bool :=
  if (Profile.lookup (Profile.compile (tracePeaks F P s m)) a).1 then none else scan F s m

theorem weighted_iff_fits (wf : WellFormed M t F rank) (pk : PeakOK M t F P) :
    weighted F P a s m = some b ↔ Fits M t a m s b := by
  rw [weighted, Profile.exact_lookup]
  cases e : (Profile.eval (tracePeaks F P s m) a).1 with
  | false =>
    have ok : within F P a s m := e
    simp only [Bool.false_eq_true,↓reduceIte,scan_iff_exec wf]
    exact ⟨fun h => (fits_within wf pk h).mpr ok, fits_exec⟩
  | true =>
    have bad : ¬ within F P a s m := by simp [within,e]
    simp only [↓reduceIte,reduceCtorEq]
    exact ⟨False.elim,fun h => bad ((fits_within wf pk (fits_exec h)).mp h)⟩

/-- Overflow is distinguished from nontermination for a known finite run. -/
theorem overflow_iff (wf : WellFormed M t F rank) (pk : PeakOK M t F P)
    {ks : List Nat} (run : Run M t s ks b) :
    (Profile.lookup (Profile.compile (tracePeaks F P s .look)) a).1 = true ↔
      ¬ Fits M t a .look s b := by
  rw [Profile.exact_lookup, fits_within wf pk (run_to_exec run), within]
  simp

end Static

/-!
Generation of per-frame peak heights from a ranked table. For finite cells
we only need to unfold the equations one more time than the cell rank.
-/
namespace Static
open Lac
variable {M : Machine} {t q r a : Nat} {F : Summary} {rank : Rank} {P : Peaks}
         {s : Stack} {m : Mode} {b : Bool}

def peakApprox (M : Machine) (t : Nat) (F : Summary) : Nat → Peaks
  | 0 => fun _ _ => 0
  | n+1 => fun q m => peakStep F (peakApprox M t F n) q (step M t q m)

def peaks (M : Machine) (t : Nat) (F : Summary) (rank : Rank) : Peaks :=
  fun q m => peakApprox M t F (rank q m + 1) q m

private theorem peakStable (wf : WellFormed M t F rank) {n k : Nat}
    (h : F q m ≠ .blocked) (hn : rank q m < n) (hk : rank q m < k) :
    peakApprox M t F n q m = peakApprox M t F k q m := by
  induction n generalizing k q m with
  | zero => omega
  | succ n ih =>
    cases k with
    | zero => omega
    | succ k =>
      rw [peakApprox, peakApprox]
      cases act : step M t q m with
      | push r =>
        have smaller := wf.child q m r act h
        have e := wf.eqn q m
        rw [act] at e
        have nh : F r .look ≠ .blocked := by
          intro eq
          simp [transfer,eq] at e
          exact h e
        have c : peakApprox M t F n r .look = peakApprox M t F k r .look :=
          ih nh (by omega) (by omega)
        cases ch : F r .look with
        | pop d =>
          have dlt := wf.cont q m r d act h ch
          have dh : F q d ≠ .blocked := by
            simp [transfer,ch] at e
            rwa [← e]
          have p : peakApprox M t F n q d = peakApprox M t F k q d :=
            ih dh (by omega) (by omega)
          simp [peakStep,act,ch,c,p]
        | _ => simp [peakStep,act,ch,c]
      | _ => simp [act,peakStep]

theorem peaks_ok (wf : WellFormed M t F rank) : PeakOK M t F (peaks M t F rank) := by
  intro q m h
  have long := peakStable wf (n := rank q m + 1) (k := rank q m+2) h (by omega) (by omega)
  change peakApprox M t F (rank q m + 1) q m = _
  rw [long, peakApprox]
  cases act : step M t q m with
  | push r =>
    have smaller := wf.child q m r act h
    have e := wf.eqn q m
    rw [act] at e
    have nh : F r .look ≠ .blocked := by
      intro eq
      simp [transfer,eq] at e
      exact h e
    have c : peakApprox M t F (rank q m+1) r .look = peaks M t F rank r .look :=
      peakStable wf nh (by omega) (by omega)
    cases ch : F r .look with
    | pop d =>
      have dlt := wf.cont q m r d act h ch
      have dh : F q d ≠ .blocked := by
        simp [transfer,ch] at e
        rwa [← e]
      have p : peakApprox M t F (rank q m+1) q d = peaks M t F rank q d :=
        peakStable wf dh (by omega) (by omega)
      simp [peakStep,act,ch,c,p]
    | _ => simp [peakStep,act,ch,c]
  | _ => simp [act,peakStep]

theorem computed_iff_fits (wf : WellFormed M t F rank) :
    weighted F (peaks M t F rank) a s m = some b ↔ Fits M t a m s b :=
  weighted_iff_fits wf (peaks_ok wf)

end Static
