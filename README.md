# BorrowCheck.jl: opt-in mutability and ownership checking for Julia

[![CI](https://github.com/RianKoja/BorrowCheck.jl/actions/workflows/ci.yml/badge.svg)](https://github.com/RianKoja/BorrowCheck.jl/actions/workflows/ci.yml)

This is a proof of concept for adding checked argument permissions and opt-in
ownership to Julia as new syntax, without breaking existing code.

```julia
function scale!(mut out, ref x, k)      # out is mutated, x is read-only, k is a value
    out .= x .* k
end
```

A method is rejected when it mutates a `ref` argument (directly, through an
alias, or inside a callee), when no path could mutate a `mut` argument, or when it
leaves a reference argument unannotated. Local variables can opt into
Rust-style exclusive borrows (`guarded`) or single ownership with moves and
drop points (`owned`).

It runs on stock Julia 1.12 and 1.13. `using BorrowCheck` installs a patched parser and
the checker; no Julia fork is needed.

The proposal is written up in [`RFC.md`](RFC.md); design decisions and open
concerns are in [`DESIGN.md`](DESIGN.md), and lessons from using it on a real
package are in [`ADOPTION.md`](ADOPTION.md).

## Motivation

Julia marks mutating functions with a `!` suffix, but nothing checks the
convention. The name also doesn't say which argument changes, and a function
without `!` can still mutate its input. When a helper modifies an array it was
only supposed to read, the bug shows up far from its cause.

With annotations, the signature states which arguments may change and the
compiler holds the method to it:

```
julia> normalize(x)          # declared `ref x`, calls a helper that centres x in place
BorrowError: in `normalize(::Vector{Float64})`:
  - `ref x` is mutated: line 10: `unsafe_center` → `memoryrefset!` (_setindex! in array.jl)
```

The error is raised before the body runs, so `x` is left untouched.

## Syntax

| Keyword | Where | Meaning |
|---|---|---|
| `mut x` | argument | `x` is a reference that some path mutates, for at least one argument type the method accepts |
| `ref x` | argument | `x` is a reference and no path mutates it, or anything reachable from it |
| `impure function f!(...)` | definition | allows a `!` name with no `mut` argument, for side effects elsewhere (IO, a database). Nothing else is checked. |
| `guarded g = expr` | local variable | `g` has either one live mutable borrow or any number of immutable borrows |
| `owned a = expr` | local variable | like `guarded`, plus single ownership: `b = a` moves, using `a` afterwards is an error, and drop points are computed |
| `mut r = g` / `ref r = g` | local variable | an explicit mutable or immutable borrow |

Types and defaults work as before: `mut out::Vector{Float64}`, `ref x::AbstractArray = default`.

### Rules for annotated methods

A method without annotations is ordinary Julia and is never checked. Once a
method uses `mut` or `ref`, its whole signature must be consistent:

1. Every argument whose type carries mutable memory is marked `mut` or `ref`.
   Values such as `Int`, `Float64`, `String`, tuples of values and immutable
   structs of values need no mark. For untyped arguments the check happens per
   specialization, so `average(ref x, w)` accepts `w = 2.0` and rejects `w = [2.0]`.
2. A `mut` argument has a reference type, and some path mutates it for at least one argument type
   the declaration allows. `nop!(mut v) = v` is rejected; `reset!(mut x)` that only empties vectors is accepted.
3. A `ref` argument is never mutated, never escapes into global state, and is never stored inside a `mut` argument.
4. A method with a `mut` argument has a name ending in `!`.
5. A name ending in `!` needs a `mut` argument, unless the function is declared `impure`.

Rules 4 and 5 are checked when the method is defined:

```
function fill_zero(mut v) end
  BorrowError: `fill_zero` has a `mut` argument, so its name must end with `!`
function peek!(ref v) end
  BorrowError: `peek!` mutates none of its arguments: rename it to `peek`, mark the mutated argument `mut`, or declare it `impure function`
```

Marking a value type `ref` is allowed and redundant (`ref s::String`): the promise
holds trivially. `mut` on a value type is rejected, because a value cannot be
mutated. `ref` covers the duration of the call: an alias returned from the method
(a closure, a view, or a pointer) can be used afterwards, and the checker does not
follow it.

### Local variables

```julia
function exclusive()
    guarded buf = zeros(3)
    mut w = buf
    buf[1] = 1.0          # error: buf is used while w is still alive
    w[2] = 2.0
    buf
end
```
```
BorrowError: in `exclusive()`:
  - line 29: cannot use `buf` while it is mutably borrowed by `w` (that borrow is used later)
```

A borrow ends at its last use rather than at the end of its scope. Plain
aliases count as borrows too (`r = g`, `row = g[1]` when the elements are
references, or storing `g` in a container); the checker infers their kind from
whether anything mutates through them.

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
```
julia> drop_points(pipeline, ())
data: dropped after line 44
result: ownership leaves the function: returned (line 47)
```

A compiler could use drop points to free memory at a known point instead of
waiting for the GC, which matters for shared libraries built with `juliac`.
This proof of concept only computes and reports them.

## Backwards compatibility

- The five keywords are contextual, as `mutable`, `abstract`, `outer` and
  `public` already are. A word counts as a keyword only when an identifier (or
  `function`) follows it on the same line. That sequence is a syntax error in
  Julia 1.12, so no program that parses today changes meaning.
- `mut = 1`, `ref(x)`, `owned.field`, `[mut x]` (hcat) and `@m mut x` mean what they meant before.
- `test/compat.jl` parses every `.jl` file in Base and the stdlib with the
  original and the patched parser and finds no differences.
- `examples/keywords/` runs each example with the keywords, then strips them
  and runs the result on plain Julia. The stripped code runs without errors and
  returns the same values.
- Checking is opt-in per method. Unannotated code is not checked. The parser
  hook is global, though: the first parse after loading costs a few seconds
  (see Engineering).
- Callees need no annotations. The checker reads their typed IR, so Base and
  existing packages work unchanged.

## How it works

1. **Parser** (`src/syntax.jl`). Two JuliaSyntax functions gain a prefix check:
   `parse_eq_star` for argument lists and `parse_eq` for statements. The package
   overwrites those two methods and installs the patched parser globally with
   `Core._setparser!`. The first parse after loading compiles them, which takes
   a few seconds; later parses run at normal speed.
2. **Desugaring.** The annotations turn into plain Julia plus a guard call at the
   top of the method. In Julia itself this would belong in lowering, with the
   annotations stored on `Method`.
3. **Checker** (`src/checker.jl`). A points-to analysis over type-inferred IR:
   - every value gets a set of roots, meaning the arguments, allocations or local
     variables whose memory it may point into;
   - memory only changes through `setfield!`, `memoryrefset!`, pointer writes and
     `ccall`, so every mutation ends at one of those;
   - each callee gets a summary per `MethodInstance` (which arguments it mutates,
     returns, stores into each other or leaks), and recursive calls are iterated
     to a fixpoint;
   - local borrows use liveness analysis, and moves use a forward "maybe moved" analysis.
4. **When it runs.** Argument types are only known once a specialization is
   compiled, so the guard triggers the check on the first call of each
   specialization, before the body executes. The analysis itself is static: it
   reads IR and never runs user code. `check(f, argtypes)` runs it without
   calling `f`, for tests and CI.

The guard costs about 9 ns per call and allocates nothing after the first check
(`examples/overhead.jl`). If the check ran inside inference, the guard would
not be needed.

## Accuracy on everyday code

These cases live in `test/realistic.jl` and are part of the test suite.

With `ref`, the checker accepts `println`, string interpolation,
`sum`/`maximum`/`extrema`, `sort`, `map` with closures, `filter`, `findfirst`,
`in`, `view`, `dot`, `norm`, `A * x` (BLAS), `Dict` lookups, mutating a `copy`,
broadcasting and `enumerate`.

With `mut`, it accepts `sort!`, `fill!`, `.+=`, `mul!`, `setproperty!`, nested
`w.v[1] = 0`, `Dict` insertion, `push!` and recursive mutation.

Under `ref`, it rejects field assignment, nested element assignment, `resize!`,
`delete!`, and mutation hidden in mutually recursive helpers.

## Limitations

Several behaviours are deliberate design decisions rather than limitations:
passing the same array as `mut` and `ref` is allowed for plain variables, the
`!` rule applies to IO-style functions too, and `ref` is deep. `DESIGN.md`
lists the decisions, their consequences and the open concerns, each with test
cases.

The checker errs toward rejecting valid code. It can still miss violations in
the cases listed under "Known gaps".

Known gaps:
- A print or show call that cannot be resolved statically is trusted to only
  read its non-IO arguments (a `@test_broken` case documents this).
- A small table says which `ccall`s (`memmove`, a few BLAS routines) write
  through which pointers. Unknown C functions are assumed to write through every
  pointer argument.
- Pointer-to-integer laundering is tracked along direct SSA chains. An integer
  hidden in a tuple or another container is not tracked (a `@test_broken` case
  documents this).
- Moves through containers and returns are approximated as borrows, not as
  moves. Direct slot moves and escapes into global state are tracked.

Imprecision (valid code that gets rejected):
- Containers are modelled by type, not by field. Writing into a container only
  blames stored values whose type could contain the written object, which is
  coarse for containers of `Any`.
- A tuple aliases all of its elements.
- Splatting (`_apply_iterate`), `invoke` and `llvmcall` are opaque, so a `ref`
  argument that reaches them is rejected.
- A reference that reaches a call the compiler cannot resolve is rejected.
  Type-unstable code has to be fixed or kept out of annotated methods.

Not supported yet:
- annotations on varargs, keyword arguments, anonymous functions and unnamed callable objects;
- the keywords inside macro arguments (`@time owned a = ...`) and array literals;
- `owned` and `guarded` outside function bodies;
- reborrows such as `mut r2 = r`, which are only approximated.

Engineering:
- It supports Julia 1.12 and 1.13, because it depends on compiler and parser
  internals. Other versions are untested.
- The first parse after `using BorrowCheck` takes a few seconds while the
  runtime-defined parser methods compile.
- The summary cache is dropped at the next check after the world age changes.
- The guard table is published atomically and the analysis is serialized by a
  lock.
- Long sessions grow the type and signature caches; there is no reset yet.
- Drop points are reported, not used for code generation.

## Possible path into Julia

1. Discuss the syntax and rules on Discourse.
2. Propose the two-function parser change to JuliaSyntax, enabled by version.
3. Store the annotations on `Method` during lowering, and run the checker as an
   optional inference pass. One option is a per-argument "memory is written"
   bit next to the existing effects. That removes the runtime guard.
4. Later, add read-only pointer types to `ccall` signatures, and use `owned`
   drop points in code generation.

## Running

```
julia --project=. -e 'using Pkg; Pkg.test()'   # the test suite (two documented gaps are marked broken)
julia --project=. test/compat.jl               # parser compatibility over Base + stdlib
julia --project=. examples/demo.jl             # the examples above
cd examples/keywords && julia --project=../.. run.jl   # pass/fail examples, then the same code with keywords removed
```

The test suite and the parser compatibility check run on Julia 1.12 and 1.13 in
CI. `check(f, argtypes)` checks one method's contract. It does not enforce the
annotations of the methods it calls; their own guards do that when they run. A
method with no annotations and no local declarations has nothing to check, so
`check` returns `true` for it.

The syntax works in code parsed after `using BorrowCheck` runs: the REPL,
`include`d files and `include_string`. The file containing `using BorrowCheck`
has already been parsed by then, so it cannot use the syntax itself.

## License

MIT, see [`LICENSE`](LICENSE).
