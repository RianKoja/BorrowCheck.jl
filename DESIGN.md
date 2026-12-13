# Design decisions and open concerns

The guiding principle: **if a check bothers you, you asked for it.** Checks
apply only where the developer wrote a keyword. Code without keywords behaves
exactly as it does today.

Every item below has test cases in `test/concerns.jl` (testset "design
decisions and concerns"), except the naming and vehicle decisions (C9, C10),
which are process choices rather than behaviours. The decisions also appear in
`examples/keywords/07_design_decisions.jl`.

The concern numbers start at C4 because C1 to C3 were resolved and their text
was removed; the numbers are kept for continuity with earlier discussions.

## Decisions

### D1. A signature describes the method, not its call sites

`scale!(mut out, ref x, k)` promises that the method writes through `out` and
never writes through `x`. If a caller passes the same array as both
arguments, `x` changes, but the method kept its promise. The call is allowed.

```julia
x = [1.0, 2.0]
scale!(x, x, 2.0)            # allowed
```

A variable declared `guarded` or `owned` asks for usage rules, so passing it
as a mutable and another argument in the same call is rejected. An explicit
`copy` resolves it:

```julia
guarded g = [1.0, 2.0]
scale!(g, g, 2.0)            # rejected: g is passed in more than one argument and one is mutated
scale!(g, copy(g), 2.0)      # fine
```

Consequences:
- `ref x` does not mean "x cannot change during the call". Another argument or
  another task may change it. The compiler cannot use `ref` to optimize.
- For a `guarded` variable, `g .= g .* 2` is rejected too, since broadcasting
  reads and writes `g` in one call. Use a plain variable or `copy`.

### D2. The `!` naming rule

In an annotated method, a `mut` argument requires a `!` name, and a `!` name
requires a `mut` argument unless the function is `impure`. There are three ways
out: leave the arguments unannotated, declare the function `impure`, or mark
the mutated argument `mut` and name the function accordingly.

```julia
function mywrite(mut io, ref s) write(io, s) end     # rejected: needs mywrite!
function mywrite!(mut io, ref s) write(io, s) end    # fine
mywrite(io, s) = write(io, s)                        # fine: no annotations
```

Consequence: Base functions that mutate an argument without a `!` in their
name (`write`, `print`, `read`, `close`, `rand(rng, ...)`, `lock`) cannot
receive annotations unless they are renamed. Annotated code can still call
them, because the checker infers what they do.

### D3. `mut` means "mutated on some path, for at least one valid argument type"

The checker first looks at the specialization being called. If that
specialization does not mutate the argument, it analyses the method for its
declared argument types. The method is rejected only when no path mutates the
argument for any type the declaration allows.

```julia
nop!(mut v) = v                             # rejected
nop!(v) = v                                 # fine: legacy code
function reset!(mut x)                      # fine, even when called with a Dict
    x isa Vector ? empty!(x) : x
end
count!(mut v::Vector{Int}) = length(v)      # rejected: no Vector{Int} is mutated
count!(mut v) = length(v)                   # accepted: some type could define a mutating length
```

Consequences:
- Julia's type system is open, so a call the checker cannot resolve for the
  declared types counts as a possible mutation. The rule mainly catches methods
  where the argument reaches nothing that could write to it, or where the
  declared type rules mutation out.
- `mut k::Float64` is rejected, because the declared type is a value. Passing a
  value to an untyped `mut` argument is accepted.

### D4. Static only

The checker never runs user code itself. It does run inference, which runs
generated-function generators, exactly as the compiler does. If a reference
reaches a call the compiler cannot resolve, the method is rejected, because the
checker cannot tell what that call does (see C5).

### D5. `ref` is deep, and interior mutability needs `mut`

Anything reachable from a `ref` argument is read-only, including caches and
locks stored inside it. A method that fills a cache inside its argument has to
declare that argument `mut` (see C8).

## Concerns, re-evaluated

### C4. When errors appear

The analysis is static, but Julia only knows argument types when a
specialization is compiled, so the check runs on the first call with each new
combination of argument types.

What this means in practice (all in `test/concerns.jl`):
- **Branches do not matter.** `process(ref x, fail::Bool)` is rejected on
  `process(x, false)`, although the mutating branch never runs. The whole method
  is analysed, not the executed path. Rarely taken branches are not a problem.
- **New types matter.** `summarize(ref x)` passes for `Vector{Int}`, but a
  `CountingVector` whose `getindex` updates a hit counter makes it fail. The
  error only appears when that type is first used, which could be in
  production.
- **Redefinitions are followed.** If a helper is redefined to mutate its
  argument, the next call re-checks and fails.
- **Latency.** A first check took between 0.35 s and about 5 s on the development
  machine, depending on how much Base code it analysed.

Mitigations: run `check` in CI for the argument types you care about, and use
the closed-world check under `juliac` (below).

### C5. Why type-unstable code is rejected

Untyped arguments are fine: `untyped_ok(ref x)` works for vectors, tuples and
ranges, because each call is analysed with concrete types. The problem is
values whose type the compiler cannot infer *inside* the method, such as
elements of a `Vector{Any}`, fields typed `Any`, non-constant globals or parsed
JSON:

```julia
function through_any(ref x)
    box = Any[x]
    length(box[1])       # rejected: which `length` runs is only known at runtime
end
```

The checker cannot know whether that `length` method writes to `x`. A dynamic
call that does not receive the reference is fine (`dynamic_elsewhere`).

Options: keep rejecting (current); check the callee when the dynamic call
happens (a runtime check); or rely on `juliac --trim`, which already refuses
unresolvable calls.

### C6. Can a passing check be trusted?

These gaps are fixed and have tests:
- A `show` method that mutates its argument is found whenever the call can be
  resolved; the checker analyses it instead of trusting it.
- Pointers converted to integers and back are tracked along direct SSA chains.
  If such an integer is passed to another function, the method is rejected. An
  integer hidden in a tuple or another container is not tracked (a `@test_broken`
  case documents this).

These gaps remain:
- **Unresolvable print/show calls are trusted** to only read their arguments.
  `show_through_any` in `test/concerns.jl` is marked `@test_broken`.
- **`ccall` table.** A table says which C functions write through which
  pointers. Unknown C functions are assumed to write through every pointer
  argument, so errors there can only come from a wrong table entry.
- **Unanalysed implementation details.** Compiler intrinsics and builtins are
  modelled by hand in `builtin_roots!`.

How to make it trustworthy:
1. Remove the print/show trust list and reject those calls (more false
   positives), or keep it as an explicit, visible opt-in.
2. Add read-only pointer types to `ccall` signatures so C calls describe
   themselves.
3. **Differential testing.** In a debug mode, hash every `ref` argument deeply
   before and after each call. A change that the checker did not predict is a
   checker bug (or aliasing per D1). Run this over package test suites.
4. Write the analysis rules down as a small formal model, and test each builtin
   rule separately.

### C7. Different contracts in methods of one generic function

Both methods are accepted, although the roles are swapped:

```julia
transfer!(mut a::Vector{Int}, ref b::Vector{Int}) = append!(a, b)
transfer!(ref a::Dict{Int,Int}, mut b::Dict{Int,Int}) = merge!(b, a)
```

A generic caller `move_all!(mut dst, ref src) = transfer!(dst, src)` passes for
vectors and is rejected for dictionaries. The checker stays correct because it
analyses the method that actually runs. The cost is documentation: "does
`transfer!` mutate its second argument?" has no single answer. A possible
addition is a lint that warns when methods of one function disagree on
argument roles.

### C8. Interior mutability

This concern is about API shape, not correctness. A type that is logically
read-only but updates internal state has to be passed as `mut`:

```julia
predict(ref m::Model, i)      # rejected: get! fills m.cache
predict!(mut m::Model, i)     # accepted, but a "read" now needs a ! name
```

A thread-safe object is built to be shared, yet `guarded` allows only one
mutable borrow at a time:

```julia
guarded c = SafeCounter(0, ReentrantLock())
mut a = c
mut b = c                     # rejected, although incr! takes the lock
```

A possible addition is an opt-in trait for types that manage their own
mutation (similar to C++ `mutable` fields or Rust's `Mutex`), whose writes do
not count against `ref`.

### C9. The name `ref`

`ref` can be confused with `Ref`. Alternatives:

| Keyword | For | Against |
|---|---|---|
| `ref` | short, pairs with `mut` | looks like `Ref` |
| `constref` | clear intent, no collision | long; in Julia `const` means a constant *binding* |
| `readonly` | plain English, no collision | long |
| `read` | short | collides in reading with the `read` function |

Renaming is a one-line change in `src/syntax.jl` plus the tests.

### C10. Demo package or Julia fork

Keep the package as the main vehicle. Anyone can try it on a released Julia
without building anything, and it collects feedback fastest.

Once the rules settle, open draft pull requests against Julia (the parser
change in JuliaSyntax, the annotations in lowering). A pull request is also a
fork, but CI builds binaries for it, and people can install a pull-request
build through juliaup without compiling Julia. A separate long-lived fork adds
build and distribution work without reaching more people.

## Static compilation with `juliac`

Julia 1.12 ships an experimental compiler driver, `share/julia/juliac/juliac.jl`:

```
julia juliac.jl --output-exe app --experimental --trim=safe app.jl
julia juliac.jl --output-lib libapp --experimental --trim=safe app.jl
```

It produces an executable or a shared library ahead of time. With `--trim`,
only code that is statically reachable from the entry points is kept, and the
build fails if it finds a call it cannot resolve. The result still links the
Julia runtime and its garbage collector.

That makes it a good fit for this checker:
- **Closed world.** Every specialization that can run is known at build time,
  so every annotated method can be checked with every argument type it will
  receive. C4 goes away.
- **No dynamic dispatch.** Trimmed code must already be statically resolvable,
  so C5 goes away.
- **No runtime cost.** The binary contains no guard.
- **A future for `owned`.** Drop points could free memory without the GC in
  exactly this setting.

### Possible modes

| Mode | Where | What happens |
|---|---|---|
| off | production Julia sessions | keywords parsed and ignored; no guard, no cost |
| warn | development, REPL | first call of each specialization checks and prints a warning |
| error | development, tests (current behaviour) | first call throws `BorrowError` |
| ci | test suites | `check`/`check_package` over the specializations the tests exercised |
| build | `juliac --trim` | every reachable specialization is checked; violations fail the build |

This mirrors `--check-bounds=yes|no|auto`: one flag, for example
`--borrow-check=off|warn|error`, with `juliac` builds always using the build
mode. Production code would never raise an error from the checker. Violations
are warnings during development, failures in CI and failures at build time.

A prototype of the build mode could hook into `juliac-buildscript.jl`, which
already runs a verification step when `--trim` is set, and run `check` over
every compiled method instance before code generation.
