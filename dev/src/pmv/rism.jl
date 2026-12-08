# SPDX-License-Identifier: LGPL-3.0-or-later

# the 3D-RISM driver (module Rism)

"the 3D-RISM driver"
module Rism

using ...Common
using ...Platform: Platform
using ..Config
using ..Tables
using ..Model
using ..Layout
using Base.ScopedValues: with
using Printf: @sprintf
using RDKitMinimalLib

export run_molecule, batch, conformer_volume, embed, xvv, antechamber_command,
    rism_command, A3_TO_CM3, LEAP_INPUT, sh_log

const A3_TO_CM3 = 0.602214076   # A^3 per molecule -> cm3/mol

"The tleap script of one conformer."
const LEAP_INPUT =
    "source leaprc.gaff2\nm = loadmol2 x.mol2\nloadamberparams x.frcmod\n" *
    "saveamberparm m x.prmtop x.inpcrd\nsavepdb m x.pdb\nquit\n"

"The solvent susceptibility file (cSPC/E, KH)."
xvv() = joinpath(amber_home(), "dat", "rism1d", "cSPCE", "cSPCE_kh.xvv")

"The antechamber command of one conformer: AM1-BCC charges, GAFF2."
antechamber_command(charge) =
    "antechamber -i x.mol -fi mdl -o x.mol2 -fo mol2 -c bcc -nc $charge " *
    "-at gaff2 -rn MOL -s 0 -pf y"

"The rism3d.snglpnt command of one conformer."
rism_command(xvvfile = xvv()) =
    "rism3d.snglpnt --pdb x.pdb --rst x.inpcrd --prmtop x.prmtop --xvv $xvvfile " *
    "--closure kh --buffer $BUFFER --grdspc $GRID,$GRID,$GRID " *
    "--tolerance $TOL --maxstep 5000 --centering 2 --verbose 1"

"""
    sh_log(cmd, cwd, log) -> Int

Runs the shell command `cmd` in `cwd` with the AmberTools environment, its output in the
file `log` there; the exit status (0 is success).
"""
function sh_log(cmd::AbstractString, cwd::AbstractString, log::AbstractString)::Int
    # `nice` wraps the whole shell, so every program of the command inherits the level
    # (setpriority on a Julia thread would only reach that thread, not the children).
    level = Platform.iswindows() ? 0 : NICE[]
    shell = level > 0 ? `nice -n $level sh -c $cmd` : `sh -c $cmd`
    c = addenv(Cmd(ignorestatus(shell); dir = cwd), amber_env()...)
    open(joinpath(cwd, log), "w") do io
        return run(pipeline(c; stdout = io, stderr = io)).exitcode
    end
end

"""
    conformer_volume(c, molblock, charge) -> Union{Float64,Nothing}

One conformer in the folder `c` (antechamber AM1-BCC/GAFF2, tleap, rism3d.snglpnt): the
partial molar volume in cm3/mol, or `nothing` when a step failed. `molblock` is a function
returning the MDL text of the conformer (called only when the job is not done yet); a
finished job (`result.txt`) is read back instead of being run again.
"""
function conformer_volume(c, molblock, charge)
    done = joinpath(c, "result.txt")
    isfile(done) && return parse(Float64, read(done, String))
    block = molblock()
    block === nothing && return nothing
    write(joinpath(c, "x.mol"), block)
    bad = sh_log(antechamber_command(charge), c, "antechamber.log")
    bad |= sh_log("parmchk2 -i x.mol2 -f mol2 -o x.frcmod -s gaff2", c, "parmchk2.log")
    write(joinpath(c, "leap.in"), LEAP_INPUT)
    bad |= sh_log("tleap -f leap.in", c, "tleap.log")
    (bad != 0 || !isfile(joinpath(c, "x.prmtop"))) && return nothing
    sh_log(rism_command(), c, "rism.log")
    m = match(r"(?m)^rism_partialMolarVolume\s+([-\d.eE+]+)",
        read(joinpath(c, "rism.log"), String))
    m === nothing && return nothing
    v = parse(Float64, m[1]) * A3_TO_CM3
    write(done, string(v))
    return v
