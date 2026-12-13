# Design decisions D1 and D3 from DESIGN.md.
include("harness.jl")

function scale_into!(mut out, ref x, k)
    out .= x .* k
end

# D1: a signature describes what the method does, not how it is called.
function same_array_plain()
    x = [1.0, 2.0]
    scale_into!(x, x, 2.0)            # allowed: x is an ordinary variable
end

function same_array_guarded()
    guarded g = [1.0, 2.0]
    scale_into!(g, g, 2.0)            # g is borrowed as `mut` and `ref` in the same call
end

function copy_guarded()
    guarded g = [1.0, 2.0]
    scale_into!(g, copy(g), 2.0)
end

function broadcast_guarded()
    guarded g = [1.0, 2.0]
    g .= g .* 2.0                     # reads and writes g in one call as well
end

# D3: `mut` needs a mutating path for at least one argument type.
function reset!(mut x)
    x isa Vector ? empty!(x) : x
end

function bump_if_vector!(mut x)
    x isa Vector && push!(x, 0)
    x
end

@case "same array as mut and ref, plain variable"   :pass same_array_plain()
@case "same array as mut and ref, guarded variable" :fail same_array_guarded()
@case "guarded variable with an explicit copy"      :pass copy_guarded()
@case "guarded variable in `g .= g .* 2`"           :fail broadcast_guarded()
@case "mut: mutates Vectors, called with a Dict"    :pass reset!(Dict(1 => 2))
@case "mut: called with a value (Int)"              :pass bump_if_vector!(1)
