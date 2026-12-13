# Static checker. Works on type-inferred IR of one concrete specialization.
#
# Model: every value has a set of "roots", the argument / allocation / local
# slot nodes whose memory it may point into (deep: anything reachable from it).
# Node 0 is external memory (globals, literals): storing into it is an escape.
# Storing a value into an object adds a `contains` edge. Mutating a value
# mutates the closure of its roots. Callees are summarised per MethodInstance
# on optimized IR, the checked method itself is analysed on unoptimized IR so
# local variable names and lines survive.

const CC = Base.Compiler

# ---------------------------------------------------------------------------
# Which types carry mutable memory ("passed by reference").

const REFTYPE = IdDict{Any,Bool}()

carries_ref(T) = get!(() -> _carries_ref(T, Base.IdSet{Any}()), REFTYPE, CC.widenconst(T))

function _carries_ref(T, seen)
    T isa Type || return true
    T === Union{} && return false
    T isa Union && return any(t -> _carries_ref(t, seen), Base.uniontypes(T))
    T <: Ptr && return true
    T <: Union{String, Symbol, Module, Type} && return false   # immutable by contract
    isconcretetype(T) || return true
    ismutabletype(T) && return true
    (isprimitivetype(T) || T in seen) && return false
    push!(seen, T)
    any(ft -> _carries_ref(ft, seen), fieldtypes(T))
end

# Can an object of type S contain (or be) an object of type T? Used so that
# writing into a `Memory{Any}` does not count as mutating a `Tracker` stored in it.
const REACH = Dict{Tuple{Any,Any},Bool}()

reaches(S, T) = get!(() -> _reaches(S, T, Base.IdSet{Any}()), REACH, (S, T))

function _reaches(S, T, seen)
    (S isa Type && T isa Type) || return true
    (S === Any || T === Any || typeintersect(S, T) !== Union{}) && return true
    S isa Union && return any(s -> _reaches(s, T, seen), Base.uniontypes(S))
    (isconcretetype(S) && !(S in seen)) || return !isconcretetype(S)
    push!(seen, S)
    S <: GenericMemory && _reaches(S.parameters[2], T, seen) && return true
    any(ft -> _reaches(ft, T, seen), fieldtypes(S))
end

# ---------------------------------------------------------------------------
# Summaries, cached per MethodInstance, solved to a fixpoint for recursion.

mutable struct Summary
    mutates::Dict{Int,String}      # argument index => witness
    mutypes::Dict{Int,Any}         # argument index => type of the objects written inside it
    unknown::Dict{Int,String}      # argument reaches code we cannot see
    escapes::Dict{Int,String}      # argument stored into global state
    ret::BitSet                    # arguments (0 = external memory) the return value may point into
    retfresh::Bool                 # return value may be a new allocation
    stores::Set{Tuple{Int,Int}}    # (a, b): b becomes reachable from a
    retptr::Bool                   # return value is an integer made from a pointer
end
Summary() = Summary(Dict(), Dict(), Dict(), Dict(), BitSet(), false, Set(), false)

function merged(a::Summary, b::Summary)
    Summary(merge(a.mutates, b.mutates), mergewith((x, y) -> Union{x, y}, a.mutypes, b.mutypes),
            merge(a.unknown, b.unknown), merge(a.escapes, b.escapes),
            union(a.ret, b.ret), a.retfresh | b.retfresh, union(a.stores, b.stores), a.retptr | b.retptr)
end

samefacts(a::Summary, b::Summary) =
    keys(a.mutates) == keys(b.mutates) && a.mutypes == b.mutypes && keys(a.unknown) == keys(b.unknown) &&
    keys(a.escapes) == keys(b.escapes) && a.ret == b.ret && a.retfresh == b.retfresh &&
    a.stores == b.stores && a.retptr == b.retptr

mutable struct Entry
    s::Summary
    provisional::Bool
end

const CACHE = IdDict{Any,Entry}()
const VISITED = Base.IdSet{Any}()
const CHANGED = Ref(false)
const TOUCHED = Ref(false)
const CACHE_WORLD = Ref(typemax(UInt))

function summary(mi::Core.MethodInstance)
    e = get(CACHE, mi, nothing)
    if e !== nothing && (!e.provisional || mi in VISITED)
        e.provisional && (TOUCHED[] = true)
        return e.s
    end
    push!(VISITED, mi)
    prev = e === nothing ? Summary() : e.s
    CACHE[mi] = Entry(prev, true)
    saved, TOUCHED[] = TOUCHED[], false
    s = merged(prev, analyze_callee(mi))
    samefacts(s, prev) || (CHANGED[] = true)
    CACHE[mi] = Entry(s, TOUCHED[])
    TOUCHED[] |= saved
    s
end

