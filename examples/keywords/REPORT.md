# Keyword examples: results

`run.jl` generated this file on Julia 1.13.5.

- *with keywords*: BorrowCheck is loaded. `✓` means the case behaved as labelled.
- *keywords removed*: the same file with the keywords cut out (see `legacy/`), run in a new Julia process without BorrowCheck. `✓` means it ran without an error and, for cases that pass with the keywords, returned the same value.

## `01_ref_arguments.jl`

Keywords removed: `ref`, `ref`, `ref`, `ref`, `ref`, `ref`, `ref`, `ref`

| case | expected with keywords | with keywords | keywords removed |
|---|---|---|---|
| read-only loop | runs | ✓ ran | ✓ ran |
| string, maximum, sort (copy) | runs | ✓ ran | ✓ ran |
| copy then mutate the copy | runs | ✓ ran | ✓ ran |
| helper mutates the ref argument | rejected | ✓ rejected | ✓ ran |
| mutation through a local alias | rejected | ✓ rejected | ✓ ran |
| deep: mutating an inner vector | rejected | ✓ rejected | ✓ ran |
| mutation inside a closure | rejected | ✓ rejected | ✓ ran |
| ref argument escapes into a global | rejected | ✓ rejected | ✓ ran |

<details><summary>Messages with keywords</summary>

**helper mutates the ref argument**
```
BorrowError: in `normalize(::Vector{Float64})`:
  - `ref x` is mutated: line 25: `center_in_place` → `memoryrefset!` (_setindex! at array.jl:1025)
```

**mutation through a local alias**
```
BorrowError: in `zero_first(::Vector{Float64})`:
  - `ref x` is mutated: line 31: `setindex!` → `memoryrefset!` (_setindex! at array.jl:1025)
```

**deep: mutating an inner vector**
```
BorrowError: in `clear_inner(::Vector{Vector{Int64}})`:
  - `ref rows` is mutated: line 36: `empty!` → `setfield!` (_deleteend! at array.jl:1290)
```

**mutation inside a closure**
```
BorrowError: in `apply_all(::Vector{Float64})`:
  - `ref x` is mutated: line 41: `foreach` → `memoryrefset!` (_setindex! at array.jl:1025)
```

**ref argument escapes into a global**
```
BorrowError: in `remember(::Vector{Float64})`:
  - `ref x` is mutated: line 47: `push!` → `_growend_internal!` → ccall `jl_genericmemory_copyto` (unsafe_copyto! at genericmemory.jl:143)
  - `ref x` escapes into global state: stored into external memory (line 47)
```

</details>

## `02_mut_arguments.jl`

Keywords removed: `mut`, `ref`, `mut`, `mut`, `mut`, `mut`, `mut`, `mut`, `mut`, `ref`

| case | expected with keywords | with keywords | keywords removed |
|---|---|---|---|
| mut out, ref x, value k | runs | ✓ ran | ✓ ran |
| mut struct field | runs | ✓ ran | ✓ ran |
| sort! a mut argument | runs | ✓ ran | ✓ ran |
| mutation on only one path | runs | ✓ ran | ✓ ran |
| unannotated value argument (Float64) | runs | ✓ ran | ✓ ran |
| mut argument never mutated | rejected | ✓ rejected | ✓ ran |
| mut argument never mutated, any type | rejected | ✓ rejected | ✓ ran |
| mut on a value type | rejected | ✓ rejected | ✓ ran |
| unannotated reference argument | rejected | ✓ rejected | ✓ ran |

<details><summary>Messages with keywords</summary>

**mut argument never mutated**
```
BorrowError: in `count_items!(::Vector{Int64})`:
  - `mut v` is not mutated on any path, for any argument type; declare it `ref`
```

**mut argument never mutated, any type**
```
BorrowError: in `nop!(::Vector{Int64})`:
  - `mut v` is not mutated on any path, for any argument type; declare it `ref`
```

**mut on a value type**
```
BorrowError: in `double!(::Float64, ::Vector{Float64})`:
  - `mut k`: `Float64` is passed by value and can never be mutated; remove `mut`
```

**unannotated reference argument**
```
BorrowError: in `weighted(::Vector{Float64}, ::Vector{Float64})`:
  - argument `w::Vector{Float64}` is passed by reference; mark it `mut` or `ref`
```

</details>

## `03_naming_rules.jl`

Keywords removed: `impure`, `ref`, `mut`, `ref`

| case | expected with keywords | with keywords | keywords removed |
|---|---|---|---|
| impure function with only ref arguments | runs | ✓ ran | ✓ ran |
| unannotated function keeps any name | runs | ✓ ran | ✓ ran |
| mut argument without `!` in the name | rejected | ✓ rejected | ✓ ran |
| `!` name without any mut argument | rejected | ✓ rejected | ✓ ran |

<details><summary>Messages with keywords</summary>

**mut argument without `!` in the name**
```
BorrowError: `fill_zero` has a `mut` argument, so its name must end with `!`
```

