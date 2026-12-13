# Mutations hidden behind closures, tuples, pointers, tasks and aliases: all must be rejected.
function a_closure(ref x);  f = () -> (x[1] = 0.0); f(); nothing end
function a_tuple(ref x);    t = (x, 1); t[1][1] = 0.0; nothing end
function a_ptr(ref x);      GC.@preserve x unsafe_store!(pointer(x), 0.0); nothing end
function a_spawn(ref x);    wait(Threads.@spawn x[1] = 0.0); nothing end
function a_callmut(ref x);  scale2!(x, [1.0], 2.0); nothing end
function scale2!(mut out, ref y, k); out .= y .* k end
function a_identity(ref x); y = identity(x); y[1] = 0.0; nothing end
function a_ref(ref r::Base.RefValue{Int}); r[] = 3; nothing end
function a_foreach(ref x);  foreach(i -> x[i] = 0.0, eachindex(x)); nothing end
function a_struct_new(ref x); s = Some(x); something(s)[1] = 0.0; nothing end
function a_loop_ok()
    guarded g = zeros(3)
    for i in 1:3
        mut r = g
        r[i] = i
    end
    g[1]
end
function a_view(ref x);     v = view(x, 1:2); v[1] = 0.0; nothing end
function a_reshape(ref x);  reshape(x, 1, :)[1] = 0.0; nothing end
function a_unsafe_wrap(ref x); unsafe_wrap(Array, pointer(x), 1)[1] = 0.0; nothing end
