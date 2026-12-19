# SPDX-License-Identifier: GPL-3.0-or-later

# The design chain: design file -> oxDNA files (tacoxDNA) -> relaxed configuration (oxDNA)
# -> minimized all-atom mmCIF (OAT and OpenMM). Each step is a subprocess.

"""
Raised when a step of the design chain cannot run or gives no usable output.
"""
struct DesignError <: Exception
    msg::String
end
Base.showerror(io::IO, e::DesignError) = print(io, "DesignError: ", e.msg)

"""
The programs of the design chain: a `python` with OpenMM, OAT and numpy, the `oxdna`
executable and the `src` folder of tacoxDNA.
"""
struct DesignTools
    python   :: String
    oxdna    :: String
    tacoxdna :: String
end

"""
    designTools() -> DesignTools

The programs of the design chain, from the environment variables `BAYSOL_DESIGN_PYTHON`,
`BAYSOL_OXDNA` and `BAYSOL_TACOXDNA`.

# Returns
The programs.

# Exceptions
- `DesignError`: a variable is unset or names nothing.
"""
function designTools()::DesignTools
    named(name, exists) = begin
        path = get(ENV, name, "")
        exists(path) || throw(DesignError("set $name to an existing path"))
        String(path)
    end
    return DesignTools(
        named("BAYSOL_DESIGN_PYTHON", isfile),
        named("BAYSOL_OXDNA", isfile),
        named("BAYSOL_TACOXDNA", isdir),
    )
end

"The tacoxDNA script of each design format."
const _DESIGN_SCRIPTS = Dict(
    :cadnano => "cadnano_oxDNA.py",
    :scadnano => "scadnano_oxDNA.py",
    :cando => "CanDo_oxDNA.py",
    :rpoly => "rpoly_oxDNA.py",
    :vhelix => "vHelix_oxDNA.py",
    :tiamat => "Tiamat_oxDNA.py",
    :pdb => "PDB_oxDNA.py",
    :lammps => "LAMMPS_oxDNA.py",
    :xyz => "XYZ_oxDNA.py",
)

"""
    designFormat(path) -> Union{Symbol,Nothing}

The design format of the file at `path`, from its extension. A `.json` is told apart by
its content: cadnano has `vstrands`, scadnano has `helices`, and any other is taken as
Tiamat. LAMMPS and XYZ files and a `.pdb` have no format here: the caller names them.

# Returns
`:cadnano`, `:scadnano`, `:cando`, `:rpoly`, `:vhelix`, `:tiamat`, or `nothing`.

# Exceptions
- `SystemError`: a `.json` cannot be read.
"""
function designFormat(path::AbstractString)::Union{Symbol,Nothing}
    ext = lowercase(splitext(path)[2])
    ext == ".sc" && return :scadnano
    ext == ".cndo" && return :cando
    ext == ".rpoly" && return :rpoly
    ext == ".ma" && return :vhelix
    ext == ".json" || return nothing
    text = read(path, String)
    occursin("\"vstrands\"", text) && return :cadnano
    occursin("\"helices\"", text) && return :scadnano
    return :tiamat
end

"""
The oxDNA interaction of the topology at `top`, from its base letters: `T` only is DNA,
`U` only is RNA, and both is a DNA/RNA hybrid.

# Returns
`"DNA2"`, `"RNA2"` or `"NA"`.

# Exceptions
- `SystemError`: the file cannot be read.
"""
function _interaction(top::AbstractString)::String
    lines = Iterators.drop(eachline(top), 1)
    letters = Set{Char}()
    for line in lines, token in split(line)
        occursin(r"^[ACGTU]+$", token) && union!(letters, token)
    end
    'U' in letters || return "DNA2"
    return 'T' in letters ? "NA" : "RNA2"
end

"""
The oxDNA input file of one relaxation step. `kind` is `:min` (minimization) or `:md`
(molecular dynamics). `conf` is the start configuration and `last` the one it writes.

# Returns
The text.

# Exceptions
None.
"""
function _relaxInput(
    kind::Symbol,
    top::AbstractString,
    conf::AbstractString,
    last::AbstractString;
    interaction::AbstractString,
    temperature::Real = RELAX_TEMPERATURE,
    salt::Real = RELAX_SALT,
    steps::Integer = kind === :min ? RELAX_MIN_STEPS : RELAX_MD_STEPS,
)::String
    lines = [
        "backend = CPU",
        "sim_type = $(kind === :min ? "min" : "MD")",
        "interaction_type = $interaction",
        "salt_concentration = $salt",
        "T = $(temperature)C",
        "steps = $steps",
        "dt = 0.005",
        "verlet_skin = 0.15",
        "max_backbone_force = $RELAX_BACKBONE_FORCE",
        "topology = $top",
        "conf_file = $conf",
        "lastconf_file = $last",
        "trajectory_file = trajectory_$kind.dat",
        "energy_file = energy_$kind.dat",
        "print_conf_interval = $steps",
        "print_energy_every = $(max(1, steps ÷ 100))",
        "time_scale = linear",
        "restart_step_counter = 1",
        "refresh_vel = 1",
    ]
    kind === :md && append!(lines, ["thermostat = langevin", "diff_coeff = 2.5"])
    return join(lines, "\n") * "\n"
