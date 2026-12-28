/- A model of the globstar row update in Path.accepts. The previous row
   records which prefixes of the path were reachable. A globstar can
   start only before the end of the path, and can extend one position
   when that component is admissible. -/
namespace Globstar

def sweep (prev allowed : Nat → Bool) (n : Nat) : Nat → Bool
  | 0 => decide (0 < n) && prev 0
  | k + 1 => (decide (k + 1 < n) && prev (k + 1)) || (sweep prev allowed n k && allowed k)

/-- The forward update at every position equals the specification that
tries every split point and checks the entire intervening span. In
particular, the old cell at n cannot by itself match a trailing globstar. -/
theorem sweep_iff (prev allowed : Nat → Bool) (n k : Nat) :
    sweep prev allowed n k = true ↔
      ∃ j, j ≤ k ∧ j < n ∧ prev j = true ∧ ∀ i, j ≤ i → i < k → allowed i = true := by
  induction k with
  | zero => simp [sweep]
  | succ k ih =>
    rw [sweep, Bool.or_eq_true, Bool.and_eq_true, decide_eq_true_eq, Bool.and_eq_true, ih]
    constructor
    · rintro (⟨hn, h⟩ | ⟨⟨j, hj, hn, h, span⟩, last⟩)
      · exact ⟨k+1, Nat.le_refl _, hn, h, fun i lo hi => by omega⟩
      · refine ⟨j, by omega, hn, h, ?_⟩
        intro i lo hi
        by_cases e : i = k
        · exact e.symm ▸ last
        · exact span i lo (by omega)
    · rintro ⟨j, hj, hn, h, span⟩
      by_cases e : j = k+1
      · subst j
        exact Or.inl ⟨hn, h⟩
      · exact Or.inr ⟨⟨j, by omega, hn, h, fun i lo hi => span i lo (by omega)⟩,
          span k (by omega) (by omega)⟩

/-- Path.compile may collapse adjacent globstars without changing any
reachable position, including the final cell cleared by Path.accepts. -/
theorem collapse_adjacent (prev allowed : Nat → Bool) (n k : Nat) :
    sweep (sweep prev allowed n) allowed n k = true ↔ sweep prev allowed n k = true := by
  rw [sweep_iff, sweep_iff]
  constructor
  · rintro ⟨j, hj, _, first, suffix⟩
    obtain ⟨a, ha, hn, h, pre⟩ := (sweep_iff prev allowed n j).mp first
    refine ⟨a, by omega, hn, h, ?_⟩
    intro i lo hi
    by_cases e : i < j
    · exact pre i lo e
    · exact suffix i (by omega) hi
  · rintro ⟨j, hj, hn, h, span⟩
    exact ⟨j, hj, hn, (sweep_iff prev allowed n j).mpr
      ⟨j, Nat.le_refl _, hn, h, fun i lo hi => by omega⟩, span⟩

/-- Exercise the recurrence with literal components and whole globstars.
Inputs here are relative paths with nonempty components. -/
def accepts (parts pattern : List String) (dot : Bool) : Bool :=
  let allowed := fun (i : Nat) =>
    let name := parts[i]?.getD ""
    name != "." && name != ".." && (dot || !name.startsWith ".")
  let advance := fun (prev : Nat → Bool) (token : String) =>
    if token == "**" then sweep prev allowed parts.length
    else fun k => match k with
      | 0 => false
      | j+1 => prev j && parts[j]? == some token
  (pattern.foldl advance (fun i => i == 0)) parts.length

def paths : Nat → List (List String)
  | 0 => [[]]
  | n+1 => (paths n).flatMap fun rest =>
    ["a", "b", ".x", ".", "..", "😀"].map fun part => part :: rest

end Globstar

def main : IO Unit := do
  for len in [1, 2, 3, 4] do
    for parts in Globstar.paths len do
      for pattern in ["**", "a/**", "**/b", "a/**/b", "**/**/b", "**/a/**", "**/.x/**", "a/**/**/b"] do
        for dot in [false, true] do
          let expected := Globstar.accepts parts (pattern.splitOn "/") dot
          IO.println s!"{pattern}\t{String.intercalate "/" parts}\t{dot}\t{expected}"
