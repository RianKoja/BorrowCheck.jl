# julia --project=. examples/demo.jl
using BorrowCheck
include(joinpath(@__DIR__, "demo_code.jl"))

function show_result(label, f)
    print("── ", label, "\n   ")
    try
        println("ok => ", sprint(show, f(); context=:limit => true))
    catch e
        e isa BorrowError || rethrow()
        println(replace(sprint(showerror, e), "\n" => "\n   "))
    end
end

x = [1.0, 2.0, 3.0]
show_result("scale!(out, x, 2.0)", () -> scale!(similar(x), x, 2.0))
show_result("normalize(x)  # ref x, but a helper writes to it", () -> normalize(x))
println("   x is untouched: ", x)
show_result("describe!(x)  # mut x that is never mutated", () -> describe!(x))
show_result("average(x, [2.0])  # unannotated reference argument", () -> average(x, [2.0]))
show_result("average(x, 2.0)", () -> average(x, 2.0))
show_result("report!(x)  # impure: side effect, no mutated argument", () -> report!(x))
show_result("exclusive()  # guarded variable", exclusive)
show_result("moved()  # owned variable", moved)
show_result("pipeline()", pipeline)
println("── drop_points(pipeline, ())")
for (var, where) in drop_points(pipeline, ())
    println("   ", var, ": ", where)
end
println("── definition-time errors")
for src in ["function fill_zero(mut v) end", "function peek!(ref v) end"]
    try
        include_string(Main, src)
    catch e
        println("   ", src, "\n     ", sprint(showerror, e isa LoadError ? e.error : e))
    end
end
