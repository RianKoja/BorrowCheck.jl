# Runs every example twice and writes REPORT.md.
#
#   julia --project=../.. run.jl        (from this folder)
#
# 1. With BorrowCheck: each case must pass or be rejected exactly as labelled.
# 2. Keywords removed: the parser locates every `mut`/`ref`/`owned`/`guarded`/
#    `impure` keyword, they are cut out of the source (written to legacy/), and
#    the legacy files run in a fresh Julia process WITHOUT BorrowCheck.
#    Every case must run without error, and the cases that passed with the
#    keywords must return the same value.
using BorrowCheck

const JS = Base.JuliaSyntax
const HERE = @__DIR__
const LEGACY = joinpath(HERE, "legacy")
const FILES = sort(filter(f -> occursin(r"^\d\d_.*\.jl$", f), readdir(HERE)))

# ---------------------------------------------------------------------------
# Strip keywords, using the (patched) parser so only real keywords are removed.

function keyword_spans(node, src, acc = UnitRange{Int}[])
    if startswith(string(JS.kind(node)), "bc_")
        a = first(JS.byte_range(node))
        while isspace(Char(src[a]))
            a += 1
        end
        z = a
        while !isspace(Char(src[z]))             # the keyword itself
            z += 1
        end
        while src[z] in (UInt8(' '), UInt8('\t'))  # and the spaces after it
            z += 1
        end
        push!(acc, a:z-1)
    end
    kids = JS.children(node)
    kids === nothing || foreach(k -> keyword_spans(k, src, acc), kids)
    acc
end

function strip_keywords(text)
    src = codeunits(text)
    spans = keyword_spans(JS.parseall(JS.SyntaxNode, text), src)
    keep = trues(length(src))
    foreach(s -> keep[s] .= false, spans)
    String(src[keep]), [text[s] for s in spans]
end

mkpath(LEGACY)
cp(joinpath(HERE, "harness.jl"), joinpath(LEGACY, "harness.jl"); force = true)
removed = Dict{String,Vector{String}}()
for f in FILES
    legacy, words = strip_keywords(read(joinpath(HERE, f), String))
    removed[f] = strip.(words)
    # the stripped source must contain no keyword left for the new parser to find
    @assert isempty(strip_keywords(legacy)[2]) "keywords left in legacy/$f"
    write(joinpath(LEGACY, f), legacy)
end

# ---------------------------------------------------------------------------
# Run 1: with keywords and BorrowCheck

function run_file(path)
    m = Module(Symbol(basename(path)))
    Core.eval(m, :(include(x) = Base.include($m, x)))
    Base.include(m, path)
    Core.eval(m, :CASES)
end

checked = Dict(f => run_file(joinpath(HERE, f)) for f in FILES)

# Run 2: keywords removed, fresh Julia, BorrowCheck not loaded
script = """
for f in $(repr(FILES))
    m = Module(Symbol(f))
    Core.eval(m, :(include(x) = Base.include(\$m, x)))
    Base.include(m, joinpath($(repr(LEGACY)), f))
    for c in Core.eval(m, :CASES)
        println(f, '\\t', c.desc, '\\t', c.outcome, '\\t', escape_string(c.value))
    end
end
@assert !isdefined(Main, :BorrowCheck)
"""
out = read(`$(Base.julia_cmd()) --startup-file=no -e $script`, String)
legacy = Dict{Tuple{String,String},Tuple{Symbol,String}}()
for line in split(chomp(out), '\n')
    f, desc, outcome, value = split(line, '\t')
    legacy[(f, desc)] = (Symbol(outcome), unescape_string(value))
end

# ---------------------------------------------------------------------------
# Report

ok_all = true
io = IOBuffer()
println(io, "# Keyword examples: results\n")
println(io, "`run.jl` generated this file on Julia $(VERSION).\n")
println(io, "- *with keywords*: BorrowCheck is loaded. `✓` means the case behaved as labelled.")
println(io, "- *keywords removed*: the same file with the keywords cut out (see `legacy/`), run in a new Julia process without BorrowCheck. `✓` means it ran without an error and, for cases that pass with the keywords, returned the same value.\n")
for f in FILES
    println(io, "## `$f`\n")
    println(io, "Keywords removed: ", isempty(removed[f]) ? "none" : join(("`$w`" for w in removed[f]), ", "), "\n")
    println(io, "| case | expected with keywords | with keywords | keywords removed |")
    println(io, "|---|---|---|---|")
    for c in checked[f]
        good = c.outcome === c.expect
        l_out, l_val = legacy[(f, c.desc)]
        l_good = l_out === :pass && (c.expect === :fail || l_val == c.value)
        global ok_all &= good & l_good
        mark(b) = b ? "✓" : "✗"
        detail = c.outcome === :fail ? "rejected" : c.outcome === :pass ? "ran" : "crashed"
        println(io, "| $(c.desc) | $(c.expect === :pass ? "runs" : "rejected") | $(mark(good)) $detail | $(mark(l_good)) $(l_out === :pass ? "ran" : "error") |")
    end
    println(io, "\n<details><summary>Messages with keywords</summary>\n")
    for c in checked[f]
        c.outcome === :fail && println(io, "**$(c.desc)**\n```\n", c.value, "\n```\n")
    end
    println(io, "</details>\n")
end
println(io, ok_all ? "All cases behaved as expected." : "Some cases did not behave as expected.")
report = String(take!(io))
write(joinpath(HERE, "REPORT.md"), report)

# terminal summary
for f in FILES, c in checked[f]
    l_out, l_val = legacy[(f, c.desc)]
    l_good = l_out === :pass && (c.expect === :fail || l_val == c.value)
    println(rpad(f, 26), rpad(c.desc, 44), rpad(c.expect === c.outcome ? "ok ($(c.outcome))" : "WRONG ($(c.outcome))", 14),
            l_good ? "legacy ok" : "LEGACY FAILED: $l_out $l_val")
end
println(ok_all ? "\nAll cases behaved as expected. See REPORT.md" : "\nSome cases did not behave as expected. See REPORT.md")
exit(ok_all ? 0 : 1)