function analyze_callee(mi)
    m = mi.def
    opaque = Summary()
    m isa Method || return opaque
    res = try
        Base.code_typed_by_type(mi.specTypes; optimize=true, debuginfo=:source)
    catch
        []
    end
    k = findfirst(r -> r[1] isa Core.CodeInfo && r[1].parent isa Core.MethodInstance && r[1].parent.def === m, res)
    if k === nothing
        for a in 1:Int(m.nargs)
            opaque.unknown[a] = "no inferred code for `$(m.name)`"
        end
        return opaque
    end
    ci = res[k][1]
    to_summary(analyze(ci, ci.parent, argtypes_of(ci, mi), false))
end

function argtypes_of(ci, mi)
    n = Int(ci.nargs)
    ci.slottypes isa Vector && length(ci.slottypes) >= n && return Any[CC.widenconst(t) for t in ci.slottypes[1:n]]
    ps = Base.unwrap_unionall(mi.specTypes).parameters
    isva = mi.def.isva
    Any[isva && k == n ? Tuple{ps[k:end]...} : k <= length(ps) ? ps[k] : Any for k in 1:n]
end

# ---------------------------------------------------------------------------
# Frame analysis

mutable struct Frame
    ci::Core.CodeInfo
    def::Any
    top::Bool
    nargs::Int
    argtypes::Vector{Any}
    vroots::Vector{BitSet}
    sroots::Vector{BitSet}
    contains::Dict{Int,BitSet}
    retroots::BitSet
    changed::Bool
    recording::Bool
    muts::Vector{Tuple{Int,BitSet,String,Any}}   # stmt, roots, witness, type of the written object
    unknowns::Vector{Tuple{Int,BitSet,String}}
    escapes::Vector{Tuple{Int,BitSet,String}}
    calls::Vector{Tuple{Int,Symbol,Vector{BitSet},BitSet}}   # stmt, callee, argument roots, mutated positions
    ptrint::BitSet                                            # SSA values that are integers made from pointers
    ptrslots::BitSet                                          # local slots holding such integers
    retptr::Bool
end

slotnode(fr, s) = fr.nargs + length(fr.ci.code) + s

function analyze(ci, def, argtypes, top)
    n = length(ci.code)
    fr = Frame(ci, def, top, Int(ci.nargs), argtypes, [BitSet() for _ in 1:n],
               [BitSet() for _ in 1:length(ci.slotnames)], Dict(), BitSet(), true, false, [], [], [], [], BitSet(), BitSet(), false)
    while fr.changed
        fr.changed = false
        for i in 1:n
            step!(fr, i)
        end
    end
    fr.recording = true
    for i in 1:n
        step!(fr, i)
    end
    fr
end

function nodetype(fr, x)
    n = length(fr.ci.code)
    x == 0 && return Any
    x <= fr.nargs && return fr.argtypes[x]
    x <= fr.nargs + n && return CC.widenconst(fr.ci.ssavaluetypes[x-fr.nargs])
    CC.widenconst(fr.ci.slottypes[x-fr.nargs-n])
end

# Nodes reachable from R through stored values; with `T`, only stored values that
# can contain an object of type T (the one being written) are followed.
function closure(fr, R, T = Any)
    out = copy(R)
    work = collect(R)
    while !isempty(work)
        c = get(fr.contains, pop!(work), nothing)
        c === nothing && continue
        for x in c
            x in out || !reaches(nodetype(fr, x), T) || (push!(out, x); push!(work, x))
        end
    end
    out
end

function to_summary(fr)
    S = Summary()
    isarg(x) = 1 <= x <= fr.nargs
    for (_, R, w, T) in fr.muts, x in closure(fr, R, T)
        isarg(x) || continue
        haskey(S.mutates, x) || (S.mutates[x] = w)
        S.mutypes[x] = Union{get(S.mutypes, x, Union{}), T}
    end
    for (evs, d) in ((fr.unknowns, S.unknown), (fr.escapes, S.escapes))
        for (_, R, w) in evs, x in closure(fr, R)
            isarg(x) && !haskey(d, x) && (d[x] = w)
        end
    end
    for x in closure(fr, fr.retroots)
        x <= fr.nargs ? push!(S.ret, x) : (S.retfresh = true)
    end
    S.retptr = fr.retptr
    for a in 1:fr.nargs, b in closure(fr, BitSet(a))
        isarg(b) && b != a && push!(S.stores, (a, b))
    end
    S
end

function valtype(fr, v)
    v isa Core.Argument && return fr.argtypes[v.n]
    v isa Core.SlotNumber && return CC.widenconst(fr.ci.slottypes[v.id])
    v isa Core.SSAValue && return CC.widenconst(fr.ci.ssavaluetypes[v.id])
    v isa QuoteNode && return typeof(v.value)
    v isa GlobalRef && return isdefined(v.mod, v.name) && isconst(v.mod, v.name) ? typeof(getglobal(v.mod, v.name)) : Any
    typeof(v)
end

