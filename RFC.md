# RFC: opt-in argument permissions and ownership for Julia

- **Status:** draft, proof of concept
- **Implementation:** BorrowCheck.jl (Julia 1.12 and 1.13)
- **Author:** Rian
- **License:** MIT

## Summary

This RFC proposes five contextual keywords that let a method state what it does
with its arguments:

```julia
function scale!(mut out, ref x, k)
    out .= x .* k
end
```

`mut out` says the method writes through `out`. `ref x` says it never writes
through `x`, directly or through anything reachable from `x`. An unannotated
method is ordinary Julia and is never checked.

Two local declaration forms add Rust-style borrowing and ownership inside a
body:

```julia
guarded g = zeros(3)     # one mutable borrow or many immutable ones
owned a = rand(100)      # guarded plus single ownership and drop points
```

The proposal is opt-in per method and per variable. It does not change the
meaning of any program that parses today.

## Motivation

Julia marks mutating functions with a `!` suffix, but nothing checks the
convention. The name also does not say which argument changes, and a function
without `!` can still mutate its input. When a helper modifies an array it was
only supposed to read, the bug appears far from its cause.

A signature that states the permission moves that error to the definition or
the first call:

```
julia> normalize(x)          # declared `ref x`, calls a helper that centres x in place
BorrowError: in `normalize(::Vector{Float64})`:
  - `ref x` is mutated: line 10: `unsafe_center` → `memoryrefset!` (_setindex! at array.jl:1025)
```

The error is raised before the body runs, so `x` is left untouched.

## Goals and non-goals

Goals:

- express argument permissions in the signature, with no annotations required
  on callees;
- catch accidental mutation of a `ref` argument through aliases, closures,
  pointers, tasks, and callees;
- give local variables opt-in exclusive borrows and single ownership;
- stay backwards compatible, with no cost for unannotated code;
- work on stock Julia, as a POC that can inform a real compiler change.

Non-goals:

- proving data-race freedom (a `ref` argument can still be mutated by another
  task, see D1 in `DESIGN.md`);
- replacing the garbage collector, or using drop points for code generation;
- checking unannotated code;
- a full Rust-style lifetime system with reborrows and explicit regions.

## Syntax

| Keyword | Where | Meaning |
|---|---|---|
| `mut x` | argument | `x` is a reference that some path mutates, for at least one argument type the method accepts |
| `ref x` | argument | `x` is a reference and no path mutates it, or anything reachable from it |
| `impure function f!(...)` | definition | allows a `!` name with no `mut` argument, for side effects elsewhere (IO, a database); nothing else is checked |
| `guarded g = expr` | local | `g` has either one live mutable borrow or any number of immutable borrows |
| `owned a = expr` | local | like `guarded`, plus single ownership: `b = a` moves, using `a` afterwards is an error, and drop points are computed |
| `mut r = g` / `ref r = g` | local | an explicit mutable or immutable borrow |

Types and defaults work as before: `mut out::Vector{Float64}`,
`ref x::AbstractArray = default`.

The words are contextual keywords. A word is a keyword only when an identifier
(or `function`, for `impure`) follows it on the same line. That sequence is a
syntax error in Julia 1.12, so no program that parses today changes meaning.
`mut = 1`, `ref(x)`, `owned.field`, `[mut x]` (hcat) and `@m mut x` keep their
old meaning. Space-sensitive contexts are skipped.

## Rules for annotated methods

A method without annotations is never checked. Once a method uses `mut` or
`ref`, its whole signature must be consistent:

1. Every argument whose type carries mutable memory is marked `mut` or `ref`.
   Values such as `Int`, `Float64`, `String`, tuples of values, and immutable
   structs of values need no mark. For untyped arguments the check happens per
   specialization, so `average(ref x, w)` accepts `w = 2.0` and rejects
   `w = [2.0]`.
2. A `mut` argument has a reference type, and some path mutates it for at least
   one argument type the declaration allows. `nop!(mut v) = v` is rejected;
   `reset!(mut x)` that only empties vectors is accepted.
3. A `ref` argument is never mutated, never escapes into global state, and is
   never stored inside a `mut` argument.
4. A method with a `mut` argument has a name ending in `!`.
5. A name ending in `!` needs a `mut` argument, unless the function is declared
   `impure`.

Marking a value type `ref` is allowed and redundant. `mut` on a value type is
rejected, because a value cannot be mutated.

## Semantics of `ref`

`ref` is deep: anything reachable from the argument is read-only, including
caches and locks stored inside it. A type that manages its own mutation must be
passed as `mut`.

`ref` covers the duration of the call. A method may return an alias to the
argument (a closure, a view, a pointer, an integer made from a pointer), and the
caller may use it afterwards. The checker does not follow aliases across the
return. Likewise, `ref` does not prevent another task or another argument from
changing the same memory during the call: the signature describes the method,
not its call sites.

## Local rules

`guarded` allows one live mutable borrow or many immutable borrows. A borrow
ends at its last use, not at the end of the scope:

