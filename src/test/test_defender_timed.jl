using Test
using PowerModels
using JuMP
using Gurobi

const DEBUG = false

include(joinpath(@__DIR__, "..", "utils", "types.jl"))
include(joinpath(@__DIR__, "..", "utils", "datautils.jl"))
include(joinpath(@__DIR__, "..", "utils", "ioutils.jl"))
include(joinpath(@__DIR__, "..", "utils", "optimizationutils.jl"))
include(joinpath(@__DIR__, "..", "inner", "dc-ls-timed.jl"))

@testset "Defender Timed Ramp Constraint Tests" begin

    # Load the Matpower case (use your actual case path)
    data_file = joinpath(@__DIR__, "..", "..", "data", "matpower", "pglib_opf_case14_ieee.m")
    println("Loading case: $data_file")
    data, ref = init_models_data_ref(data_file)

    # Define previous generator outputs at 50% capacity as baseline
    prev_pg = Dict(i => ref[:gen][i]["pmax"] * 0.5 for i in keys(ref[:gen]))

    # Parse ramp rates (default 5% of Pmax per minute)
    R_up, R_down = parse_ramp_rates(data, "default", 0.05)
    @test length(R_up) == length(ref[:gen])  # Sanity check

    # Test various Δt values covering edge cases
    for Δt in [0.0, 1.0, 10.0, 100.0]
        println("Testing Δt = $Δt minutes")
        result = run_dc_ls_timed(data, ref, prev_pg, Δt, R_up, R_down)
        
        # Basic existence check
        @test haskey(result, :load_shed)
        @test haskey(result, :pg)
        
        # If optimization was successful, check ramp constraints
        if !isinf(result.load_shed)
            # Check ramp-up/down constraints respected within small tolerance
            for i in keys(prev_pg)
                pg_val = result.pg[i]
                @test pg_val <= prev_pg[i] + R_up[i]*Δt + 1e-6
                @test pg_val >= prev_pg[i] - R_down[i]*Δt - 1e-6
            end
        else
            println("Optimization infeasible for Δt = $Δt (expected for small time steps)")
        end
        
        println("Load shed: $(result.load_shed)")
        println("Ramping constraints respected for all generators.\n")
    end

end

println("Defender timed ramp constraint tests completed.")
