# Adoption notes: what the TelemetryAnalysis showcase taught us

The showcase branch annotates 16 functions in a real package
([TelemetryAnalysis.jl](https://github.com/RianKoja/TelemetryAnalysis.jl/tree/showcase/borrowcheck)).
Its CI is green on Julia 1.12 and 1.13, but three problems showed up. This note
explains each one in plain terms, lists the options with examples, and gives a
recommendation.

A few words used below:

- **Precompilation:** Julia prepares ("precompiles") a package once and saves
  the result, so later loads are fast. The saved result is a cache.
- **Parser:** the part of Julia that turns source text into a syntax tree.
- **IR:** the compiler's internal, typed form of a function body. The checker
  reads IR instead of running code.
- **Summary:** what the checker learned about one function, for example "this
  argument is written to" or "the return value points into argument 2".

## Caveat 1: a package that depends on BorrowCheck cannot be precompiled

### What happens

While Julia prepares TelemetryAnalysis, it loads BorrowCheck. BorrowCheck's
startup code adds parsing rules inside Julia's own parser module
(`Base.JuliaSyntax`). Julia refuses to save changes made to an already loaded
module during precompilation, because those changes would not be in the saved
cache. Preparation fails with:

```
Evaluation into the closed module `JuliaSyntax` breaks incremental compilation
because the side effects will not be permanent.
```

The workaround is to load TelemetryAnalysis from source:

```
julia --project=. --compiled-modules=existing test/runtests.jl
```

This works, and the showcase CI uses it, but normal `using TelemetryAnalysis`
fails.

### Options

**A. Upstream support in JuliaSyntax (best long term).**

JuliaSyntax or Julia provides a supported way to add contextual keywords, or
stores the keyword list where BorrowCheck can register it without patching a
method.

```julia
# Imaginary API
JuliaSyntax.register_contextual_keyword!(:mut, :argument)
```

- Pros: no workaround, works in precompiled packages, no private internals.
- Cons: needs maintainer agreement and a Julia release. We cannot do it alone.
- Effort: high, outside our control.

**B. Rewrite the parser hook to transform source text instead of changing
JuliaSyntax.**

The hook already receives the source text. Rewrite the new syntax into ordinary
Julia, parse it, then convert the ordinary form into the annotation nodes the
checker already understands.

```
source:      function f(mut x, ref y)
rewritten:   function f(__bc_arg__(mut, x), __bc_arg__(ref, y))

source:      mut r = g
rewritten:   r = __bc_mut__(g)
```

- Pros: no change to JuliaSyntax, so precompilation is safe.
- Cons: the rewrite must respect strings, comments, raw strings, and character
  literals; error positions must stay correct; space-sensitive contexts such as
  `[mut x]` and macro arguments are harder to recognize in text than in the
  parser.
- Effort: medium to high, with real correctness risk.

**C. Keep the parser change, but load annotated files at runtime.**

Skip the annotated includes while preparing the package and include them in
`__init__` after BorrowCheck loads.

```julia
function __init__()
    generating = ccall(:jl_generating_output, Cint, ()) == 1
    generating || include("annotated_extra.jl")
end
```

- Pros: no upstream change; the rest of the package still precompiles.
- Cons: annotated code is not prepared, startup is slower, and splitting code
  into runtime includes is a structural change. Errors appear at load time.
- Effort: medium.

**D. Accept the limitation and document the workaround (current).**

```
julia --project=. --compiled-modules=existing test/runtests.jl
```

- Pros: works today, no code risk.
- Cons: slow startup, special CI steps, not usable by normal users.
- Effort: low.

**E. Keep annotations out of the package and check only in a separate CI job.**

The package stays unchanged and precompiles normally. A `borrowcheck/` script
loads BorrowCheck, then re-includes annotated copies (or text-transformed
source) and calls `check`.

```julia
using TelemetryAnalysis, BorrowCheck
include("borrowcheck/annotated_misc.jl")   # redefines a few methods with annotations
@test check(byte_array_to_hex, (Vector{UInt8},))
```

- Pros: CI stays green, users are unaffected, still uses real package code.
- Cons: the checked code is a copy or a re-include, so it can drift from the
  code users run. Duplication.
- Effort: medium.

### Recommendation

Short term: **D plus E**. Keep the showcase branch as it is, and add a
CI-only check that does not make the package depend on BorrowCheck at load time.

Medium term: **B** if we want packages to adopt BorrowCheck without a special
command.

Long term: **A**, the upstream parser support.

**C** is not worth the structural cost for a library.

## Caveat 2: false positives from how containers are modeled

### What happens

The checker follows "this value may point into that memory" edges. A local
vector `nodes` is filled with execution nodes. Each node holds a descriptor
that came from `database`. So the checker concludes that `nodes` may point into
`database`. When the code calls `sizehint!(nodes, n)`, which only reserves room
in the vector, the checker blames `database` too:

```
`ref database` is mutated: line 55: `sizehint!` -> `#sizehint!#81` -> `setfield!`
```

Annotating `_build_execution_plan(ref database)` is therefore rejected, even
though the function never writes to the database. `_push_execution_node!` has
the same problem with `mut nodes` versus `ref variable_desc`.

### Options

**A. Track fields and elements separately (field-sensitive analysis).**

Know that `nodes[1]` points into the database but the vector's own storage does
not.

```
nodes             -> the vector object
nodes[1]          -> an execution node
nodes[1].desc     -> the database
sizehint!(nodes)  -> changes only the vector object
```

- Pros: most precise; fixes a whole class of false positives.
- Cons: much more analysis work and memory. The current model is deliberately
  simple. Check times would grow.
- Effort: high.

**B. Separate "changing the container" from "changing what is inside it".**

Classify operations. Some only change the container's bookkeeping or order.
Others change the stored objects.

```
sizehint!(nodes, n)  -> mutates nodes only
push!(nodes, node)   -> mutates nodes only (stores a reference)
sort!(nodes)         -> mutates nodes only (order)
nodes[1].n += 1      -> mutates the object inside nodes
```

- Pros: small, targeted, directly fixes the observed cases, keeps the simple
  model.
- Cons: needs a correct list of structural operations. User-defined wrappers
  need summaries that preserve the distinction. The summary format currently
  says "mutates argument k" but not "mutates its contents".
- Effort: medium.

**C. Add an explicit "does not alias" declaration.**

Let the developer state that a local is independent, for example a new
`fresh` keyword.

```julia
function _build_execution_plan(ref database, ...)
    fresh nodes = AbstractExecutionNode[]   # cannot alias database
    ...
end
```

- Pros: gives the developer control, no analyzer rewrite.
- Cons: a fresh allocation already has a fresh root; the problem comes from
  elements stored later, so `fresh` alone may not help. A new keyword adds
  syntax and rules that must be explained and can be misused.
- Effort: medium.

**D. Refine the type filter.**

When writing an object of type `T` into a container, only follow stored values
whose type can contain `T`. For `sizehint!` there is no written object, so
nothing should be followed.

```
sizehint!(::Vector{AbstractExecutionNode}, ::Int) -> no object is written
```

- Pros: same effect as B for this case, reuses the existing `reaches` logic.
- Cons: types alone cannot tell whether a call changes the container's contents
  or only its structure. Still needs the classification from B.
- Effort: medium (overlaps B).

**E. Reshape the code so the aliasing disappears.**

Use a separate variable or compute the capacity before nodes are stored.

```julia
nodes = AbstractExecutionNode[]
sizehint!(nodes, expected)       # before any node is stored
...
push!(nodes, node)
```

- Pros: no checker change, small edit.
- Cons: the analysis is flow-insensitive for local variables, so a later
  `push!` can still taint the earlier `sizehint!`. It works around the analyzer,
  makes the code less natural, and does not help the next function.
- Effort: low per case.

**F. Document it as a known limitation (current).**

- Pros: honest, no risk.
- Cons: weaker showcase, users hit it immediately.
- Effort: low.

### Recommendation

Near term: **B**, with **D** as the type-level part of it. It fixes the real
cases with a contained change.

Long term: **A**, if the checker becomes part of Julia and precision matters.

**C** adds syntax without clearly solving the problem. **E** is a local
workaround. **F** is the fallback if the analysis work is out of scope.

## Caveat 3: the first check is slow

### What happens

An annotated method is checked on its first call with each concrete set of
argument types. The checker reads the method's IR and the summaries of every
function it calls. A first check took about 2 to 4.5 seconds in this work;
later calls cost about 10 nanoseconds. In the TelemetryAnalysis test that
starts a subprocess, several first checks together exceeded the old 20 second
timeout, so it was raised to 120 seconds.

### Options

**A. Add modes: off, warn, error, and CI-only.**

```
JULIA_BORROW_CHECK=off  julia --project=. test/runtests.jl
JULIA_BORROW_CHECK=warn julia --project=.
```

```julia
# test/borrowcheck.jl: explicit checks in CI
@test check(byte_array_to_hex, (Vector{UInt8},))
```

- Pros: removes latency from normal runs, keeps the static check in CI, matches
  the mode table in DESIGN.md.
- Cons: mode plumbing is not implemented. In warn mode the method runs before
  the check finishes, so a violation is reported late. Off mode can miss new
  specializations.
- Effort: medium.

**B. Check asynchronously.**

```julia
@async begin
    errs = check_in_background(sig)
    isempty(errs) || @warn "BorrowCheck" errs
end
return nothing
```

- Pros: no blocking.
- Cons: the violating method already ran. Error reporting and thread safety are
  harder. Tests become nondeterministic.
- Effort: medium to high.

**C. Persist summaries to disk.**

```
~/.julia/borrowcheck/<method-hash>-<world>.jls
```

- Pros: warm starts across sessions.
- Cons: invalidation is hard. A changed method or a new Julia version must
  invalidate the file, or the result is wrong. File format maintenance.
- Effort: high.

**D. Make the analysis cheaper.**

Skip trusted standard-library functions, use a time budget, or analyze only
shallow callees.

```julia
# already done for print/show:
const TRUSTED_IO = (print, println, show, ...)
```

- Pros: helps every check.
- Cons: each shortcut is a soundness trade-off and needs measurement.
- Effort: medium.

**E. Check at build time with `juliac --trim`.**

```
julia juliac.jl --output-exe app --experimental --trim=safe app.jl
# a borrow violation fails the build
```

- Pros: best fit for production. The build knows every specialization, there is
  no runtime guard, and dynamic dispatch is already refused.
- Cons: requires the `juliac` workflow; not every package can be trimmed;
  integration is not implemented.
- Effort: high.

**F. Raise timeouts and document the cost (current).**

```
timedwait(() -> process_exited(process), 120)
```

- Pros: zero risk.
- Cons: does not help users, tests get slower.

### Recommendation

Short term: **A**, with CI-only checking as the default for real projects.

Long term: **E**, build-time checking with `juliac --trim`.

**D** should continue as ongoing tuning. **B** is a convenience for interactive
work, not a safety feature. **C** is not worth the invalidation complexity yet.

## Summary

| Caveat | Best near term | Best long term | Not worth it now |
|---|---|---|---|
| Cannot precompile a dependent package | Document the workaround, check only in CI | Upstream JuliaSyntax support | Runtime includes (structural cost) |
| Container false positives | Separate structural from content mutation | Field-sensitive analysis | New aliasing keyword |
| First-check latency | Modes, CI-only checking | `juliac --trim` build mode | Persistent summary cache |

## Suggested follow-up issues

1. Ask JuliaSyntax for a supported contextual-keyword extension point, and
   describe the two-function change.
2. Distinguish structural container mutation from content mutation in the
   summary format.
3. Add check modes (`off`, `warn`, `error`, `ci`) and a `check_package` entry
   point.
4. Prototype build-time checking in `juliac-buildscript.jl`.
5. Keep the TelemetryAnalysis showcase green with the documented
   `--compiled-modules=existing` recipe.
