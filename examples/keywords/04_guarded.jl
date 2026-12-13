# `guarded g`: one live mutable borrow OR any number of immutable borrows.
# A borrow lives until its last use (non-lexical lifetimes).
include("harness.jl")

function sequential_borrows()
    guarded buf = zeros(3)
    mut w = buf
    w[1] = 1.0                        # last use of w
    ref r = buf
    r[1] + buf[2]                     # many readers are fine
end

function borrow_in_loop()
    guarded buf = zeros(3)
    for i in 1:3
        mut w = buf
        w[i] = i
    end
    buf
end

function use_while_mut_borrowed()
    guarded buf = zeros(3)
    mut w = buf
    buf[1] = 1.0                      # w is still used below
    w[2] = 2.0
    buf
end

function mutate_while_ref_borrowed()
    guarded buf = zeros(3)
    ref r = buf
    buf[1] = 5.0                      # r is still used below
    r[1]
end

function mutate_through_ref()
    guarded buf = zeros(3)
    ref r = buf
    r[1] = 5.0
    buf
end

function two_mutable_borrows()
    guarded buf = zeros(3)
    mut a = buf
    mut b = buf                       # a is still used below
    b[1] = 1.0
    a[2] = 2.0
    buf
end

@case "mutable borrow ends before readers"      :pass sequential_borrows()
@case "fresh borrow in each iteration"          :pass borrow_in_loop()
@case "use while mutably borrowed"              :fail use_while_mut_borrowed()
@case "mutate while immutably borrowed"         :fail mutate_while_ref_borrowed()
@case "mutate through a ref borrow"             :fail mutate_through_ref()
@case "two overlapping mutable borrows"         :fail two_mutable_borrows()
