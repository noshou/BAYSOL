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
executable and the `src` folder of tacoxDNA. In the packaged program `pytools` is the one
executable that holds the Python steps, and `python` and `tacoxdna` are empty.
"""
struct DesignTools
    python   :: String
    oxdna    :: String
    tacoxdna :: String
    pytools  :: Union{Nothing,String}
end

DesignTools(python, oxdna, tacoxdna) = DesignTools(python, oxdna, tacoxdna, nothing)

"The command of the converter `script` of tacoxDNA."
_converter(tools::DesignTools, script::AbstractString, args::Vector{String}) =
    tools.pytools === nothing ?
    `$(tools.python) $(joinpath(tools.tacoxdna, script)) $args` :
    `$(tools.pytools) tacoxdna $(splitext(script)[1]) $args`

"The command of the all-atom program."
_allAtom(tools::DesignTools, args::Vector{String}) =
    tools.pytools === nothing ? `$(tools.python) -c $_ALL_ATOM_PY $args` :
    `$(tools.pytools) allatom $args`

"""
    designTools() -> DesignTools

The programs of the design chain, from the environment variables `BAYSOL_DESIGN_PYTHON`,
`BAYSOL_OXDNA` and `BAYSOL_TACOXDNA`. The packaged program sets `BAYSOL_DESIGNTOOLS` and
`BAYSOL_OXDNA` only.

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
    pytools = get(ENV, "BAYSOL_DESIGNTOOLS", "")
    if !haskey(ENV, "BAYSOL_DESIGN_PYTHON") && isfile(pytools)
        return DesignTools("", named("BAYSOL_OXDNA", isfile), "", pytools)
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
Tiamat. A `.pdb` has no format here: BAYSOL reads it as a structure.

# Returns
`:cadnano`, `:scadnano`, `:cando`, `:rpoly`, `:vhelix`, `:tiamat`, `:lammps`, `:xyz`, or
`nothing`.

# Exceptions
- `SystemError`: a `.json` cannot be read.
"""
function designFormat(path::AbstractString)::Union{Symbol,Nothing}
    ext = lowercase(splitext(path)[2])
    ext in (".sc", ".scadnano") && return :scadnano
    ext == ".dnajson" && return :tiamat
    ext in (".lammps", ".lmp") && return :lammps
    ext == ".xyz" && return :xyz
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
    isDesignInput(path) -> Bool

Whether the file at `path` goes through the design chain: a design file
([`designFormat`](@ref)) or an oxDNA configuration (`OXDNA_CONF_EXTENSIONS`).

# Returns
The answer.

# Exceptions
- `SystemError`: a `.json` cannot be read.
"""
isDesignInput(path::AbstractString)::Bool =
    lowercase(splitext(path)[2]) in OXDNA_CONF_EXTENSIONS || designFormat(path) !== nothing

"""
    designTopology(conf) -> String

The topology of the oxDNA configuration `conf`: the `.top` file beside it with the same
name.

# Returns
The path.

# Exceptions
- `DesignError`: there is no such file.
"""
function designTopology(conf::AbstractString)::String
    top = splitext(conf)[1] * ".top"
    isfile(top) || throw(
        DesignError("$(basename(conf)) needs its topology $(basename(top)) beside it"),
    )
    return String(top)
end

"""
    designFrames(path) -> Int

The number of configurations of the design input `path`: a design file gives one.

# Returns
The number.

# Exceptions
- `DesignError`: an oxDNA file holds no configuration.
- `SystemError`: the file cannot be read.
"""
function designFrames(path::AbstractString)::Int
    lowercase(splitext(path)[2]) in OXDNA_CONF_EXTENSIONS || return 1
    n = count(startswith("t ="), eachline(path))
    n > 0 || throw(DesignError("no configuration in $(basename(path))"))
    return n
end

"""
The length of the first `scaf` list of the cadnano file text `text`: the number of bases
of a virtual helix.

# Returns
The length, or 0 when there is no such list.

# Exceptions
None.
"""
function _cadnanoLength(text::AbstractString)::Int
    at = findfirst("\"scaf\"", text)
    at === nothing && return 0
    depth, n = 0, 0
    for c in SubString(text, last(at) + 1)
        if c == '['
            depth += 1
            depth == 2 && (n += 1)
        elseif c == ']'
            depth -= 1
            depth == 0 && break
        end
    end
    return n
end

"""
The lattice of the cadnano file text `text`, `"sq"` or `"he"`. cadnano makes helices of a
multiple of 32 bases on the square lattice and of 21 on the honeycomb lattice. `lattice`
names it when it is not `"auto"`.

# Returns
The lattice.

# Exceptions
- `DesignError`: the length fits both lattices or neither.
"""
function _cadnanoLattice(text::AbstractString, lattice::AbstractString)::String
    lattice == "auto" || return String(lattice)
    n = _cadnanoLength(text)
    square, honeycomb = n > 0 && n % 32 == 0, n > 0 && n % 21 == 0
    square == honeycomb && throw(
        DesignError("set DESIGN_LATTICE to sq or he: $n bases do not show the lattice"),
    )
    return square ? "sq" : "he"
end

