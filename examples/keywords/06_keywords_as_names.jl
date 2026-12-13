# Existing code that already uses the words as ordinary names keeps working,
# with or without BorrowCheck loaded. The runner verifies nothing is stripped here.
include("harness.jl")

ref(x) = Ref(x)                       # a function called `ref`
mut = 3                               # a variable called `mut`
owned = (items = [1, 2],)             # a variable called `owned`
struct Flags
    guarded::Bool
    impure::Bool
end

function uses_old_names(mut, ref)     # arguments called `mut` and `ref`
    mut + ref
end

@case "variable `mut`"                   :pass mut + 1
@case "function `ref`"                   :pass ref(5)[]
@case "field access `owned.items`"       :pass owned.items
@case "fields named guarded/impure"      :pass Flags(true, false).impure
@case "arguments named mut and ref"      :pass uses_old_names(1, 2)
@case "`[mut 1]` is still hcat"          :pass [mut 1]
@case "macro argument `mut` stays a name" :pass (@something nothing mut)
