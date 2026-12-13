# `owned a`: guarded plus single ownership. `b = a` moves; `a` is dead afterwards.
include("harness.jl")

function build()
    owned parts = [1, 2, 3]
    push!(parts, 4)
    owned result = parts .* 10        # parts dies here
    return result                     # ownership leaves the function
end

function hand_over()
    owned a = [1, 2, 3]
    b = a                             # move
    push!(b, 4)
    b
end

function use_after_move()
    owned a = [1, 2, 3]
    b = a
    push!(a, 4)                       # a was moved to b
    b
end

function move_while_borrowed()
    owned a = [1, 2, 3]
    ref r = a
    b = a                             # r is still used below
    r[1] + b[1]
end

function own_a_value()
    owned n = 3                       # Int has no identity to own
    n + 1
end

@case "allocate, mutate, return"         :pass build()
@case "move then use the new owner"      :pass hand_over()
@case "use after move"                   :fail use_after_move()
@case "move while borrowed"              :fail move_while_borrowed()
@case "owned on a value type"            :fail own_a_value()
