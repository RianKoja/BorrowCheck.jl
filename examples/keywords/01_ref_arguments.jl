# `ref x`: x is a reference that no path may mutate (deeply).
include("harness.jl")

function total(ref x)
    s = 0.0
    for v in x
        s += v
    end
    s
end

function describe(ref x)
    string("n=", length(x), " max=", maximum(x), " sorted=", sort(x))
end

function centered(ref x)
    y = copy(x)                       # mutating a copy is fine
    y .-= sum(y) / length(y)
    y
end

center_in_place(v) = (v .-= sum(v) / length(v))   # ordinary Julia helper

function normalize(ref x)
    y = center_in_place(x)            # the helper mutates the caller's data
    y ./ maximum(abs, y)
end

function zero_first(ref x)
    alias = x
    alias[1] = 0.0                    # mutation through a local alias
    alias
end

function clear_inner(ref rows::Vector{Vector{Int}})
    empty!(rows[1])                   # deep: inner vectors belong to rows too
    rows
end

function apply_all(ref x)
    foreach(i -> x[i] = 2x[i], eachindex(x))   # mutation hidden in a closure
    x
end

const SEEN = Any[]
function remember(ref x)
    push!(SEEN, x)                    # escapes into global state
    length(SEEN)
end

@case "read-only loop"                         :pass total([1.0, 2.0, 3.0])
@case "string, maximum, sort (copy)"           :pass describe([3.0, 1.0, 2.0])
@case "copy then mutate the copy"              :pass centered([1.0, 2.0, 3.0])
@case "helper mutates the ref argument"        :fail normalize([1.0, 2.0, 3.0])
@case "mutation through a local alias"         :fail zero_first([1.0, 2.0, 3.0])
@case "deep: mutating an inner vector"         :fail clear_inner([[1, 2], [3]])
@case "mutation inside a closure"              :fail apply_all([1.0, 2.0])
@case "ref argument escapes into a global"     :fail remember([1.0])
