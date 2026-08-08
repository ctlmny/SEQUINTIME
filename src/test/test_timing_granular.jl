# test_timing_granular.jl (in src/test/)
using PowerModels, JuMP, Gurobi, Test

# Use @__DIR__ to get paths relative to this file's location
include(joinpath(@__DIR__, "..", "inner", "dc-ls-timed.jl"))

# Load data directly without init_models_data_ref
data_file = joinpath(@__DIR__, "..", "..", "data", "matpower", "pglib_opf_case14_ieee.m")
data = PowerModels.parse_file(data_file)
ref = PowerModels.build_ref(data)[:it][:pm][:nw][0]

# Create simple inputs
prev_pg = Dict(i => gen["pmax"] * 0.5 for (i, gen) in ref[:gen])
R_up = Dict(i => gen["pmax"] * 0.05 for (i, gen) in ref[:gen])
R_down = Dict(i => gen["pmax"] * 0.05 for (i, gen) in ref[:gen])

println("\n=== Granular Timing Test ===")
println("Δt (min) | Load Shed (MW) | Status")
println("---------|----------------|--------")

for Δt in [0.0, 0.5, 1.0, 2.0, 5.0, 7.0, 10.0, 15.0, 20.0, 50.0, 100.0]
    result = run_dc_ls_timed(data, ref, prev_pg, Δt, R_up, R_down)
    status = isinf(result.load_shed) ? "INFEAS" : "OPTIMAL"
    shed_str = isinf(result.load_shed) ? "  ∞" : lpad(round(result.load_shed, digits=3), 6)
    println("$(lpad(Δt, 8)) | $(shed_str)       | $(status)")
end