end

"""
Run `cmd` in `dir` with both outputs in `dir/log`.

# Returns
Nothing.

# Exceptions
- `DesignError`: the program fails. The message holds the last lines of the log.
"""
function _runStep(cmd::Cmd, dir::AbstractString, log::AbstractString)::Nothing
    path = joinpath(dir, log)
    ok = success(pipeline(ignorestatus(Cmd(cmd; dir)); stdout = path, stderr = path))
    ok && return nothing
    tail = join(last(readlines(path), 8), "\n    ")
    throw(DesignError("$(first(cmd.exec)) failed:\n    $tail"))
end

"""
    convertDesign(tools, format, input, dir; args) -> (top, conf)

Convert the design `input` to oxDNA files in `dir` with tacoxDNA. `args` are the further
arguments of the converter, for cadnano the lattice type (`"sq"` or `"he"`).

# Returns
The paths of the topology and the configuration.

# Exceptions
- `DesignError`: unknown `format`, or the converter gives no files.
"""
function convertDesign(
    tools::DesignTools,
    format::Symbol,
    input::AbstractString,
    dir::AbstractString;
    args::Vector{String} = String[],
)::Tuple{String,String}
    script = get(_DESIGN_SCRIPTS, format, nothing)
    script === nothing && throw(DesignError("unknown design format :$format"))
    mkpath(dir)
    name = basename(input)
    cp(input, joinpath(dir, name); force = true)
    before = Set(readdir(dir))
    path = joinpath(tools.tacoxdna, script)
    _runStep(`$(tools.python) $path $name $args`, dir, "convert.log")
    made = filter(f -> !(f in before), readdir(dir))
    find(exts) = findfirst(f -> any(e -> endswith(f, e), exts), made)
    top, conf = find((".top",)), find((".oxdna", ".dat", ".conf", ".oxdna.conf"))
    (top === nothing || conf === nothing) &&
        throw(DesignError("$script gave no topology and configuration"))
    return joinpath(dir, made[top]), joinpath(dir, made[conf])
end

"""
    relaxDesign(tools, top, conf, dir; temperature, salt, steps) -> String

Relax the configuration `conf` in oxDNA: a minimization, then molecular dynamics with a
bounded backbone force. `steps` is the length of the molecular dynamics.

# Returns
The path of the relaxed configuration.

# Exceptions
- `DesignError`: oxDNA fails.
"""
function relaxDesign(
    tools::DesignTools,
    top::AbstractString,
    conf::AbstractString,
    dir::AbstractString;
    temperature::Real = RELAX_TEMPERATURE,
    salt::Real = RELAX_SALT,
    steps::Integer = RELAX_MD_STEPS,
)::String
    mkpath(dir)
    interaction = _interaction(top)
    start = abspath(conf)
    for kind in (:min, :md)
        out = joinpath(abspath(dir), "relaxed_$kind.dat")
        input = "input_$kind"
        write(
            joinpath(dir, input),
            _relaxInput(
                kind, abspath(top), start, out; interaction, temperature, salt,
                steps = kind === :min ? RELAX_MIN_STEPS : steps,
            ),
        )
        _runStep(`$(tools.oxdna) $input`, dir, "$kind.log")
        isfile(out) || throw(DesignError("oxDNA wrote no configuration"))
        start = out
    end
    return start
end