```julia
function exclusive()
    guarded buf = zeros(3)
    mut w = buf
    buf[1] = 1.0          # error: buf is used while w is still alive
    w[2] = 2.0
    buf
end
```

`owned` adds moves and drop points:

```julia
function pipeline()
    owned data = rand(100)
    total = sum(data)
    owned result = data ./ total   # data dies here
    ref view_of = result
    first(view_of)
    return result
end
```

Direct moves (`b = a`), escapes into global state, and passing an owned value to
code that stores it elsewhere are treated as the end of the local ownership.
Moves through arbitrary containers and returns are approximated as borrows.

## How it works

1. **Parser.** Two JuliaSyntax functions gain a prefix check: `parse_eq_star`
   for argument lists and `parse_eq` for statements. The package overwrites
   those methods and installs the parser globally with `Core._setparser!`.
2. **Desugaring.** The annotations become plain Julia plus a guard call at the
   top of the method. Upstream this belongs in lowering, with the annotations
   stored on `Method`.
3. **Checker.** A points-to analysis over type-inferred IR:
   - every value has a set of roots, the arguments, allocations, or local slots
     whose memory it may point into;
   - memory only changes through `setfield!`, `memoryrefset!`, pointer writes
     and `ccall`, so every mutation ends at one of those;
   - each callee gets a summary per `MethodInstance` (which arguments it
     mutates, returns, stores into each other, or leaks), and recursive calls
     are iterated to a fixpoint;
   - local borrows use liveness analysis, and moves use a forward
     "maybe moved" analysis.
4. **When it runs.** Argument types are only known once a specialization is
   compiled, so the guard triggers the check on the first call of each
   specialization, before the body executes. The analysis is static. It reads IR
   and never runs user code itself (inference may run generated-function
   generators, as the compiler does). `check(f, argtypes)` runs it without
   calling `f`, for tests and CI.

The guard costs about 9 ns per call and allocates nothing after the first
check. The first check of a method costs seconds, because it analyses Base code.
The first parse after loading the package also costs a few seconds, because the
patched parser methods are defined at runtime and must compile.

## Backwards compatibility

- The keywords are contextual and only trigger where `word identifier` would
  be a syntax error today.
- `test/compat.jl` parses every `.jl` file in Base and the stdlib with the
  original and the patched parser and finds no differences (881 files on Julia
  1.12, 922 on 1.13).
- `examples/keywords/` runs each example with the keywords, strips them, and
  runs the result on plain Julia. The stripped code runs without errors and
  returns the same values.
- Checking is opt-in per method. Unannotated code is not checked. The parser
  hook is global, though, and its first-parse cost is paid by the whole session.

## Accuracy

The test suite accepts and rejects the following, among others.

With `ref`, the checker accepts `println`, string interpolation,
`sum`/`maximum`/`extrema`, `sort`, `map` with closures, `filter`, `findfirst`,
`in`, `view`, `dot`, `norm`, `A * x` (BLAS), `Dict` lookups, mutating a copy,
broadcasting and `enumerate`.

With `mut`, it accepts `sort!`, `fill!`, `.+=`, `mul!`, `setproperty!`, nested
`w.v[1] = 0`, `Dict` insertion, `push!` and recursive mutation.

Under `ref`, it rejects field assignment, nested element assignment, `resize!`,
`delete!`, and mutation hidden in mutually recursive helpers.

The checker is conservative: it errs toward rejecting valid code.

## Known gaps

- An unresolvable print or show call is trusted to only read its non-IO
  arguments.
- A small table says which C functions write through which pointer arguments.
  Unknown C functions are assumed to write through every pointer argument.
- Pointer-to-integer laundering is tracked along direct SSA chains, not through
  tuples or other containers.
- Moves through containers and returns are approximated as borrows.
- Splatting, `invoke` and `llvmcall` are opaque, so a `ref` argument that
  reaches them is rejected.
- A reference that reaches a call the compiler cannot resolve is rejected.
  Type-unstable code must be fixed or kept out of annotated methods.
- Varargs, keyword arguments, anonymous functions, macro arguments, and
  reborrows are not supported.

## Alternatives

- **Macros** (`@mut`, `@ref`): no parser change, but argument annotations cannot
  be macros, and the syntax is noisy.
- **Wrapper types** (`Mut{T}`, `Ref{T}`): no parser change, but they change
  dispatch and allocation, and every callee would need to understand them.
- **Rust-style `&T` / `&mut T`**: familiar, but Julia has no lifetimes and a
  GC, and `&` is already bitwise and.
- **Effects on `Method`**: the upstream-friendly part of this proposal. Store
  the permissions next to the existing effects, and run the checker as an
  optional inference pass. This removes the runtime guard.
- **No new syntax, a lint only**: detect mutations statically and warn on `!`
  naming, without a permission language. Less expressive, easier to adopt.

## Path into Julia

1. Discuss the syntax and rules on Discourse.
2. Propose the two-function parser change to JuliaSyntax, enabled by version.
3. Store the annotations on `Method` during lowering, and run the checker as an
   optional inference pass. One option is a per-argument "memory is written" bit
   next to the existing effects. That removes the runtime guard.
