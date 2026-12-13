# Keyword examples and backwards compatibility

Each numbered file contains code that should run and code that the new
keywords should reject. `run.jl` runs every file twice.

1. With BorrowCheck loaded, each case has to behave as labelled: a `:pass`
   case runs and a `:fail` case raises a `BorrowError`.
2. Then the keywords are removed. The parser finds every `mut`, `ref`, `owned`,
   `guarded` and `impure` keyword and only those words are cut from the source
   (compare `01_ref_arguments.jl` with `legacy/01_ref_arguments.jl`). The
   stripped files run in a new Julia process that does not load BorrowCheck.
   Every case has to run without an error, and each case that passed with the
   keywords has to return the same value.

The keywords add checks and nothing else. The desugared code only inserts a
guard call and identity markers, so stripping the keywords leaves an ordinary
Julia program that behaves the same way. The two runs confirm this for every
example.

| File | Covers |
|---|---|
| `01_ref_arguments.jl` | read-only arguments, deep immutability, mutation through helpers, aliases, closures and globals |
| `02_mut_arguments.jl` | mutable arguments, the "must be mutated" rule, value types, unannotated references |
| `03_naming_rules.jl` | the `!` rule and `impure`, both checked when a method is defined |
| `04_guarded.jl` | exclusive and shared borrows that end at their last use |
| `05_owned.jl` | moves, use after move, moving while borrowed |
| `06_keywords_as_names.jl` | existing code that uses `mut`, `ref`, `owned` and the rest as ordinary names; nothing is stripped and it runs the same in both runs |
| `07_design_decisions.jl` | aliasing through arguments (allowed) versus through a `guarded` variable (rejected), and the per-type `mut` rule |

## Running

```
cd examples/keywords
julia --project=../.. run.jl
```

This regenerates `legacy/` and `REPORT.md`, which holds the result tables and
every error message. To run a single file:

```
julia --project=../.. -e 'using BorrowCheck; include("04_guarded.jl"); foreach(println, CASES)'
julia -e 'include("legacy/04_guarded.jl"); foreach(println, CASES)'    # plain Julia
```