function roots(fr, v)
    r = if v isa Core.Argument
        BitSet(v.n)
    elseif v isa Core.SlotNumber
        v.id in fr.ptrslots && return fr.sroots[v.id]
        union(fr.sroots[v.id], BitSet(v.id <= fr.nargs ? v.id : slotnode(fr, v.id)))
    elseif v isa Core.SSAValue
        v.id in fr.ptrint && return fr.vroots[v.id]
        fr.vroots[v.id]
    else
        BitSet(0)
    end
    carries_ref(valtype(fr, v)) ? r : BitSet()
end

function constval(fr, v)
    if v isa GlobalRef
        return isdefined(v.mod, v.name) && isconst(v.mod, v.name) ? (true, getglobal(v.mod, v.name)) : (false, nothing)
    elseif v isa QuoteNode
        return (true, v.value)
    elseif v isa Core.SSAValue
        t = fr.ci.ssavaluetypes[v.id]
        t isa Core.Const && return (true, t.val)
    elseif !(v isa Core.Argument || v isa Core.SlotNumber || v isa Expr)
        return (true, v)
    end
    T = valtype(fr, v)
    Base.issingletontype(T) ? (true, T.instance) : (false, nothing)
end

fresh(fr, i) = carries_ref(fr.ci.ssavaluetypes[i]) ? BitSet(fr.nargs + i) : BitSet()
tracked(rs) = any(r -> any(!=(0), r), rs)

function grow!(fr, set, r)
    issubset(r, set) && return
    union!(set, r)
    fr.changed = true
end

function store!(fr, i, into, r)
    isempty(r) && return
    for a in into
        a == 0 ? escape!(fr, i, r, () -> "stored into external memory ($(where_(fr, i)))") :
                 grow!(fr, get!(BitSet, fr.contains, a), r)
    end
end

function where_(fr, i)
    st = Base.IRShow.buildLineInfoNode(fr.ci.debuginfo, fr.def, i)
    isempty(st) && return fr.top ? "" : "?"
    fr.top && return "line $(st[1].line)"
    l = st[end]
    m = l.method isa Core.MethodInstance ? l.method.def.name : l.method isa Method ? l.method.name : l.method
    "$m at $(basename(string(l.file))):$(l.line)"
end

function mut!(fr, i, R, w, T = Any)
    fr.recording && !isempty(R) && push!(fr.muts, (i, R, w isa Function ? w() : w, T))
end
for (name, field) in ((:unknown!, :unknowns), (:escape!, :escapes))
    @eval function $name(fr, i, R, w)
        fr.recording && !isempty(R) && push!(fr.$field, (i, R, w isa Function ? w() : w))
    end
end

function step!(fr, i)
    st = fr.ci.code[i]
    if st isa Expr && st.head === :(=)
        lhs, rhs = st.args
        r = rhs_roots(fr, i, rhs)
        if lhs isa Core.SlotNumber
            grow!(fr, fr.sroots[lhs.id], r)
            if (i in fr.ptrint || rhs isa Core.SSAValue && rhs.id in fr.ptrint) && !(lhs.id in fr.ptrslots)
                push!(fr.ptrslots, lhs.id)
                fr.changed = true
            end
        elseif lhs isa GlobalRef
            escape!(fr, i, roots(fr, rhs), () -> "assigned to global `$(lhs.name)` ($(where_(fr, i)))")
        end
        grow!(fr, fr.vroots[i], r)
    elseif st isa Core.ReturnNode
        isdefined(st, :val) && grow!(fr, fr.retroots, roots(fr, st.val))
        isdefined(st, :val) && st.val isa Core.SSAValue && st.val.id in fr.ptrint && (fr.retptr = true)
    else
        grow!(fr, fr.vroots[i], rhs_roots(fr, i, st))
        if st isa Core.SlotNumber && st.id in fr.ptrslots && !(i in fr.ptrint)
            push!(fr.ptrint, i)
            fr.changed = true
        end
    end
end

function rhs_roots(fr, i, x)
    x isa Expr && return expr_roots(fr, i, x)
    x isa Core.PiNode && return roots(fr, x.val)
    x isa Core.UpsilonNode && return isdefined(x, :val) ? roots(fr, x.val) : BitSet()
    if x isa Core.PhiNode || x isa Core.PhiCNode
        r = BitSet()
        for k in eachindex(x.values)
            isassigned(x.values, k) && union!(r, roots(fr, x.values[k]))
        end
        return r
    end
    roots(fr, x)
end

function expr_roots(fr, i, e)
    h = e.head
    if h === :new || h === :splatnew
        me = BitSet(fr.nargs + i)
        foreach(a -> store!(fr, i, me, roots(fr, a)), e.args[2:end])
        return me
    elseif h === :invoke
        mi = e.args[1]
        while !(mi isa Core.MethodInstance)
            mi = mi.def
        end
        return apply_call!(fr, i, mi, e.args[2:end])
    elseif h === :call
        return call_roots!(fr, i, e.args)
    elseif h === :foreigncall
        return foreign_roots!(fr, i, e)
    end
    reduce(union, (roots(fr, a) for a in e.args); init=BitSet())