"""
The Python program of the all-atom step: OAT writes the all-atom PDB of one configuration,
OpenMM adds the hydrogens, minimizes with AMBER14 and implicit solvent, and writes mmCIF.
Arguments: topology, configuration, output `.cif`, tolerance, iterations, platform. The
5' end of a linear strand keeps no phosphate, as the AMBER 5' residues have none. A
circular strand is closed with a bond.
"""
const _ALL_ATOM_PY = raw"""
import io, re, sys
import openmm as mm
from openmm import app
from oxDNA_analysis_tools.UTILS import RyeReader as rye
from oxDNA_analysis_tools import oxDNA_PDB as oat

top, conf, out, tolerance, iterations, platform = sys.argv[1:]
old = "->" not in open(top).readline()
system = rye.strand_describe(top)[0]
info = rye.describe(top, conf)
frame = rye.inbox(rye.get_confs(info[0], info[1], 0, 1)[0], center=True)
base = out[:-4]
oat.oxDNA_PDB(frame, system, base, reverse=old, format="pdb")

# The strands of the PDB file are in the order of the strands of the topology. A circular
# strand keeps each phosphate and gets one bond more below.
circular = [strand.is_circular() for strand in system.strands]
lines, first, strand = [], None, 0
for line in open(base + ".pdb").read().split("\n"):
    if line.startswith("ATOM"):
        name = re.sub(r"^R?(D?[ACGTU])[35]$", r"\1", line[17:20].strip())
        line = line[:17] + name.rjust(3) + line[20:]
        residue = line[21:27]
        first = first or residue
        at_start = residue == first and not circular[strand]
        if at_start and line[12:16].strip() in ("P", "OP1", "OP2"):
            continue
    elif line.startswith("TER"):
        first, strand = None, strand + 1
    lines.append(line)
open(base + ".pdb", "w").write("\n".join(lines) + "\n")

pdb = app.PDBFile(base + ".pdb")
field = app.ForceField("amber14/DNA.OL15.xml", "amber14/RNA.OL3.xml", "implicit/obc2.xml")
model = app.Modeller(pdb.topology, pdb.positions)
# OpenMM gives the first and last residue of a chain the hydrogens of an end (HO5', HO3'),
# also in a ring. Those two get the hydrogens of an inner residue instead.
app.Modeller._loadStandardHydrogenDefinitions()
variants = [None] * model.topology.getNumResidues()
chains = list(model.topology.chains())
if len(chains) != len(circular):
    sys.exit(f"{len(circular)} strands gave {len(chains)} chains")
for chain, ring in zip(chains, circular):
    if not ring:
        continue
    # The residues are in 5' to 3' order: OpenMM makes its bonds along the chain so.
    ends = list(chain.residues())
    phosphorus = next(a for a in ends[0].atoms() if a.name == "P")
    oxygen = next(a for a in ends[-1].atoms() if a.name == "O3'")
    model.topology.addBond(phosphorus, oxygen)
    for end in (ends[0], ends[-1]):
        variants[end.index] = [
            (h.name, h.parent)
            for h in app.Modeller._residueHydrogens[end.name].hydrogens
            if h.terminal is None]
model.delete([a for a in model.topology.atoms() if a.element is app.element.hydrogen])
model.addHydrogens(field, variants=variants)
built = field.createSystem(model.topology, nonbondedMethod=app.NoCutoff)
context = mm.Context(built, mm.VerletIntegrator(0.001),
                     mm.Platform.getPlatformByName(platform))
context.setPositions(model.positions)
mm.LocalEnergyMinimizer.minimize(context, float(tolerance), int(iterations))
positions = context.getState(getPositions=True).getPositions()
text = io.StringIO()
app.PDBxFile.writeFile(model.topology, positions, text)
# OpenMM writes names such as C5' with no quotes, and mmCIF readers reject that.
quoted = re.compile(r'''(?<=\s)([^\s"]+'[^\s"]*)(?=\s)''')
rows = [quoted.sub(r'"\1"', row) if row.startswith(("ATOM", "HETATM")) else row
        for row in text.getvalue().split("\n")]
open(out, "w").write("\n".join(rows))
"""

"""
    allAtomCif(tools, top, conf, cif; platform) -> String

Write the minimized all-atom mmCIF of the oxDNA configuration `conf` to `cif`.
`platform` is the OpenMM platform, for example `"CPU"`, `"OpenCL"` or `"CUDA"`.

# Returns
`cif`.

# Exceptions
- `DesignError`: `cif` does not end in `.cif`, or the step fails.
"""
function allAtomCif(
    tools::DesignTools,
    top::AbstractString,
    conf::AbstractString,
    cif::AbstractString;
    platform::AbstractString = "CPU",
)::String
    endswith(cif, ".cif") || throw(DesignError("the output must be a .cif: $cif"))
    out = abspath(cif)
    mkpath(dirname(out))
    files = [abspath(top), abspath(conf), out]
    # Not one list for the two limits: Julia would make the iterations a float.
    tolerance, iterations = MINIMIZE_TOLERANCE, MINIMIZE_ITERATIONS
    cmd = `$(tools.python) -c $_ALL_ATOM_PY $files $tolerance $iterations $platform`
    # `addHydrogens` opens a context of its own on the default platform.
    _runStep(
        addenv(cmd, "OPENMM_DEFAULT_PLATFORM" => platform),
        dirname(out),
        basename(out) * ".log",
    )
    isfile(out) || throw(DesignError("no mmCIF was written"))
    return out