end

"""
    embed(smiles, seed) -> Union{String,Nothing}

The MDL text of one 3D conformer of the molecule (hydrogens added, ETKDG from `seed`; if
that fails, again from random coordinates, which large flexible molecules such as LMNG
need), or `nothing`. RDKitMinimalLib has no MMFF and no multi-conformer call, so the
conformers of a run come from different seeds and are not force-field relaxed.
"""
function embed(smiles::AbstractString, seed::Integer)
    for random in (false, true)
        m = get_mol(smiles)
        m === nothing && return nothing
        add_hs(m)
        ok = try
            set_3d_coords(m,
                Dict{String,Any}("randomSeed" => seed, "useRandomCoords" => random))
        catch
            0
        end
        ok != 0 && return get_molblock(m)
    end
    return nothing
end

"""
    run_molecule(name, smiles, nconf, charge, seed = 1) -> Union{Tuple,Nothing}

`nconf` ETKDG conformers (seeds `seed` ... `seed + nconf - 1`), 3D-RISM each; appends the
mean and SD to results.tsv and returns them (`nothing` when no conformer finished).
"""
function run_molecule(name, smiles, nconf, charge, seed = 1)
    d = joinpath(work_dir(), name)
    mkpath(d)
    vs = Float64[]
    for i in 0:(nconf-1)
        c = joinpath(d, @sprintf("c%02d", i))
        mkpath(c)
        v = conformer_volume(c, () -> embed(smiles, seed + i), charge)
        if v === nothing
            println("FAIL ", name, " ", i)
        else
            push!(vs, v)
            println(name, " ", i, " ", v)
        end
        flush(stdout)
    end
    isempty(vs) && return nothing
    mu = sum(vs) / length(vs)
    sd = length(vs) > 1 ? sqrt(sum((x - mu)^2 for x in vs) / (length(vs) - 1)) : NaN
    p = results_path()
    mkpath(dirname(p))
    open(p, "a") do f
        write(
            f,
            string(name, "\t", length(vs), "\t", ff(2, mu), "\t", ff(2, sd), "\t",
                BUFFER, "\t", GRID, "\t", TOL, "\n"),
        )
    end
    println("RESULT ", name, " n=", length(vs), " mean=", ff(2, mu), " sd=", ff(2, sd))
    flush(stdout)
    return mu, sd
end

"""
    batch(path, tiers = String[]; nice = 0)

Runs the rows of a spec TSV (columns id, smiles, charge, nconf; a tier column filters
with `tiers`, any of them, none meaning every row) in file order, the RISM name being the
id. Sequential, resumable: an id already in results.tsv is skipped, so a stopped batch is
simply started again. A job that fails (no conformer finished, or an error) is reported
as `FAILED id` on stderr and the batch goes on. `nice` (1 to 19) lowers the priority of the
AmberTools programs, with `nice -n N` (`--nice`). Returns the ids that
failed.
"""
function batch(path, tiers = String[]; nice::Integer = 0)
    done = read_results()
    failed = String[]
    with(NICE => Int(nice)) do
        for r in read_tsv(path)
            (
                haskey(done, r["id"]) ||
                (!isempty(tiers) && !(get(r, "tier", nothing) in tiers))
            ) && continue
            println("run ", r["id"])
            ok = try
                run_molecule(r["id"], r["smiles"], parse(Int, r["nconf"]),
                    parse(Int, r["charge"])) !== nothing
            catch err
                println(stderr, "error in ", r["id"], ": ", sprint(showerror, err))
                false
            end
            ok || (println(stderr, "FAILED ", r["id"]); push!(failed, r["id"]))
        end
    end
    return failed
end

end

using .Rism