end

# Calls whose callee is known: map the callee summary back onto our values.
function launders!(fr, i, cargs)
    for a in cargs
        a isa Core.SSAValue && a.id in fr.ptrint &&
            unknown!(fr, i, fr.vroots[a.id], () -> "an integer made from a pointer is passed on ($(where_(fr, i)))")
    end
end

function apply_call!(fr, i, mi, cargs)
    launders!(fr, i, cargs)
    rs = [roots(fr, a) for a in cargs]
    # callee cannot reach our memory; only its result matters
    !tracked(rs) && !carries_ref(fr.ci.ssavaluetypes[i]) && return BitSet()
    m = mi.def
    m isa Method || (unknown!(fr, i, union(rs...), () -> "opaque call ($(where_(fr, i)))"); return union(BitSet(0), rs...))
    S = summary(mi)
    n = Int(m.nargs)
    mapk(k) = m.isva && k == n ? union(BitSet(), rs[k:end]...) : k <= length(rs) ? rs[k] : BitSet()
    via(w) = () -> (fr.top ? "$(where_(fr, i)): `$(m.name)`" : "`$(m.name)`") * " → " * w
    for (k, w) in S.mutates; mut!(fr, i, mapk(k), via(w), S.mutypes[k]); end
    S.retptr && !(i in fr.ptrint) && (push!(fr.ptrint, i); fr.changed = true)
    for (k, w) in S.unknown; unknown!(fr, i, mapk(k), via(w)); end
    for (k, w) in S.escapes; escape!(fr, i, mapk(k), via(w)); end
    for (a, b) in S.stores; store!(fr, i, mapk(a), mapk(b)); end
    if fr.top && fr.recording
        pos(p) = m.isva && p >= n ? n : p
        push!(fr.calls, (i, m.name, rs, BitSet(p for p in eachindex(rs) if haskey(S.mutates, pos(p)) || haskey(S.unknown, pos(p)))))
    end
    r = S.retfresh ? copy(fresh(fr, i)) : BitSet()
    foreach(k -> union!(r, k == 0 ? BitSet(0) : mapk(k)), S.ret)
    r
end

function resolve(tt)
    ms = Base._methods_by_ftype(tt, -1, Base.get_world_counter())
    (ms isa Vector && length(ms) == 1 && ms[1].fully_covers) || return nothing
    CC.specialize_method(ms[1])
end

# Printing is trusted to only read its non-IO arguments, like Rust's std `unsafe`.
const TRUSTED_IO = (print, println, show, display, string, repr, write, Base.print_to_string, sprint)

function call_roots!(fr, i, args)
    ok, f = constval(fr, args[1])
    ok && f isa Core.Builtin && return builtin_roots!(fr, i, f, args)
    rs = [roots(fr, a) for a in args]
    !tracked(rs) && !carries_ref(fr.ci.ssavaluetypes[i]) && return BitSet()
    ft = ok ? Core.Typeof(f) : valtype(fr, args[1])
    mi = resolve(Tuple{ft, Any[valtype(fr, a) for a in args[2:end]]...})
    # Only calls that cannot be resolved statically fall back to the print/show trust list.
    if mi === nothing && ok && any(t -> t === f, TRUSTED_IO)
        for (a, r) in zip(args[2:end], rs[2:end])
            valtype(fr, a) <: IO && mut!(fr, i, r, () -> "`$f` writes to its IO argument ($(where_(fr, i)))", valtype(fr, a))
        end
        return fresh(fr, i)
    end
    if mi === nothing
        all_r = union(rs...)
        unknown!(fr, i, all_r, () -> "dynamic dispatch of `$(ok ? f : ft)` ($(where_(fr, i)))")
        return union(BitSet(0), all_r)
    end
    apply_call!(fr, i, mi, args)
end

const FIELD_WRITES = Set([:setfield!, :modifyfield!, :replacefield!, :swapfield!, :setfieldonce!,
    :memoryrefset!, :memoryrefswap!, :memoryrefmodify!, :memoryrefreplace!, :memoryrefsetonce!,
    :pointerset, :atomic_pointerset, :atomic_pointerswap, :atomic_pointermodify,
    :atomic_pointerreplace, :atomic_pointersetonce])
const GLOBAL_WRITES = Set([:setglobal!, :swapglobal!, :modifyglobal!, :replaceglobal!, :setglobalonce!])