"""
The further arguments of the converter of `format` for the file `input`.

# Returns
The arguments.

# Exceptions
- `DesignError`: the lattice of a cadnano file is not clear.
- `SystemError`: the file cannot be read.
"""
function _formatArgs(
    format::Symbol,
    input::AbstractString,
    lattice::AbstractString,
)::Vector{String}
    format === :cadnano && return [_cadnanoLattice(read(input, String), lattice)]
    format === :pdb && return ["53"]
    format === :xyz && return ["--dsDNA", "--open"]
    if format === :tiamat
        rna = occursin(r"\"molecule\"\s*:\s*\"RNA\"", read(input, String))
        return ["--molecule=$(rna ? "RNA" : "DNA")", "--tiamat-version=2"]
    end
    return String[]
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
function _runStep(
    cmd::Cmd,
    dir::AbstractString,
    log::AbstractString;
    line::Function = text -> nothing,
)::Nothing
    path = joinpath(dir, log)
    ok = open(path, "w") do io
        out = Pipe()
        proc = run(pipeline(ignorestatus(Cmd(cmd; dir)); stdout = out, stderr = out);
            wait = false)
        close(out.in)
        try
            for text in eachline(out)
                println(io, text)
                line(text)
            end
            success(proc)
        finally
            process_running(proc) && kill(proc)
        end
    end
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
    _runStep(_converter(tools, script, [name; args]), dir, "convert.log")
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
    stage::Function = name -> nothing,
)::String
    endswith(cif, ".cif") || throw(DesignError("the output must be a .cif: $cif"))
    out = abspath(cif)
    mkpath(dirname(out))
    args = [
        abspath(top), abspath(conf), out, string(MINIMIZE_TOLERANCE),
        string(MINIMIZE_ITERATIONS), String(platform),
    ]
    cmd = _allAtom(tools, args)
    # `addHydrogens` opens a context of its own on the default platform.
    _runStep(
        addenv(cmd, "OPENMM_DEFAULT_PLATFORM" => platform),
        dirname(out),
        basename(out) * ".log";
        line = text -> startswith(text, "stage: ") && stage(chopprefix(text, "stage: ")),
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

"The tag of the files that the `inputs` and the `settings` of a design make."
_designTag(inputs::Vector{String}, settings::Vector{String}) =
    bytes2hex(sha256(_designManifest(inputs, settings)))[1:8]

"""
    buildDesign(tools, input, dir; topology, format, lattice, platform, temperature,
                salt, steps, report) -> Vector{String}

The all-atom mmCIF files of `input` in `dir`, one for each configuration.

With `topology`, `input` is an oxDNA configuration or trajectory, already simulated, so
oxDNA does not run again. Without it, `input` is a design file of `format`: it is
converted and relaxed. The files are `<stem>_<tag>_frame0001.cif` and so on, with the stem
of `input` and a tag of what made them (the input files, the settings and the program). An
existing file is reused, so an interrupted build continues at the first missing file.
`report` gets one line for each step, as `<stage>: <text>`. The first line is
`stages: ...` with the stages of this input, in order: `convert` and `relax` (oxDNA, a
design file only), `hydrogens`, `minimize` (OpenMM, each frame), `fit`.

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
    lattice::AbstractString = "auto",
    platform::AbstractString = "CPU",
    temperature::Real = RELAX_TEMPERATURE,
    salt::Real = RELAX_SALT,
    steps::Integer = RELAX_MD_STEPS,
    report::Function = line -> println("design: ", line),
)::Vector{String}
    topology === nothing && format === nothing &&
        throw(DesignError("name the design format of $input"))
    mkpath(dir)
    made = topology === nothing ? ["convert", "relax"] : String[]
    report("stages: " * join([made; "hydrogens"; "minimize"; "fit"], " "))
    stem = splitext(basename(input))[1]
    inputs = String[input]
    topology === nothing || push!(inputs, topology)
    args = format === nothing ? String[] : _formatArgs(format, input, lattice)
    settings = string.([
        format, args..., temperature, salt, RELAX_MIN_STEPS, steps,
        RELAX_BACKBONE_FORCE, MINIMIZE_TOLERANCE, MINIMIZE_ITERATIONS,
    ])
    tag = _designTag(inputs, settings)
    base = joinpath(dir, "$(stem)_$tag")
    top = topology === nothing ? base * "_relaxed.top" : String(topology)
    conf = topology === nothing ? base * "_relaxed.dat" : String(input)
    if topology === nothing && !(isfile(top) && isfile(conf))
        mktempdir(dir) do work
            report("convert: $(basename(input)) to oxDNA files")
            madeTop, made = convertDesign(tools, format, input, work; args)
            report("relax: oxDNA relaxation")
            relaxed = relaxDesign(
                tools, madeTop, made, joinpath(work, "relax"); temperature, salt, steps,
            )
            mv(madeTop, top; force = true)
            mv(relaxed, conf; force = true)
        end
    end
    frames = _splitFrames(conf)
    isempty(frames) && throw(DesignError("no configuration in $conf"))
    cifs = map(enumerate(frames)) do (i, frame)
        cif = base * "_frame" * lpad(i, 4, '0') * ".cif"
        isfile(cif) && return cif
        stage(name) = report("$name: frame $i of $(length(frames)) (OpenMM)")
        mktempdir(dir) do work
            one = joinpath(work, "frame.dat")
            write(one, frame)
            made = allAtomCif(
                tools, top, one, joinpath(work, "frame.cif"); platform, stage,
            )
            mv(made, cif; force = true)
        end
        return cif
    end
    report("fit: $(length(cifs)) structure(s) ready")
    return cifs
end
