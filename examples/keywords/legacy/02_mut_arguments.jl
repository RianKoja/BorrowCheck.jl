# `mut x`: some path mutates x, for at least one argument type the method accepts.
# Once a method uses any annotation, every reference argument must be marked.
include("harness.jl")

mutable struct Counter
    n::Int
end

function scale!(out, x, k)
    out .= x .* k
end

function bump!(c::Counter, by::Int)
    c.n += by
    c
end

function sort_desc!(v)
    sort!(v, rev = true)
end

function maybe_push!(v, flag::Bool)
    flag && push!(v, 0)               # one mutating path is enough
    v
end

function count_items!(v::Vector{Int})
    length(v)                         # no Vector{Int} is ever mutated here
end

function nop!(v)
    v                                 # not mutated for any argument type
end

function double!(k::Float64, v)
    push!(v, 2k)                      # k is a value, it can never be mutated
end

function weighted(x, w)
    sum(x) * w[1]                     # w is a reference but not annotated
end

@case "mut out, ref x, value k"                :pass scale!(zeros(3), [1.0, 2.0, 3.0], 2.0)
@case "mut struct field"                       :pass bump!(Counter(1), 2)
@case "sort! a mut argument"                   :pass sort_desc!([1, 3, 2])
@case "mutation on only one path"              :pass maybe_push!([1], false)
@case "unannotated value argument (Float64)"   :pass weighted([1.0, 2.0], 2.0)
@case "mut argument never mutated"             :fail count_items!([1, 2])
@case "mut argument never mutated, any type"   :fail nop!([1, 2])
@case "mut on a value type"                    :fail double!(1.0, [1.0])
@case "unannotated reference argument"         :fail weighted([1.0, 2.0], [2.0])
