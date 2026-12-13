# Surface syntax: contextual keywords `mut`, `ref`, `owned`, `guarded`, `impure`.
#
# The patch touches exactly two JuliaSyntax functions (`parse_eq_star` for
# argument lists and `parse_eq` for statements). A keyword is only recognised
# when it is immediately followed, on the same line, by an identifier (or by
# `function` for `impure`). `word identifier` is a syntax error in Julia 1.12,
# so no existing program changes meaning, and `mut`, `ref`, ... stay usable as
# ordinary names. Space-sensitive contexts (`[mut x]`, `@m mut x`) are skipped.

const JS = Base.JuliaSyntax

const KIND_NAMES = ["bc_mut", "bc_ref", "bc_owned", "bc_guarded", "bc_impure"]
const ARG_WORDS = ("mut", "ref")
const STMT_WORDS = ("mut", "ref", "owned", "guarded", "impure")

function install_parser()
    JS.register_kinds!(@__MODULE__, 42, KIND_NAMES)
    Core.eval(JS, quote
        function _bc_word(ps::ParseState)
            t = peek_full_token(ps, 1)
            kind(t) == K"Identifier" || return ""
            String(ps.stream.textbuf[t.first_byte:t.last_byte])
        end

        function _bc_prefix(ps::ParseState, words, down)
            ps.space_sensitive && return false
            w = _bc_word(ps)
            w in words || return false
            k2 = kind(peek_token(ps, 2, skip_newlines=false))
            (k2 == K"Identifier" || (w == "impure" && k2 == K"function")) || return false
            mark = position(ps)
            bump(ps, TRIVIA_FLAG)
            down(ps)
            emit(ps, mark, Kind("bc_" * w))
            return true
        end

        function parse_eq(ps::ParseState)
            _bc_prefix(ps, $STMT_WORDS, parse_eq) && return
            parse_assignment(ps, parse_comma)
        end

        function parse_eq_star(ps::ParseState)
            _bc_prefix(ps, $ARG_WORDS, parse_eq_star) && return
            k = peek(ps)
            k2 = peek(ps, 2)
            if (is_literal(k) || k == K"Identifier") && k2 in KSet", ) } ]"
                bump(ps)
            else
                parse_assignment(ps, parse_pair)
            end
        end
    end)
    # invokelatest on every parse so the patched methods are seen; upstream this is just the parser.
    Core._setparser!(parse_hook)
end

function parse_hook(code, filename, lineno, offset, options)
    res = Base.invokelatest(JS.core_parser_hook, code, filename, lineno, offset, options)
    Core.svec(Base.invokelatest(desugar, res[1]), res[2])
end

# ---------------------------------------------------------------------------
# Desugaring. Upstream this belongs in lowering; here it runs right after
# parsing and emits plain Julia plus a first-call guard.

const DECL_HEADS = (:bc_owned, :bc_guarded, :bc_mut, :bc_ref)
const BC_HEADS = (DECL_HEADS..., :bc_impure)

has_bc(ex) = ex isa Expr && (ex.head in BC_HEADS || any(has_bc, ex.args))

deferr(msg) = Expr(:call, GlobalRef(@__MODULE__, :definition_error), msg)
definition_error(msg) = throw(BorrowError(msg))

function desugar(ex)
    ex isa Expr || return ex
    has_bc(ex) || return ex
    if ex.head === :bc_impure
        f = ex.args[1]
        is_fundef(f) || return deferr("`impure` must be followed by a function definition")
        return desugar_function(f, true)
    elseif is_fundef(ex)
        return desugar_function(ex, false)
    elseif ex.head in DECL_HEADS
        return deferr("`$(kw(ex.head))` declarations are only allowed inside function bodies")
    end
    Expr(ex.head, map(desugar, ex.args)...)
end

kw(head) = chopprefix(string(head), "bc_")

function is_fundef(ex)
    ex isa Expr || return false
    ex.head === :function && length(ex.args) == 2 && return true
    ex.head === :(=) && callsig(ex.args[1]) !== nothing
end