**`!` name without any mut argument**
```
BorrowError: `peek!` mutates none of its arguments: rename it to `peek`, mark the mutated argument `mut`, or declare it `impure function`
```

</details>

## `04_guarded.jl`

Keywords removed: `guarded`, `mut`, `ref`, `guarded`, `mut`, `guarded`, `mut`, `guarded`, `ref`, `guarded`, `ref`, `guarded`, `mut`, `mut`

| case | expected with keywords | with keywords | keywords removed |
|---|---|---|---|
| mutable borrow ends before readers | runs | ✓ ran | ✓ ran |
| fresh borrow in each iteration | runs | ✓ ran | ✓ ran |
| use while mutably borrowed | rejected | ✓ rejected | ✓ ran |
| mutate while immutably borrowed | rejected | ✓ rejected | ✓ ran |
| mutate through a ref borrow | rejected | ✓ rejected | ✓ ran |
| two overlapping mutable borrows | rejected | ✓ rejected | ✓ ran |

<details><summary>Messages with keywords</summary>

**use while mutably borrowed**
```
BorrowError: in `use_while_mut_borrowed()`:
  - line 25: cannot use `buf` while it is mutably borrowed by `w` (that borrow is used later)
```

**mutate while immutably borrowed**
```
BorrowError: in `mutate_while_ref_borrowed()`:
  - line 33: cannot mutate `buf` while it is borrowed by `r`
```

**mutate through a ref borrow**
```
BorrowError: in `mutate_through_ref()`:
  - line 40: cannot mutate through `ref r`
```

**two overlapping mutable borrows**
```
BorrowError: in `two_mutable_borrows()`:
  - line 47: cannot use `buf` while it is mutably borrowed by `a` (that borrow is used later)
  - line 47: cannot borrow `buf` as `b` (mut) while it is borrowed by `a` (mut)
```

</details>

## `05_owned.jl`

Keywords removed: `owned`, `owned`, `owned`, `owned`, `owned`, `ref`, `owned`

| case | expected with keywords | with keywords | keywords removed |
|---|---|---|---|
| allocate, mutate, return | runs | ✓ ran | ✓ ran |
| move then use the new owner | runs | ✓ ran | ✓ ran |
| use after move | rejected | ✓ rejected | ✓ ran |
| move while borrowed | rejected | ✓ rejected | ✓ ran |
| owned on a value type | rejected | ✓ rejected | ✓ ran |

<details><summary>Messages with keywords</summary>

**use after move**
```
BorrowError: in `use_after_move()`:
  - line 21: use of moved value `a`
```

**move while borrowed**
```
BorrowError: in `move_while_borrowed()`:
  - line 28: cannot move `a` while it is borrowed by `r`
```

**owned on a value type**
```
BorrowError: in `own_a_value()`:
  - `owned n`: `Int64` is a value type; ownership and borrows only apply to references
```

</details>

## `06_keywords_as_names.jl`

Keywords removed: none

| case | expected with keywords | with keywords | keywords removed |
|---|---|---|---|
| variable `mut` | runs | ✓ ran | ✓ ran |
| function `ref` | runs | ✓ ran | ✓ ran |
| field access `owned.items` | runs | ✓ ran | ✓ ran |
| fields named guarded/impure | runs | ✓ ran | ✓ ran |
| arguments named mut and ref | runs | ✓ ran | ✓ ran |
| `[mut 1]` is still hcat | runs | ✓ ran | ✓ ran |
| macro argument `mut` stays a name | runs | ✓ ran | ✓ ran |

<details><summary>Messages with keywords</summary>

</details>

## `07_design_decisions.jl`

Keywords removed: `mut`, `ref`, `guarded`, `guarded`, `guarded`, `mut`, `mut`

| case | expected with keywords | with keywords | keywords removed |
|---|---|---|---|
| same array as mut and ref, plain variable | runs | ✓ ran | ✓ ran |
| same array as mut and ref, guarded variable | rejected | ✓ rejected | ✓ ran |
| guarded variable with an explicit copy | runs | ✓ ran | ✓ ran |
| guarded variable in `g .= g .* 2` | rejected | ✓ rejected | ✓ ran |
| mut: mutates Vectors, called with a Dict | runs | ✓ ran | ✓ ran |
| mut: called with a value (Int) | runs | ✓ ran | ✓ ran |

<details><summary>Messages with keywords</summary>

**same array as mut and ref, guarded variable**
```
BorrowError: in `same_array_guarded()`:
  - line 16: `g` is passed to `scale_into!` in more than one argument and `scale_into!` mutates one of them; pass a `copy`
```

**guarded variable in `g .= g .* 2`**
```
BorrowError: in `broadcast_guarded()`:
  - line 26: `g` is passed to `materialize!` in more than one argument and `materialize!` mutates one of them; pass a `copy`
```

</details>

All cases behaved as expected.