4. Later, add read-only pointer types to `ccall` signatures, and use `owned`
   drop points in code generation.

`juliac --trim` is a particularly good fit: the world is closed, every
specialization is known at build time, dynamic dispatch is already refused, and
the binary contains no guard. A prototype could hook into
`juliac-buildscript.jl`, which already runs a verification step when `--trim`
is set.

## Open questions

- Is the contextual-keyword syntax acceptable, or should this start as macros
  or wrapper types?
- Should `ref` be shallow (like Rust's `&T` with interior mutability) or deep?
- Is the existential `mut` rule right? It requires at least one mutation path,
  which is a lint on top of a capability.
- Should `!` naming be enforced for annotated methods, given Base functions
  such as `write` and `print` that mutate without `!`?
- Is `owned` worth keeping in the POC, or should it be split into a separate
  RFC once drop points can be used?
- Which mode should be the default in production: off, warn, or error?

## Appendix: review decisions and rejected alternatives

When a claim was stronger than the implementation, the choice was between
fixing the code and fixing the wording. The decisions:

| Case | Chosen | Pitch |
|---|---|---|
| `owned`/`guarded` escapes into globals or unknown code | code | The escape summaries already exist. Treating an escape as a move (`owned`) or an error (`guarded`) makes "single ownership" true. Wording only would leave a common case unenforced. |
| Pointer integer hidden in a tuple or container | wording | A code fix needs a separate taint domain for containers (which element holds a pointer integer). Propagating roots alone makes every integer loaded from a reference object look like a pointer and causes false positives; that was tried and reverted. The README now states the SSA-chain scope and a `@test_broken` documents it. |
| `ref` alias returned in a closure, view, or pointer | wording | Forbidding any returned alias would reject useful code and is a large semantic change. `ref` is documented as covering the call; the caller owns the returned alias. |
| `ref` on a value type | wording | `ref` is a promise that holds trivially for a value, and `ref s::String` is a useful "read-only" idiom. `mut` stays rejected because it claims a mutation that cannot happen. Rejecting `ref` would break existing annotated code for no safety gain. |
| Unused `owned` drop report | code | Trivial: report that the value is never used instead of an empty location. |
| Summary fixpoint compares facts | code | Comparing full mutation witnesses oscillated and failed to converge. Comparing the key sets is the right monotone fact. |
| `solve` iteration cap | code | Silently accepting a non-converged fixpoint would be unsound. It now throws. |
| Shared mutable empty `BitSet` | code | The shared constant was safe by audit only. Fresh sets cost a little time and remove the footgun. |
| `compat.jl` calls `exit` | code | It is now a function (`compat_check`) with a script guard, and the parser hook is invoked in the latest world so it can be called from a function. |
| Guard table data race | code | An atomic snapshot of an immutable dictionary keeps the guard cheap (about 10 ns) and makes concurrent reads correct. |
| First parse after loading | wording | No package-level fix exists. Defining the patched methods at the top level is rejected during precompilation ("method overwriting is not permitted"), and eval into JuliaSyntax at the top level is rejected ("evaluation into the closed module breaks incremental compilation"). Upstream JuliaSyntax support is the real fix. |
| Unbounded caches | defer | An LRU or reset hook is an optimization, not a correctness issue. |
| String-only `BorrowError` | defer | Structured fields matter for IDE integration later; a string is enough for the POC. |
| `check` on an unannotated method | wording | It returns `true` because there is nothing to check. The README now says so. |

## Experience from TelemetryAnalysis.jl

A showcase branch (`showcase/borrowcheck` in
[RianKoja/TelemetryAnalysis.jl](https://github.com/RianKoja/TelemetryAnalysis.jl))
annotates 16 existing functions in a real package: byte-array formatting,
packet transfer functions, dependency-plan traversal, and database index
helpers. The package's 282 tests pass on Julia 1.12 and 1.13, and CI is green on
both.

What it exercised:

- `ref` on read-only arguments in pure helpers (`tf_uint*`, byte formatting,
  index validation).
- `mut` on dictionary and vector accumulators in the dependency planner.
- Recursive calls with the same `mut`/`ref` roles (`_topological_visit!`).
- Concurrent first checks, which motivated the atomic guard table.

What it exposed:

- **A dependent package cannot precompile.** BorrowCheck evaluates parser
  methods into `Base.JuliaSyntax` in `__init__`, and Julia forbids that while
  precompiling a dependent package. The showcase loads with
  `--compiled-modules=existing`. This is the main adoption blocker. Upstream
  JuliaSyntax support, or a hook that does not eval into a closed module, is the
  fix.
- **Container modeling causes false positives.** Annotating
  `_build_execution_plan` failed because mutating a local vector of execution
  nodes was blamed on the database argument: the nodes can contain a descriptor
  that points into the database. The same happened for
  `_push_execution_node!`. Both annotations were dropped. Field-sensitive
  containers, or a way to state that a local cannot alias an argument, would
  help.
- **First-check latency matters.** The threaded subprocess test needed a longer
  timeout because each annotated method pays the first-check cost.