function callsig(sig)
    while sig isa Expr && sig.head in (:where, :(::))
        sig = sig.args[1]
    end
    sig isa Expr && sig.head === :call ? sig : nothing
end

function desugar_function(fdef, impure)
    call = callsig(fdef.args[1])
    call === nothing && return deferr("argument annotations are not supported on anonymous functions")
    fname = call.args[1]
    anns = Symbol[]
    names = Any[]
    for i in 2:length(call.args)
        p = call.args[i]
        p isa Expr && p.head === :parameters && (has_bc(p) ? (return deferr("keyword arguments cannot be annotated")) : continue)
        ann = :none
        if p isa Expr && p.head in (:bc_mut, :bc_ref)
            ann = p.head === :bc_mut ? :mut : :ref
            p = p.args[1]
            p isa Expr && p.head === :(=) && (p = Expr(:kw, p.args...))
        end
        base = p isa Expr && p.head === :kw ? p.args[1] : p
        base isa Expr && base.head === :... && return deferr("varargs are not supported in checked functions (POC)")
        if base isa Expr && base.head === :(::) && length(base.args) == 1   # unnamed `::T`
            base = Expr(:(::), gensym(:arg), base.args[1])
            p = p isa Expr && p.head === :kw ? Expr(:kw, base, p.args[2]) : base
        end
        push!(names, base isa Expr ? base.args[1] : base)
        push!(anns, ann)
        call.args[i] = p
    end
    body = desugar_body(fdef.args[2])
    strict = any(!=(:none), anns)
    needs_guard = strict || has_decl(fdef.args[2])
    needs_guard || return Expr(fdef.head, fdef.args[1], body)
    if strict
        name = string(fname isa Expr && fname.head === :. ? fname.args[end].value : fname)
        bang = endswith(name, "!")
        if any(==(:mut), anns) && !bang
            return deferr("`$name` has a `mut` argument, so its name must end with `!`")
        elseif bang && !any(==(:mut), anns) && !impure
            return deferr("`$name` mutates none of its arguments: rename it to `$(chop(name))`, mark the mutated argument `mut`, or declare it `impure function`")
        end
    end
    fval = fname isa Expr && fname.head === :(::) ? fname.args[1] : fname
    if fval isa Expr && fval.head === :(::)
        return deferr("unnamed callable objects are not supported (POC)")
    end
    sig = Expr(:curly, GlobalRef(Core, :Tuple), [Expr(:call, GlobalRef(Core, :Typeof), n) for n in (fval, names...)]...)
    guard = Expr(:call, GlobalRef(@__MODULE__, :_enter), sig, QuoteNode(Tuple(anns)), strict)
    # keep the method's own line number first so it is not attributed to `none:0`
    lnn = body isa Expr && body.head === :block ? filter(a -> a isa LineNumberNode, body.args[1:min(end, 1)]) : []
    Expr(fdef.head, fdef.args[1], Expr(:block, lnn..., guard, body))
end

function has_decl(ex)
    ex isa Expr || return false
    ex.head in DECL_HEADS && return true
    is_fundef(ex) && return false   # a nested function gets its own guard
    any(has_decl, ex.args)
end

const MARKERS = Dict(:bc_owned => :__owned__, :bc_guarded => :__guarded__, :bc_mut => :__mut__, :bc_ref => :__ref__)

function desugar_body(ex)
    ex isa Expr || return ex
    if ex.head in DECL_HEADS
        a = ex.args[1]
        (a isa Expr && a.head === :(=) && a.args[1] isa Symbol) ||
            return deferr("`$(kw(ex.head))` must be followed by `name = value`")
        return Expr(:(=), a.args[1], Expr(:call, GlobalRef(@__MODULE__, MARKERS[ex.head]), desugar_body(a.args[2])))
    elseif ex.head === :bc_impure || is_fundef(ex)
        return desugar(ex)
    elseif ex.head === :-> && has_bc(ex)
        return deferr("annotations inside anonymous functions are not supported (POC)")
    end
    Expr(ex.head, map(desugar_body, ex.args)...)
end
