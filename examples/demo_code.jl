function scale!(mut out, ref x, k)
    out .= x .* k
end

function unsafe_center(v)          # ordinary Julia code, no annotations
    v .-= sum(v) / length(v)
end

function normalize(ref x)
    y = unsafe_center(x)           # oops: mutates the caller's array
    y ./ maximum(abs, y)
end

function describe!(mut x)
    (length(x), sum(x))
end

function average(ref x, w)
    sum(x) / length(x) * w[1]
end

impure function report!(ref x)
    println(devnull, "mean = ", sum(x) / length(x))
end

function exclusive()
    guarded buf = zeros(3)
    mut w = buf
    buf[1] = 1.0                   # buf is used while w is still alive
    w[2] = 2.0
    buf
end

function moved()
    owned a = [1, 2, 3]
    b = a                          # ownership moves to b
    push!(a, 4)                    # use after move
    b
end

function pipeline()
    owned data = rand(100)
    total = sum(data)
    owned result = data ./ total   # data dies here
    ref view_of = result
    first(view_of)
    return result
end
