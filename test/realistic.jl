# Everyday code that must be accepted (ref) or detected (mut).
using LinearAlgebra

mutable struct Acc
    n::Int
end
struct Wrap
    v::Vector{Int}
end

function r_print(ref x); println(devnull, x); print(devnull, "sum=$(sum(x))") end
function r_reduce(ref x); (sum(abs2, x), maximum(x), minimum(x), extrema(x)) end
function r_sort(ref x); sort(x) end
function r_map(ref x, k::Float64); map(y -> y * k, x) end
function r_filter(ref x); filter(>(1.0), x) end
function r_find(ref x); (findfirst(==(2.0), x), 2.0 in x, count(>(0), x)) end
function r_view(ref x); sum(view(x, 1:2)) end
function r_dot(ref x, ref y); dot(x, y) end
function r_norm(ref x); norm(x) end
function r_matvec(ref A, ref x); A * x end
function r_dict(ref d); get(d, :a, 0) + length(keys(d)) end
function r_string(ref s::String); uppercase(s) end
function r_struct(ref a::Acc); a.n + 1 end
function r_wrap(ref w::Wrap); sum(w.v) end
function r_copy(ref x); y = copy(x); y[1] = 0.0; y end
function r_join(ref x); join(string.(x), ",") end
function r_broadcast(ref x); x .+ 1 end
function r_iter(ref x); s = 0.0; for (i, v) in enumerate(x); s += i * v; end; s end

function m_sort!(mut x); sort!(x) end
function m_fill!(mut x); fill!(x, 0.0) end
function m_bcast!(mut x); x .+= 1 end
function m_mul!(mut y, ref A, ref x); mul!(y, A, x) end
function m_struct!(mut a::Acc); a.n += 1 end
function m_wrap!(mut w::Wrap); w.v[1] = 0 end
function m_dict!(mut d); d[:b] = 2 end
function m_push!(mut x); push!(x, 1.0) end

function bad_struct(ref a::Acc); a.n += 1 end
function bad_wrap(ref w::Wrap); w.v[1] = 0 end
function bad_resize(ref x); resize!(x, 1); nothing end
function bad_dict(ref d); delete!(d, :a); nothing end

# mutual recursion through plain Julia helpers: exercises the summary fixpoint
h1(x, i) = i == 0 ? (x[1] = 0.0; nothing) : h2(x, i - 1)
h2(x, i) = h1(x, i)
function bad_rec(ref x); h1(x, 3) end
function fill_rec!(mut x, i::Int)
    i == 0 && return x
    x[i] = 0.0
    fill_rec!(x, i - 1)
end
