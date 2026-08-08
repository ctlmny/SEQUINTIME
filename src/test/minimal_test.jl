# minimal_test.jl
using PowerModels
using JuMP
using Gurobi

# @__DIR__ gives "D:\SEQUINTIME\SEQUINTIME\src\test"
# So we go up two levels to get to repo root, then down to src/inner
include(joinpath(@__DIR__, "..", "..", "src", "inner", "dc-ls-timed.jl"))

# Load a simple case - also relative to @__DIR__
data = PowerModels.parse_file(joinpath(@__DIR__, "..", "..", "data", "matpower", "pglib_opf_case14_ieee.m"))
ref = PowerModels.build_ref(data)[:it][:pm][:nw][0]

# Create simple inputs
prev_pg = Dict(i => gen["pmax"] * 0.5 for (i, gen) in ref[:gen])
R_up = Dict(i => gen["pmax"] * 0.05 for (i, gen) in ref[:gen])
R_down = Dict(i => gen["pmax"] * 0.05 for (i, gen) in ref[:gen])

# Test with Δt = 10 minutes
result = run_dc_ls_timed(data, ref, prev_pg, 10.0, R_up, R_down)

println("Load shed: ", result.load_shed)
println("Test passed!")