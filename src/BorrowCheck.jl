module BorrowCheck

export BorrowError, check, drop_points

struct BorrowError <: Exception
    msg::String
end
Base.showerror(io::IO, e::BorrowError) = print(io, "BorrowError: ", e.msg)

# Declaration markers. Identity functions: they only exist so the checker can
# find declarations in typed IR, and the optimizer removes them.
for m in (:__owned__, :__guarded__, :__mut__, :__ref__)
    @eval @inline $m(x) = x
end

include("syntax.jl")
include("checker.jl")

__init__() = install_parser()

end
