# Backwards compatibility: every .jl file in Base and the stdlib must parse to
# the identical Expr with and without the patched parser.
#   julia --project=. test/compat.jl
# Must run in a fresh process: the comparison needs the original parser first.
isdefined(Main, :BorrowCheck) && error("run compat.jl in a fresh process, without BorrowCheck already loaded")

function compat_check()
    files = String[]
    for dir in (joinpath(Sys.BINDIR, Base.DATAROOTDIR, "julia", "base"), Sys.STDLIB)
        for (root, _, fs) in walkdir(dir), f in fs
            endswith(f, ".jl") && push!(files, joinpath(root, f))
        end
    end
    parsefile(f) = try
        hash(Meta.parseall(read(f, String); filename = f))
    catch e
        hash(sprint(showerror, e))
    end
    before = map(parsefile, files)
    eval(:(using BorrowCheck))
    patched = Base.invokelatest() do
        occursin("_enter", string(Meta.parse("f!(mut x) = x")))
    end
    patched || error("patched parser not active")
    # invokelatest: the parser hook was defined after this function started.
    after = Base.invokelatest(() -> map(parsefile, files))
    changed = files[before .!= after]
    println(length(files), " files parsed, ", length(changed), " changed")
    foreach(println, changed)
    return (files = length(files), changed = changed)
end

if abspath(PROGRAM_FILE) == @__FILE__
    r = compat_check()
    exit(isempty(r.changed) ? 0 : 1)
end
