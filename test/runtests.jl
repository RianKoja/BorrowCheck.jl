using BorrowCheck, Test

include("cases.jl")
include("realistic.jl")
include("adversarial.jl")
include("concerns.jl")

bc(f) = try f(); nothing catch e; e isa BorrowError ? e.msg : rethrow() end
@testset "BorrowCheck" begin
    @testset "parser compatibility" begin
        @test Meta.parse("mut = 1") == :(mut = 1)
        @test Meta.parse("ref(2)") == :(ref(2))
        @test Meta.parse("[mut x]") == :([mut x])
        @test Meta.parse("@m owned x").args[3:end] == [:owned, :x]
        @test_throws BorrowError eval(Meta.parse("function nobang(mut x) end"))
        @test_throws BorrowError eval(Meta.parse("function fakebang!(ref x) end"))
        @test_throws BorrowError eval(Meta.parse("owned z = 1"))
        @test eval(Meta.parse("function legacy!(x) end")) isa Function     # no annotations: untouched
    end

    @testset "argument permissions" begin
        x = [1.0, 2.0]; out = similar(x)
        @test scale!(out, x, 2.0) == [2.0, 4.0]
        @test total(x) == 3.0
        @test occursin("`ref x` is mutated", bc(() -> sneaky(x)))
        @test occursin("`ref x` is mutated", bc(() -> indirect(x)))
        @test x == [1.0, 2.0]                    # rejected before the body ran
        @test occursin("not mutated on any path", bc(() -> lazy!(x)))
        @test occursin("passed by value", bc(() -> byvalue!(1.0, x)))
        @test unmarked(x, 2.0) == 3.0
        @test occursin("argument `k::Vector{Float64}` is passed by reference", bc(() -> unmarked(x, [2.0])))
        @test occursin("`ref v` is mutated", bc(() -> deep([[1]])))
        @test sort_copy([3, 1, 2]) == [1, 2, 3]
        @test copy_into!(zeros(2), x) == x
        @test occursin("stored inside `mut box`", bc(() -> stash!(Any[], x)))
        @test bc(() -> leak(x)) !== nothing
        @test occursin("cannot be proven immutable", bc(() -> dyn(x)))
        @test log!(x) === nothing
        @test sumtree(Any[1, 2]) == 3
        @test fact_sum([1], 3) == 3
        @test check(scale!, (Vector{Int}, Vector{Int}, Int))
        @test_throws BorrowError check(sneaky, (Vector{Int},))
    end

    @testset "realistic code" begin
        V = Vector{Float64}; M = Matrix{Float64}; D = Dict{Symbol,Int}
        accepted = [(r_print, (V,)), (r_reduce, (V,)), (r_sort, (V,)), (r_map, (V, Float64)), (r_filter, (V,)),
            (r_find, (V,)), (r_view, (V,)), (r_dot, (V, V)), (r_norm, (V,)), (r_matvec, (M, V)), (r_dict, (D,)),
            (r_string, (String,)), (r_struct, (Acc,)), (r_wrap, (Wrap,)), (r_copy, (V,)), (r_join, (V,)),
            (r_broadcast, (V,)), (r_iter, (V,)), (m_sort!, (V,)), (m_fill!, (V,)), (m_bcast!, (V,)),
            (m_mul!, (V, M, V)), (m_struct!, (Acc,)), (m_wrap!, (Wrap,)), (m_dict!, (D,)), (m_push!, (V,)),
            (fill_rec!, (V, Int))]
        for (f, t) in accepted
            @test check(f, t)
        end
        for (f, t) in [(bad_struct, (Acc,)), (bad_wrap, (Wrap,)), (bad_resize, (V,)), (bad_dict, (D,)), (bad_rec, (V,))]
            @test_throws BorrowError check(f, t)
        end
    end

    @testset "hidden mutation" begin
        V = Vector{Float64}
        for f in (a_closure, a_tuple, a_ptr, a_spawn, a_callmut, a_identity, a_foreach, a_struct_new, a_view, a_reshape, a_unsafe_wrap)
            @test_throws BorrowError check(f, (V,))
        end
        @test_throws BorrowError check(a_ref, (Base.RefValue{Int},))
        @test a_loop_ok() == 1.0
    end

    @testset "design decisions and concerns (DESIGN.md)" begin
        V = Vector{Float64}
        # D1
        @test same_array_plain() == [2.0, 4.0]
        @test occursin("more than one argument", bc(same_array_guarded))
        @test copy_guarded() == [2.0, 4.0]
        @test occursin("more than one argument", bc(broadcast_guarded))
        # D2
        @test_throws BorrowError eval(Meta.parse(MYWRITE_BAD))
        @test mywrite!(IOBuffer(), UInt8[1, 2]) == 2
        @test mywrite(IOBuffer(), UInt8[1]) == 1
        # D3
        @test occursin("for any argument type", bc(() -> nop!([1])))
        @test reset!(Dict(1 => 2)) == Dict(1 => 2)
        @test reset!([1]) == Int[]
        @test occursin("for any argument type", bc(() -> count_typed!([1])))
        @test count_untyped!([1]) == 1
        # C4
        @test summarize([1, 2]) == 3
        @test occursin("`ref x` is mutated", bc(() -> summarize(CountingVector([1, 2], 0))))
        @test occursin("`ref x` is mutated", bc(() -> process([1.0], false)))
        @test use_helper([1.0]) == 1.0
        @eval helper_sum(v::Vector{Float64}) = (v[1] = 0.0; 1.0)
        @test occursin("`ref x` is mutated", bc(() -> use_helper([1.0])))
        # C5
        @test untyped_ok([1, 2]) == 5 && untyped_ok((1, 2)) == 5 && untyped_ok(1:3) == 9
        @test occursin("dynamic dispatch", bc(() -> through_any([1.0])))
        @test dynamic_elsewhere([1.0]) == 2.0
        # C6
        @test occursin("`ref t` is mutated", bc(() -> show_tracker(Tracker(0))))
        @test occursin("`ref t` is mutated", bc(() -> show_tracker_stdout(Tracker(0))))
        @test_broken bc(() -> show_through_any(Tracker(0))) !== nothing   # trusted fallback misses it
        @test bc(() -> launder([1.0])) !== nothing
        @test_broken bc(() -> launder_tuple([1.0])) !== nothing   # pointer hidden in a container
        # C7
        @test check(transfer!, (Vector{Int}, Vector{Int}))
        @test check(transfer!, (Dict{Int,Int}, Dict{Int,Int}))
        @test check(move_all!, (Vector{Int}, Vector{Int}))
        @test_throws BorrowError check(move_all!, (Dict{Int,Int}, Dict{Int,Int}))
        # C8
        @test occursin("`ref m` is mutated", bc(() -> predict(Model([1.0], Dict()), 1)))
        @test predict!(Model([1.0], Dict()), 1) == 2.0
        @test occursin("mutably borrowed", bc(share_counter))
    end

    @testset "guarded" begin
        @test g_ok() == 2
        @test occursin("mutably borrowed by `r`", bc(g_use_while_mut))
        @test occursin("while it is borrowed by `r`", bc(g_mutate_while_ref))
        @test occursin("cannot mutate through `ref r`", bc(g_through_ref))
        @test occursin("cannot borrow `g`", bc(g_two_mut))
        @test g_shared_ok() == 6
    end

    @testset "owned" begin
        @test occursin("use of moved value `a`", bc(o_move))
        @test o_ok() == [1.0, 1.0]
        @test occursin("cannot move `a`", bc(o_move_while_borrowed))
        @test occursin("value type", bc(o_value))
        @test occursin("never used", first(values(Dict(drop_points(o_unused, ())))))
        @test occursin("use of moved value `a`", bc(o_escape_global))
        @test occursin("guarded g` escapes", bc(g_escape_global))
        @test occursin("use of moved value `a`", bc(o_escape_call))
        @test occursin("guarded g` escapes", bc(g_escape_call))
        d = Dict(drop_points(o_ok, ()))
        @test startswith(d[:a], "dropped after line")
        @test occursin("returned", d[:c])
    end

    @testset "concurrent first checks" begin
        # Exercises the guard table from several tasks at once. Only meaningful
        # with more than one thread; CI runs one job with --threads=4.
        if Threads.nthreads() > 1
            xs = [[1.0, 2.0], [3.0, 4.0], [5.0, 6.0], [7.0, 8.0]]
            tasks = [Threads.@spawn threaded_sum(x) for x in xs]
            @test all(fetch(t) == sum(x) for (t, x) in zip(tasks, xs))
        else
            @test true
        end
    end
end
