# Tiny test harness shared by the examples. Plain Julia, no new keywords.
#
#   @case "description" :pass expr   # expected to run with the keywords
#   @case "description" :fail expr   # expected to be rejected with a BorrowError
#
# Every expression is evaluated at module top level, so a case can be a call or
# a whole function definition (for errors raised when a method is defined).
if !@isdefined(CASES)
    const CASES = NamedTuple{(:desc, :expect, :outcome, :value), Tuple{String, Symbol, Symbol, String}}[]
    const CHECKED = isdefined(Main, :BorrowCheck)

    macro case(desc, expect, ex)
        quote
            local outcome, value
            try
                value = sprint(show, Core.eval($__module__, $(QuoteNode(ex))); context = :limit => true)
                outcome = :pass
            catch err
                value = sprint(showerror, err)
                outcome = CHECKED && err isa Main.BorrowCheck.BorrowError ? :fail : :crash
            end
            push!(CASES, (desc = $desc, expect = $expect, outcome = outcome, value = value))
        end
    end
end
