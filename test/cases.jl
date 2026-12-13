# Parsed after `using BorrowCheck`, so the new syntax is available here.

# ---- argument permissions --------------------------------------------------
function scale!(mut out, ref x, k)
    out .= x .* k
    return out
end

function total(ref x)
    s = zero(eltype(x))
    for v in x
        s += v
    end
    s
end

function sneaky(ref x)          # mutates through a local alias
    y = x
    y[1] = 0.0
    nothing
end

function helper!(v)             # plain Julia, unannotated
    v[end] = -1.0
end
function indirect(ref x)        # mutates in a callee
    helper!(x)
    nothing
end

function lazy!(mut x::Vector{Float64})   # claims mut, never mutates for this declared type
    length(x)
end

function byvalue!(mut k::Float64, mut v)
    push!(v, k)
end

function unmarked(ref x, k)     # k must be annotated if it is a reference
    x[1] + k[1]
end

function deep(ref v::Vector{Vector{Int}})
    push!(v[1], 1)              # inner vector is part of v (deep immutability)
    nothing
end

function sort_copy(ref v)
    sort(v)                     # allocates, does not mutate v
end

function copy_into!(mut dst, ref src)
    copyto!(dst, src)
end

function stash!(mut box::Vector{Any}, ref x)
    push!(box, x)               # immutable x would become reachable from a mutable container
end

const SINK = Any[]
function leak(ref x)
    global_leak!(x)
end
global_leak!(x) = (SINK[1] = x; nothing)

function dyn(ref x)
    f = Base.inferencebarrier(helper!)
    f(x)
end

impure function log!(ref x)
    println(devnull, sum(x))
end

function sumtree(ref t::Vector{Any})
    s = 0
    for c in t
        s += c isa Int ? c : 0
    end
    s
end

function fact_sum(ref x::Vector{Int}, n::Int)
    n == 0 ? 0 : x[1] + fact_sum(x, n - 1)
end

function threaded_sum(ref x)
    sum(x)
end

# ---- guarded -------------------------------------------------------------
function g_ok()
    guarded g = [1, 2, 3]
    mut r = g
    r[1] = 10
    g[2]                       # fine: r is dead here
end

function g_use_while_mut()
    guarded g = [1, 2, 3]
    mut r = g
    a = g[2]                   # error: r used below
    r[1] = a
    nothing
end

function g_mutate_while_ref()
    guarded g = [1, 2, 3]
    ref r = g
    g[1] = 5                   # error: r used below
    r[1]
end

function g_through_ref()
    guarded g = [1, 2, 3]
    ref r = g
    r[1] = 5                   # error: cannot mutate through ref
    nothing
end

function g_two_mut()
    guarded g = [1, 2, 3]
    mut a = g
    mut b = g                  # error: a still used later
    b[1] = 1
    a[1] = 2
    nothing
end

function g_shared_ok()
    guarded g = [1, 2, 3]
    ref a = g
    ref b = g
    a[1] + b[2] + g[3]
end

# ---- owned ---------------------------------------------------------------
function o_move()
    owned a = zeros(3)
    b = a
    a[1] = 1.0                 # error: a was moved
    b
end

function o_ok()
    owned a = zeros(3)
    a[1] = 1.0
    s = sum(a)
    owned c = ones(2)
    return c
end

function o_move_while_borrowed()
    owned a = zeros(3)
    ref r = a
    b = a                      # error: r used below
    r[1] + b[1]
end

function o_value()
    owned n = 3
    n
end

function o_unused()
    owned a = zeros(3)
    nothing
end

const ESCAPE_SINK = Any[]
escape_helper!(x) = (ESCAPE_SINK[1] = x; nothing)

function o_escape_global()
    owned a = zeros(3)
    ESCAPE_SINK[1] = a
    a[1] = 1.0
    nothing
end

function g_escape_global()
    guarded g = [1, 2]
    ESCAPE_SINK[1] = g
    g[1] = 3
    nothing
end

function o_escape_call()
    owned a = zeros(3)
    escape_helper!(a)
    a[1] = 1.0
    nothing
end

function g_escape_call()
    guarded g = [1, 2]
    escape_helper!(g)
    g[1] = 3
    nothing
end