function builtin_roots!(fr, i, f, args)
    nm = nameof(f)
    rs = [roots(fr, a) for a in args[2:end]]
    if nm in FIELD_WRITES
        isempty(rs) && return BitSet()
        obj = valtype(fr, args[2])
        mut!(fr, i, rs[1], () -> "`$nm` ($(where_(fr, i)))", obj <: Ptr ? Any : obj)
        foreach(r -> store!(fr, i, rs[1], r), rs[2:end])
        return union(rs...)
    elseif nm in GLOBAL_WRITES
        foreach(r -> escape!(fr, i, r, () -> "`$nm` ($(where_(fr, i)))"), rs[3:end])
        return BitSet()
    elseif nm === :_apply_iterate || nm === :invoke || nm === :llvmcall || nm === :_call_within
        # Splat/invoke/llvmcall are opaque; resolving splats is future work.
        all_r = union(BitSet(), rs...)
        unknown!(fr, i, all_r, () -> "`$nm` ($(where_(fr, i)))")
        return union(BitSet(0), all_r)
    elseif nm === :memorynew
        return fresh(fr, i)
    end
    # Integers made from pointers keep their roots inside this frame; if one
    # leaves through a call we lose track of it, so that call is treated as unknown.
    if (nm === :bitcast && any(a -> valtype(fr, a) <: Ptr, args[2:end]) ||
        any(a -> a isa Core.SSAValue && a.id in fr.ptrint, args[2:end])) &&
       CC.widenconst(fr.ci.ssavaluetypes[i]) <: Union{Unsigned, Signed} && !(i in fr.ptrint)
        push!(fr.ptrint, i)
        fr.changed = true
    end
    union(BitSet(), rs...)   # getfield, tuple, memoryrefnew, ...: result may point into inputs
end

# C functions: which pointer arguments they write through. Unknown ones write through all.
const C_WRITES = Dict{Symbol,Vector{Int}}(
    :memmove => [1], :memcpy => [1], :memset => [1], :memcmp => [], :strlen => [],
    :jl_object_id => [], :jl_genericmemory_owner => [], :jl_string_ptr => [], :memhash_seed => [],
    :jl_genericmemory_copyto => [1], :jl_array_ptr => [], :jl_value_ptr => [],
    :jl_alloc_string => [], :jl_string_to_genericmemory => [], :ijl_object_id => [],
    :jl_uv_puts => [1], :jl_uv_putb => [1], :ios_write => [1],
)
# Small BLAS table (type prefix and 64_ suffix stripped). A real design wants
# read-only pointer types in ccall signatures instead, e.g. `Ptr{const Float64}`.
const BLAS_WRITES = Dict{String,Vector{Int}}("dot" => [], "dotc" => [], "dotu" => [], "nrm2" => [],
    "asum" => [], "iamax" => [], "gemv" => [10], "gemm" => [12], "axpy" => [5], "scal" => [3])

function c_writes(sym, nargt)
    haskey(C_WRITES, sym) && return C_WRITES[sym]
    m = match(r"^(?:cblas_)?[sdcz](\w+?)(?:_?64)?_$", string(sym))
    m !== nothing && haskey(BLAS_WRITES, m[1]) && return BLAS_WRITES[m[1]]
    1:nargt
end

function foreign_roots!(fr, i, e)
    name = e.args[1]
    name isa QuoteNode && (name = name.value)
    name isa Expr && name.head === :tuple && (name = name.args[1])
    name isa Expr && name.head === :call && length(name.args) >= 2 && (name = name.args[2])
    name isa QuoteNode && (name = name.value)
    sym = name isa Symbol ? name : name isa Tuple ? name[1] : :unknown
    nargt = length(e.args[3])
    rs = [roots(fr, a) for a in e.args[6:5+nargt]]
    for (k, a) in enumerate(e.args[6:5+nargt])
        a isa Core.SSAValue && a.id in fr.ptrint && e.args[3][k] <: Ptr && mut!(fr, i, fr.vroots[a.id], () -> "ccall `$sym` ($(where_(fr, i)))")
    end
    all_r = union(BitSet(), rs...)
    tracked(rs) || return union(fresh(fr, i), all_r)
    writes = c_writes(sym, nargt)
    for k in writes
        mut!(fr, i, rs[k], () -> "ccall `$sym` ($(where_(fr, i)))")
    end
    union(fresh(fr, i), all_r)
end

# ---------------------------------------------------------------------------
# Entry points

mutable struct CheckedTable
    @atomic entries::Dict{Any,UInt}
end
const CHECKED = CheckedTable(Dict{Any,UInt}())
const LOCK = ReentrantLock()

# The checked-world table is read on every call of a checked method and written
# on first checks. Writers publish a fresh copy, so readers never see a Dict
# that is being mutated.
@inline function _enter(sig::Type, anns::Tuple, strict::Bool)
    get(@atomic(CHECKED.entries), sig, typemax(UInt)) == Base.get_world_counter() && return nothing
    Base.invokelatest(first_call, sig, anns, strict)
    nothing
end

function first_call(sig, anns, strict)
    lock(LOCK) do
        errs, _ = check_sig(sig, anns, strict)
        isempty(errs) || throw(BorrowError(format_errors(sig, errs)))
        old = @atomic CHECKED.entries
        new = copy(old)
        new[sig] = Base.get_world_counter()
        @atomic CHECKED.entries = new
    end
end

format_errors(sig, errs) = "in `$(sigstring(sig))`:\n" * join(("  - " * e for e in unique(errs)), "\n")

