# `!` must match the annotations; `impure` allows `!` without a mut argument.
# These errors happen when the method is *defined*.
include("harness.jl")

impure function log_mean!(ref x)
    println(devnull, "mean = ", sum(x) / length(x))
    length(x)
end

function legacy_fill!(v)              # no annotations: plain Julia, never checked
    fill!(v, 1)
end

@case "impure function with only ref arguments" :pass log_mean!([1.0, 2.0])
@case "unannotated function keeps any name"     :pass legacy_fill!([0, 0])

@case "mut argument without `!` in the name" :fail function fill_zero(mut v)
    fill!(v, 0)
end

@case "`!` name without any mut argument" :fail function peek!(ref v)
    first(v)
end
