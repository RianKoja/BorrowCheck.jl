# Test cases for the design decisions and review concerns (see DESIGN.md).
# Each block is referenced by its number in DESIGN.md.

# --- D1. A signature describes the method, not its call sites -----------------
function scale_into!(mut out, ref x, k)
    out .= x .* k
end
same_array_plain() = (x = [1.0, 2.0]; scale_into!(x, x, 2.0))   # allowed: plain variables

function same_array_guarded()
    guarded g = [1.0, 2.0]
    scale_into!(g, g, 2.0)             # rejected: g borrowed as mut and ref in one call
end
function copy_guarded()
    guarded g = [1.0, 2.0]
    scale_into!(g, copy(g), 2.0)       # fine
end
function broadcast_guarded()
    guarded g = [1.0, 2.0]
    g .= g .* 2.0                      # consequence: also reads and writes g in one call
end

# --- D2. `!` naming rule -------------------------------------------------------
const MYWRITE_BAD = "function mywrite(mut io, ref s) write(io, s) end"
function mywrite!(mut io::IOBuffer, ref s::Vector{UInt8})
    write(io, s)                       # Base's `write` is unannotated, so this is fine
end
mywrite(io, s) = write(io, s)          # legacy code: no annotations, no rule

# --- D3. `mut`: mutated on some path for at least one argument type ---------------
function nop!(mut v)
    v
end
function reset!(mut x)
    x isa Vector ? empty!(x) : x       # mutates Vectors, leaves other types alone
end
function count_typed!(mut v::Vector{Int})
    length(v)                          # no Vector{Int} is ever mutated here
end
function count_untyped!(mut v)
    length(v)                          # some type could define a mutating `length`
end

# --- C4. Checks run per specialization, when a new type shows up -----------------
function summarize(ref x)
    s = 0
    for i in eachindex(x)
        s += x[i]
    end
    s
end
mutable struct CountingVector <: AbstractVector{Int}
    data::Vector{Int}
    hits::Int
end
Base.size(v::CountingVector) = size(v.data)
Base.getindex(v::CountingVector, i::Int) = (v.hits += 1; v.data[i])

function process(ref x, fail::Bool)
    fail ? zero_out(x) : sum(x)        # the rare branch is still analysed
end
zero_out(v) = (fill!(v, 0.0); 0.0)

helper_sum(v) = sum(v)
use_helper(ref x) = helper_sum(x)

# --- C5. Dynamic dispatch --------------------------------------------------------
function untyped_ok(ref x)
    sum(x) + length(x)                 # untyped arguments are fine
end
function through_any(ref x)
    box = Any[x]
    length(box[1])                     # harmless, but the call cannot be resolved
end
function dynamic_elsewhere(ref x)
    y = Any[1.0][1]
    sum(x) + y                         # dynamic call not involving x: fine
end

# --- C6. Trust gaps --------------------------------------------------------------
mutable struct Tracker
    shown::Int
end
Base.show(io::IO, t::Tracker) = (t.shown += 1; print(io, "Tracker"))
function show_tracker(ref t::Tracker)
    println(devnull, t)                # resolvable: the mutating show method is analysed
end
function show_tracker_stdout(ref t::Tracker)
    print(stdout, "")
    show(IOContext(devnull), t)
end
function show_through_any(ref t::Tracker)
    v = Any[t]
    println(devnull, v[1])             # unresolvable show: falls back to the trust list
end
function launder(ref x::Vector{Float64})
    p = UInt(pointer(x))
    unsafe_store!(Ptr{Float64}(p), 0.0)
    nothing
end
function launder_tuple(ref x::Vector{Float64})
    p = UInt(pointer(x))
    t = (p,)
    q = t[1]
    unsafe_store!(Ptr{Float64}(q), 0.0)
    nothing
end

# --- C7. Different contracts in methods of one generic function ------------------
function transfer!(mut a::Vector{Int}, ref b::Vector{Int})
    append!(a, b)
end
function transfer!(ref a::Dict{Int,Int}, mut b::Dict{Int,Int})
    merge!(b, a)                       # same name, the roles are swapped
end
function move_all!(mut dst, ref src)
    transfer!(dst, src)
end

# --- C8. Interior mutability (caches, locks) ---------------------------------------
struct Model
    w::Vector{Float64}
    cache::Dict{Int,Float64}
end
function predict(ref m::Model, i::Int)
    get!(() -> 2 * m.w[i], m.cache, i) # logically a read, physically a write
end
function predict!(mut m::Model, i::Int)
    get!(() -> 2 * m.w[i], m.cache, i)
end
mutable struct SafeCounter
    n::Int
    lk::ReentrantLock
end
function incr!(mut c::SafeCounter)
    lock(c.lk)
    try
        c.n += 1
    finally
        unlock(c.lk)
    end
end
function share_counter()
    guarded c = SafeCounter(0, ReentrantLock())
    mut a = c
    mut b = c                          # two users of a thread-safe object
    incr!(a)
    incr!(b)
    incr!(a)
    c.n
end