function sigstring(sig)
    ps = sig.parameters
    f = ps[1] <: Function && Base.issingletontype(ps[1]) ? nameof(ps[1].instance) : ps[1]
    "$f(" * join(("::$t" for t in ps[2:end]), ", ") * ")"
end

"""
    check(f, argtypes::Tuple)

Run the borrow checker for `f` specialised on `argtypes` without calling it.
Throws `BorrowError` on violations, returns `true` otherwise. Use it in tests/CI.
"""
function check(f, argtypes::Tuple)
    sig = Tuple{Core.Typeof(f), argtypes...}
    anns, strict = find_annotations(sig)
    errs, _ = lock(() -> check_sig(sig, anns, strict), LOCK)
    isempty(errs) || throw(BorrowError(format_errors(sig, errs)))
    true
end

"""
    drop_points(f, argtypes::Tuple)

For every `owned` variable in `f`, report where it dies (and can be freed) or
how its ownership leaves the function.
"""
function drop_points(f, argtypes::Tuple)
    sig = Tuple{Core.Typeof(f), argtypes...}
    anns, strict = find_annotations(sig)
    errs, drops = lock(() -> check_sig(sig, anns, strict), LOCK)
    isempty(errs) || throw(BorrowError(format_errors(sig, errs)))
    drops
end

function typed_top(sig)
    res = Base.code_typed_by_type(sig; optimize=false, debuginfo=:source)
    length(res) == 1 || throw(BorrowError("no unique method for `$(sigstring(sig))`"))
    res[1][1]
end

function find_annotations(sig)
    ci = typed_top(sig)
    for st in ci.code
        rhs = st isa Expr && st.head === :(=) ? st.args[2] : st
        rhs isa Expr && rhs.head === :call || continue
        callee = rhs.args[1] isa Core.SSAValue ? ci.code[rhs.args[1].id] : rhs.args[1]
        if callee == GlobalRef(@__MODULE__, :_enter)
            a = rhs.args[3]
            return (a isa QuoteNode ? a.value : a), rhs.args[4]
        end
    end
    ntuple(_ -> :none, Int(ci.nargs) - 1), false
end

function check_sig(sig, anns, strict)
    if CACHE_WORLD[] != Base.get_world_counter()
        empty!(CACHE)
        CACHE_WORLD[] = Base.get_world_counter()
    end
    ci = typed_top(sig)
    argtypes = Any[CC.widenconst(t) for t in ci.slottypes[1:ci.nargs]]
    fr = solve(() -> analyze(ci, ci.parent, argtypes, true))
    errs = String[]
    check_args!(errs, fr, to_summary(fr), anns, strict)
    drops = check_vars!(errs, fr)
    errs, drops
end

function solve(f)
    local r
    converged = false
    for _ in 1:100
        empty!(VISITED)
        CHANGED[] = false
        r = f()
        if !CHANGED[]
            converged = true
            break
        end
    end
    converged || error("BorrowCheck: summary fixpoint did not converge; the result would be unsound")
    foreach(e -> e.provisional = false, values(CACHE))
    r
end

# Effects of the method for its declared argument types (not one specialization).
function generic_summary(m::Method)
    ms = Base._methods_by_ftype(m.sig, -1, Base.get_world_counter())
    k = ms isa Vector ? findfirst(x -> x.method === m, ms) : nothing
    k === nothing && return nothing
    mi = CC.specialize_method(ms[k])
    solve(() -> summary(mi))
end

function declared_type(m::Method, k)
    ps = Base.unwrap_unionall(m.sig).parameters
    t = k <= length(ps) ? ps[k] : Any
    t isa TypeVar ? t.ub : t
end

function check_args!(errs, fr, S, anns, strict)
    ci = fr.ci
    for k in 2:fr.nargs
        name = ci.slotnames[k]
        T = fr.argtypes[k]
        ann = k - 1 <= length(anns) ? anns[k-1] : :none
        if ann === :mut
            m = ci.parent.def
            D = declared_type(m, k)
            if !carries_ref(D)
                push!(errs, "`mut $name`: `$D` is passed by value and can never be mutated; remove `mut`")
            elseif carries_ref(T) && !haskey(S.mutates, k) && !haskey(S.unknown, k)
                # `mut` means: some path mutates it for at least one valid argument type
                G = generic_summary(m)
                (G === nothing || !(haskey(G.mutates, k) || haskey(G.unknown, k))) &&
                    push!(errs, "`mut $name` is not mutated on any path, for any argument type; declare it `ref`")
            end
        elseif ann === :ref
            haskey(S.mutates, k) && push!(errs, "`ref $name` is mutated: $(S.mutates[k])")
            haskey(S.unknown, k) && push!(errs, "`ref $name` cannot be proven immutable, it reaches unanalysable code: $(S.unknown[k])")
            haskey(S.escapes, k) && push!(errs, "`ref $name` escapes into global state: $(S.escapes[k])")
            for (a, b) in S.stores
                b == k && a > 1 && get(anns, a - 1, :none) === :mut &&
                    push!(errs, "`ref $name` is stored inside `mut $(ci.slotnames[a])`, which would allow mutating it later")
            end
        elseif strict && carries_ref(T)
            push!(errs, "argument `$name::$T` is passed by reference; mark it `mut` or `ref`")
        end
    end
