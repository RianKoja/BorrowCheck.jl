using BorrowCheck
include_string(Main, """
function checked_sum(ref x)
    s = 0.0
    @inbounds for v in x
        s += v
    end
    s
end
""")
function plain_sum(x)
    s = 0.0
    @inbounds for v in x
        s += v
    end
    s
end
function bench(f, x, n)
    s = 0.0
    for _ in 1:n
        s += f(x)
    end
    s
end
x = rand(8)
bench(checked_sum, x, 10); bench(plain_sum, x, 10)
for _ in 1:3
    t1 = @elapsed bench(checked_sum, x, 10^7)
    t2 = @elapsed bench(plain_sum, x, 10^7)
    println("checked: $(round(t1, digits=3)) s   plain: $(round(t2, digits=3)) s   per-call overhead: $(round((t1 - t2) / 1e7 * 1e9, digits=1)) ns")
end
println("allocations per checked call: ", @allocated checked_sum(x))