end

"""
The configurations of the oxDNA file at `conf`, one text for each. A frame starts at a
line `t = ...`.

# Returns
The texts, empty when the file holds no frame.

# Exceptions
- `SystemError`: the file cannot be read.
"""
function _splitFrames(conf::AbstractString)::Vector{String}
    frames = String[]
    current = IOBuffer()
    for line in eachline(conf; keep = true)
        if startswith(line, "t =") && position(current) > 0
            push!(frames, String(take!(current)))
        end
        (position(current) > 0 || startswith(line, "t =")) && write(current, line)
    end
    position(current) > 0 && push!(frames, String(take!(current)))
    return frames
end

"""
What the all-atom files of a design depend on, as JSON: the hashes of the input files,
the settings and the program of the all-atom step. Equal texts give equal files.

# Returns
The text.

# Exceptions
- `SystemError`: an input cannot be read.
"""
function _designManifest(
    inputs::Vector{String},
    settings::Vector{String},
)::String
    quoted(values) = join(("\"" * escape_string(v) * "\"" for v in values), ", ")
    hashes = [bytes2hex(open(sha256, path)) for path in inputs]
    program = bytes2hex(sha256(_ALL_ATOM_PY))
    return """
    {"inputs": [$(quoted(hashes))],
     "settings": [$(quoted(settings))],
     "allAtom": "$program"}
    """
end

"""
    buildDesign(tools, input, dir; topology, format, args, platform,
                temperature, salt) -> Vector{String}

The all-atom mmCIF files of `input` in `dir`, one for each configuration.

With `topology`, `input` is an oxDNA configuration or trajectory, already simulated, so
oxDNA does not run again. Without it, `input` is a design file of `format`: it is
converted and relaxed. The files are `<stem>_frame0001.cif` and so on, with the stem of
`input`, and `<stem>_design.json` records what made them. A file is reused only when that
record is equal, so an interrupted build continues at the first missing file.

# Returns
The paths, in the order of the frames.

# Exceptions
- `DesignError`: no known format, no frame, or a step fails.
"""
function buildDesign(
    tools::DesignTools,
    input::AbstractString,
    dir::AbstractString;
    topology::Union{Nothing,AbstractString} = nothing,
    format::Union{Nothing,Symbol} = topology === nothing ? designFormat(input) : nothing,
    args::Vector{String} = String[],
    platform::AbstractString = "CPU",
    temperature::Real = RELAX_TEMPERATURE,
    salt::Real = RELAX_SALT,
)::Vector{String}
    topology === nothing && format === nothing &&
        throw(DesignError("name the design format of $input"))
    mkpath(dir)
    stem = splitext(basename(input))[1]
    inputs = String[input]
    topology === nothing || push!(inputs, topology)
    settings = string.([
        format, args..., temperature, salt, RELAX_MIN_STEPS, RELAX_MD_STEPS,
        RELAX_BACKBONE_FORCE, MINIMIZE_TOLERANCE, MINIMIZE_ITERATIONS,
    ])
    manifest = _designManifest(inputs, settings)
    record = joinpath(dir, stem * "_design.json")
    same = isfile(record) && read(record, String) == manifest
    top = topology === nothing ? joinpath(dir, stem * "_relaxed.top") : String(topology)
    conf = topology === nothing ? joinpath(dir, stem * "_relaxed.dat") : String(input)
    if topology === nothing && !(same && isfile(top) && isfile(conf))
        # The old all-atom files belong to the old record: write the new one first.
        write(record, manifest)
        same = false
        mktempdir(dir) do work
            madeTop, made = convertDesign(tools, format, input, work; args)
            relaxed = relaxDesign(
                tools, madeTop, made, joinpath(work, "relax"); temperature, salt,
            )
            mv(madeTop, top; force = true)
            mv(relaxed, conf; force = true)
        end
    end
    frames = _splitFrames(conf)
    isempty(frames) && throw(DesignError("no configuration in $conf"))
    write(record, manifest)
    return map(enumerate(frames)) do (i, frame)
        cif = joinpath(dir, stem * "_frame" * lpad(i, 4, '0') * ".cif")
        same && isfile(cif) && return cif
        rm(cif; force = true)
        mktempdir(dir) do work
            one = joinpath(work, "frame.dat")
            write(one, frame)
            made = allAtomCif(tools, top, one, joinpath(work, "frame.cif"); platform)
            mv(made, cif; force = true)
        end
        return cif
    end
end