end

# ---------------------------------------------------------------------------
# Local variables: `owned`, `guarded`, `mut r = ...`, `ref r = ...`

const MARKER_KIND = IdDict{Any,Symbol}(__owned__ => :owned, __guarded__ => :guarded, __mut__ => :mut, __ref__ => :ref)

function mentions!(set, x)
    x isa Core.SlotNumber && push!(set, x.id)
    x isa Expr && foreach(a -> mentions!(set, a), x.args)
    x isa Core.ReturnNode && isdefined(x, :val) && mentions!(set, x.val)
    x isa Core.GotoIfNot && mentions!(set, x.cond)
    set
end

function cfg_succ(code, i)
    st = code[i]
    st isa Core.GotoNode && return [st.label]
    st isa Core.GotoIfNot && return [i + 1, st.dest]
    st isa Core.ReturnNode && return Int[]
    st isa Core.EnterNode && return st.catch_dest == 0 ? [i + 1] : [i + 1, st.catch_dest]
    i < length(code) ? [i + 1] : Int[]
end

function check_vars!(errs, fr)
    ci, code = fr.ci, fr.ci.code
    n = length(code)
    line(i) = where_(fr, i)
    name(s) = ci.slotnames[s]
    succ = [cfg_succ(code, i) for i in 1:n]
    preds = [Int[] for _ in 1:n]
    foreach(i -> foreach(j -> push!(preds[j], i), succ[i]), 1:n)
    def = [st isa Expr && st.head === :(=) && st.args[1] isa Core.SlotNumber ? st.args[1].id : 0 for st in code]
    use = [mentions!(BitSet(), def[i] > 0 ? code[i].args[2] : code[i]) for i in 1:n]

    decl = Dict{Int,Tuple{Symbol,Int}}()
    for i in 1:n
        def[i] > 0 || continue
        rhs = code[i].args[2]
        rhs isa Expr && rhs.head === :call || continue
        ok, f = constval(fr, rhs.args[1])
        ok && haskey(MARKER_KIND, f) && (decl[def[i]] = (MARKER_KIND[f], i))
    end
    isempty(decl) && return Pair{Symbol,String}[]

    # liveness (backward) and maybe-assigned (forward)
    live_in = [BitSet() for _ in 1:n]
    changed = true
    while changed
        changed = false
        for i in n:-1:1
            out = reduce(union, (live_in[j] for j in succ[i]); init=BitSet())
            def[i] > 0 && delete!(out, def[i])
            union!(out, use[i])
            out == live_in[i] || (live_in[i] = out; changed = true)
        end
    end
    live_out(i) = reduce(union, (live_in[j] for j in succ[i]); init=BitSet())
    function forward(gen)
        inn = [BitSet() for _ in 1:n]
        changed = true
        while changed
            changed = false
            for i in 1:n
                x = reduce(union, (union(inn[p], gen[p]) for p in preds[i]); init=BitSet())
                x == inn[i] || (inn[i] = x; changed = true)
            end
        end
        inn
    end
    assigned_in = forward([BitSet(def[i] > 0 ? [def[i]] : Int[]) for i in 1:n])

    M = [BitSet() for _ in 1:n]      # nodes mutated (or handed to unknown code) per statement
    for (i, R, _, T) in fr.muts
        union!(M[i], closure(fr, R, T))
    end
    for (i, R, _) in fr.unknowns
        union!(M[i], closure(fr, R))
    end
    slotroots(s) = closure(fr, union(fr.sroots[s], BitSet(slotnode(fr, s))))
    mutated_through(s) = any(i -> slotnode(fr, s) in M[i], 1:n)

    # `ref r = ...` may never be mutated through
    for (s, (k, _)) in decl, i in 1:n
        k === :ref && slotnode(fr, s) in M[i] && push!(errs, "$(line(i)): cannot mutate through `ref $(name(s))`")
    end

    # moves of owned variables: `b = a`
    loadof(x) = x isa Core.SlotNumber ? x.id : x isa Core.SSAValue && code[x.id] isa Core.SlotNumber ? code[x.id].id : 0
    owners = Dict(s => s for (s, (k, _)) in decl if k === :owned)   # slot => original owned var
    moves = Tuple{Int,Int,Int}[]                                   # (stmt, from, to)
    grew = true
    while grew
        grew = false
        for i in 1:n
            def[i] > 0 || continue
            a = loadof(code[i].args[2])
            if haskey(owners, a) && !haskey(owners, def[i])
                owners[def[i]] = owners[a]
                push!(moves, (i, a, def[i]))
                grew = true
            end
        end
    end

    drops = Pair{Symbol,String}[]
    tracked = [(s, k) for (s, (k, _)) in decl if k in (:owned, :guarded)]
    append!(tracked, [(to, :owned) for (_, _, to) in moves])
    for (v, kind) in tracked
        T = CC.widenconst(ci.slottypes[v])
        if !carries_ref(T)
            push!(errs, "`$kind $(name(v))`: `$T` is a value type; ownership and borrows only apply to references")
            continue
        end
        count(==(v), def) > 1 && push!(errs, "`$kind $(name(v))` cannot be reassigned")
        vn = slotnode(fr, v)
        successors = [to for (_, from, to) in moves if from == v]
        loans = [s for s in 1:length(ci.slotnames) if s != v && s > fr.nargs && !(s in successors) && vn in slotroots(s)]
        loankind = Dict(s => haskey(decl, s) && decl[s][1] in (:mut, :ref) ? decl[s][1] :
                             mutated_through(s) ? :mut : :ref for s in loans)
        active(i) = [s for s in loans if s in live_in[i] && s in assigned_in[i]]
        through = [slotnode(fr, s) for s in vcat(loans, successors)]
        moved_at = Dict{Int,Int}()   # stmt => to
        for (i, from, to) in moves
            from == v && (moved_at[i] = to)
        end
        # Handing an owned or guarded value to code that stores it elsewhere
        # ends the local ownership/borrow. For `owned` that is a move; for
        # `guarded` it would let the alias outlive the borrow, so it is an error.
        gone = Dict{Int,String}()
        for (i, R, w) in fr.escapes
            vn in closure(fr, R) && (gone[i] = w)
        end
        for (i, R, w) in fr.unknowns
            vn in closure(fr, R) && (gone[i] = "cannot be analysed: $w")
        end
        if kind === :guarded
            for (i, w) in gone
                push!(errs, "$(line(i)): `guarded $(name(v))` escapes: $w")
            end
        end
        moved_in = forward([BitSet(haskey(moved_at, i) || (kind === :owned && haskey(gone, i)) ? [v] : Int[]) for i in 1:n])
        for i in 1:n
            act = active(i)
            if v in use[i]
                if v in moved_in[i]
                    push!(errs, "$(line(i)): use of moved value `$(name(v))`")
                    continue
                end
                for s in act
                    loankind[s] === :mut && push!(errs, "$(line(i)): cannot use `$(name(v))` while it is mutably borrowed by `$(name(s))` (that borrow is used later)")
                end
            end
            if haskey(moved_at, i) || (kind === :owned && haskey(gone, i))
                for s in act
                    push!(errs, "$(line(i)): cannot move `$(name(v))` while it is borrowed by `$(name(s))`")
                end
            end
            if vn in M[i] && !any(x -> x in M[i], through)
                for s in act
                    loankind[s] === :ref && push!(errs, "$(line(i)): cannot mutate `$(name(v))` while it is borrowed by `$(name(s))`")
                end
            end
            if def[i] in loans
                s = def[i]
                for t in act
                    t == s && continue
                    slotnode(fr, t) in slotroots(s) && continue   # reborrow from t
                    (loankind[s] === :mut || loankind[t] === :mut) &&
                        push!(errs, "$(line(i)): cannot borrow `$(name(v))` as `$(name(s))` ($(loankind[s])) while it is borrowed by `$(name(t))` ($(loankind[t]))")
                end
            end
        end
        for (i, fname, rs, mutpos) in fr.calls
            P = [p for p in eachindex(rs) if vn in closure(fr, rs[p])]
            length(P) >= 2 && any(in(mutpos), P) &&
                push!(errs, "$(line(i)): `$(name(v))` is passed to `$fname` in more than one argument and `$fname` mutates one of them; pass a `copy`")
        end
        kind === :owned && push!(drops, name(v) => drop_report(fr, v, vcat(loans, v), successors, live_in, live_out, n))
    end
    drops
end

function drop_report(fr, v, group, successors, live_in, live_out, n)
    vn = slotnode(fr, v)
    !isempty(successors) && return "moved to `$(fr.ci.slotnames[successors[1]])`"
    for i in 1:n
        st = fr.ci.code[i]
        st isa Core.ReturnNode && isdefined(st, :val) && vn in closure(fr, roots(fr, st.val)) &&
            return "ownership leaves the function: returned ($(where_(fr, i)))"
    end
    for a in 1:fr.nargs
        vn in closure(fr, BitSet(a)) && return "ownership leaves the function: stored into argument `$(fr.ci.slotnames[a])`"
    end
    for evs in (fr.escapes, fr.unknowns), (i, R, w) in evs
        vn in closure(fr, R) && return "ownership leaves the function: $w"
    end
    dies = unique([where_(fr, i) for i in 1:n if any(s -> s in live_in[i], group) && !any(s -> s in live_out(i), group)])
    isempty(dies) && return "dropped immediately: never used after its declaration"
    "dropped after " * join(dies, ", ")
end
