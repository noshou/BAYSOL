# SPDX-License-Identifier: GPL-3.0-or-later

# The scaffold chain: scaffold file -> oxDNA files (tacoxDNA)
# -> relaxed configuration (oxDNA through oxpy) -> minimized
# atomistic mmCIF (OAT and OpenMM). Each step is a subprocess.

"""
Raised when a step of the scaffold chain cannot run or gives no usable output.
"""
struct ScaffoldError <: Exception
    msg::String
end
Base.showerror(io::IO, e::ScaffoldError) = print(io, "ScaffoldError: ", e.msg)

"""
The programs of the scaffold chain: a `python` with oxpy, OpenMM, OAT and numpy, and
the `src` folder of tacoxDNA. In the packaged program `pytools` is the one executable
that holds every step (`baysol-pytools`), and `python` and `tacoxdna` are empty.
"""
struct ScaffoldTools
    python   :: String
    tacoxdna :: String
    pytools  :: Union{Nothing,String}
end

ScaffoldTools(python, tacoxdna) = ScaffoldTools(python, tacoxdna, nothing)

"The command of the converter `script` of tacoxDNA."
_converter(tools::ScaffoldTools, script::AbstractString, args::Vector{String}) =
    tools.pytools === nothing ?
    `$(tools.python) $(joinpath(tools.tacoxdna, script)) $args` :
    `$(tools.pytools) tacoxdna $(splitext(script)[1]) $args`

"The command of the oxDNA step: oxpy runs the oxDNA input file `input`."
_oxdnaCommand(tools::ScaffoldTools, input::AbstractString) =
    tools.pytools === nothing ? `$(tools.python) -c $_OXDNA_PY $input` :
    `$(tools.pytools) oxdna $input`

"The command of the ox2cif program."
_ox2cifCommand(tools::ScaffoldTools, args::Vector{String}) =
    tools.pytools === nothing ? `$(tools.python) -c $_OX2CIF_PY $args` :
    `$(tools.pytools) ox2cif $args`

"""
    scaffoldTools() -> ScaffoldTools

The programs of the scaffold chain, from the environment variables `BAYSOL_SCAFFOLD_PYTHON`
and `BAYSOL_TACOXDNA`. The packaged program sets `BAYSOL_PYTOOLS` only.

# Returns
The programs.

# Exceptions
- `ScaffoldError`: a variable is unset or names nothing.
"""
function scaffoldTools()::ScaffoldTools
    named(name, exists) = begin
        path = get(ENV, name, "")
        exists(path) || throw(ScaffoldError("set $name to an existing path"))
        String(path)
    end
    pytools = get(ENV, "BAYSOL_PYTOOLS", "")
    if !haskey(ENV, "BAYSOL_SCAFFOLD_PYTHON") && isfile(pytools)
        return ScaffoldTools("", "", pytools)
    end
    return ScaffoldTools(
        named("BAYSOL_SCAFFOLD_PYTHON", isfile),
        named("BAYSOL_TACOXDNA", isdir),
    )
end

"The tacoxDNA script of each scaffold format."
const _SCAFFOLD_SCRIPTS = Dict(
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
    _scaffoldJson(path[, key]) -> Union{JSON3.Object,Nothing}

The JSON object in the file at `path`. A `ScaffoldError` names the file when the text is not
JSON or its top level is not an object. With `key`, `nothing` when the object has no list
of that name.
"""
function _scaffoldJson(path::AbstractString)
    object = try
        JSON3.read(read(path, String))
    catch err
        err isa SystemError && rethrow()
        throw(ScaffoldError("$(basename(path)) is not valid JSON"))
    end
    object isa JSON3.Object || throw(
        ScaffoldError(
            "$(basename(path)) is not a scaffold file: its top level is not an object",
        ),
    )
    return object
end

function _scaffoldJson(path::AbstractString, key::AbstractString)
    object = _scaffoldJson(path)
    return _hasList(object, key) ? object : nothing
end

_hasList(object, key::AbstractString) = get(object, Symbol(key), nothing) isa JSON3.Array

"""
    scaffoldFormat(path) -> Union{Symbol,Nothing}

The scaffold format of the file at `path`, from its extension. A `.json` is told apart by
its content: cadnano has a `vstrands` list and scadnano has a `helices` list. A `.sc`,
`.scadnano`, `.dnajson` or `.json` file is read as JSON first, so a file that is not JSON,
not an object, or neither of the two fails here, with its name in the message. A `.pdb`
has no format here: BAYSOL reads it as a structure.

# Returns
`:cadnano`, `:scadnano`, `:cando`, `:rpoly`, `:vhelix`, `:tiamat`, `:lammps`, `:xyz`, or
`nothing`.

# Exceptions
- `SystemError`: a JSON file cannot be read.
- `ScaffoldError`: a JSON file is not valid, or is not a scaffold file.
"""
function scaffoldFormat(path::AbstractString)::Union{Symbol,Nothing}
    ext = lowercase(splitext(path)[2])
    if ext in (".sc", ".scadnano")
        _scaffoldJson(path, "helices") === nothing &&
            throw(
                ScaffoldError(
                    "$(basename(path)) is not a scadnano file: it has no `helices` list",
                ),
            )
        return :scadnano
    end
    if ext == ".dnajson"
        _scaffoldJson(path)
        return :tiamat
    end
    ext in (".lammps", ".lmp") && return :lammps
    ext == ".xyz" && return :xyz
    ext == ".cndo" && return :cando
    ext == ".rpoly" && return :rpoly
    ext == ".ma" && return :vhelix
    ext == ".json" || return nothing
    object = _scaffoldJson(path)
    _hasList(object, "vstrands") && return :cadnano
    _hasList(object, "helices") && return :scadnano
    throw(
        ScaffoldError(
            "$(basename(path)) is not a scaffold file: a cadnano file has a `vstrands` " *
            "list and a scadnano file has a `helices` list",
        ),
    )
end

"""
    isScaffoldInput(path) -> Bool

Whether the file at `path` goes through the scaffold chain: a scaffold file
([`scaffoldFormat`](@ref)) or an oxDNA configuration (`OXDNA_CONF_EXTENSIONS`).

# Returns
The answer.

# Exceptions
- `SystemError`: a `.json` cannot be read.
"""
isScaffoldInput(path::AbstractString)::Bool =
    lowercase(splitext(path)[2]) in OXDNA_CONF_EXTENSIONS ||
    scaffoldFormat(path) !== nothing

"""
    scaffoldTopology(conf) -> String

The topology of the oxDNA configuration `conf`: the `.top` file beside it with the same
name.

# Returns
The path.

# Exceptions
- `ScaffoldError`: there is no such file.
"""
function scaffoldTopology(conf::AbstractString)::String
    top = splitext(conf)[1] * ".top"
    isfile(top) || throw(
        ScaffoldError("$(basename(conf)) needs its topology $(basename(top)) beside it"),
    )
    return String(top)
end

"""
    scaffoldFrames(path) -> Int

The number of configurations of the scaffold input `path`: a scaffold file gives one.

# Returns
The number.

# Exceptions
- `ScaffoldError`: an oxDNA file holds no configuration.
- `SystemError`: the file cannot be read.
"""
function scaffoldFrames(path::AbstractString)::Int
    lowercase(splitext(path)[2]) in OXDNA_CONF_EXTENSIONS || return 1
    n = count(startswith("t ="), eachline(path))
    n > 0 || throw(ScaffoldError("no configuration in $(basename(path))"))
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
- `ScaffoldError`: the length fits both lattices or neither.
"""
function _cadnanoLattice(text::AbstractString, lattice::AbstractString)::String
    lattice == "auto" || return String(lattice)
    n = _cadnanoLength(text)
    square, honeycomb = n > 0 && n % 32 == 0, n > 0 && n % 21 == 0
    square == honeycomb && throw(
        ScaffoldError("set CADNANO_LATTICE to sq or he: $n bases do not show the lattice"),
    )
    return square ? "sq" : "he"
end

"""
The further arguments of the converter of `format` for the file `input`.

# Returns
The arguments.

# Exceptions
- `ScaffoldError`: the lattice of a cadnano file is not clear.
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
    format === :tiamat &&
        return ["--molecule=$(_tiamatMolecule(input))", "--tiamat-version=2"]
    return String[]
end

"""
The molecule class of the Tiamat file `input`: `"RNA"` when a base says so, else `"DNA"`.

# Returns
`"DNA"` or `"RNA"`.

# Exceptions
- `SystemError`: the file cannot be read.
"""
_tiamatMolecule(input::AbstractString)::String =
    occursin(r"\"molecule\"\s*:\s*\"RNA\"", read(input, String)) ? "RNA" : "DNA"

"""
Writes every `U` base of the topology `top` as `T`. A Tiamat DNA design may label bases
Uracil, which tacoxDNA writes as `U`: the oxDNA step and the atomistic step would then take
the design for a DNA/RNA hybrid. oxDNA reads `U` as `T`.

# Returns
Nothing.

# Exceptions
- `SystemError`: the file cannot be read or written.
"""
function _uracilToThymine(top::AbstractString)::Nothing
    lines = readlines(top; keep = true)
    for i in 2:length(lines)
        lines[i] = replace(lines[i], r"^(\d+) U " => s"\1 T ")
    end
    write(top, join(lines))
    return nothing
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
- `ScaffoldError`: the program fails. The message holds the last lines of the log.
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
    throw(ScaffoldError("$(first(cmd.exec)) failed:\n    $tail"))
end

"""
    convertScaffold(tools, format, input, dir; args) -> (top, conf)

Convert the scaffold `input` to oxDNA files in `dir` with tacoxDNA. `args` are the further
arguments of the converter, for cadnano the lattice type (`"sq"` or `"he"`).

# Returns
The paths of the topology and the configuration.

# Exceptions
- `ScaffoldError`: unknown `format`, or the converter gives no files.
"""
function convertScaffold(
    tools::ScaffoldTools,
    format::Symbol,
    input::AbstractString,
    dir::AbstractString;
    args::Vector{String} = String[],
)::Tuple{String,String}
    script = get(_SCAFFOLD_SCRIPTS, format, nothing)
    script === nothing && throw(ScaffoldError("unknown scaffold format :$format"))
    mkpath(dir)
    name = basename(input)
    cp(input, joinpath(dir, name); force = true)
    before = Set(readdir(dir))
    _runStep(_converter(tools, script, [name; args]), dir, "convert.log")
    made = filter(f -> !(f in before), readdir(dir))
    find(exts) = findfirst(f -> any(e -> endswith(f, e), exts), made)
    top, conf = find((".top",)), find((".oxdna", ".dat", ".conf", ".oxdna.conf"))
    (top === nothing || conf === nothing) &&
        throw(ScaffoldError("$script gave no topology and configuration"))
    return joinpath(dir, made[top]), joinpath(dir, made[conf])
end

"""
    relaxScaffold(tools, top, conf, dir; temperature, salt, steps) -> String

Relax the configuration `conf` in oxDNA: a minimization, then molecular dynamics with a
bounded backbone force. `steps` is the length of the molecular dynamics.

# Returns
The path of the relaxed configuration.

# Exceptions
- `ScaffoldError`: oxDNA fails.
"""
function relaxScaffold(
    tools::ScaffoldTools,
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
        _runStep(_oxdnaCommand(tools, input), dir, "$kind.log")
        isfile(out) || throw(ScaffoldError("oxDNA wrote no configuration"))
        start = out
    end
    return start
end

"""
    ox2cif(tools, top, conf, cif; platform, threads, iterations) -> String

Write the minimized atomistic mmCIF of the oxDNA configuration `conf` to `cif`.
`platform` is the OpenMM platform: `"auto"` (OpenCL when a context opens on it, else CPU),
`"OpenCL"`, `"CPU"` or `"CUDA"`. `threads` is the number of CPU threads of OpenMM
(`OPENMM_CPU_THREADS`): 0 is automatic, the CPU threads minus one (at least 1); with 1 the
same input gives the same file on every run, with more it does not. A GPU platform
ignores it. `iterations` caps the energy minimization.

# Returns
`cif`.

# Exceptions
- `ScaffoldError`: `cif` does not end in `.cif`, or the step fails.
"""
function ox2cif(
    tools::ScaffoldTools,
    top::AbstractString,
    conf::AbstractString,
    cif::AbstractString;
    platform::AbstractString = "auto",
    threads::Integer = 0,
    iterations::Integer = MINIMIZE_ITERATIONS,
    stage::Function = name -> nothing,
)::String
    threads >= 0 || throw(ScaffoldError("threads must not be negative: $threads"))
    endswith(cif, ".cif") || throw(ScaffoldError("the output must be a .cif: $cif"))
    out = abspath(cif)
    mkpath(dirname(out))
    args = [
        abspath(top), abspath(conf), out, string(MINIMIZE_TOLERANCE),
        string(iterations), String(platform),
    ]
    cmd = _ox2cifCommand(tools, args)
    _retryNaN() do
        _runStep(
            addenv(cmd, "OPENMM_CPU_THREADS" => string(_cpuThreads(threads))),
            dirname(out),
            basename(out) * ".log";
            line = text ->
                startswith(text, "stage: ") && stage(chopprefix(text, "stage: ")),
        )
    end
    isfile(out) || throw(ScaffoldError("no mmCIF was written"))
    return out
end

"""
Runs `step`, and runs it again when it fails because OpenMM got a NaN coordinate, up to
[`OX2CIF_ATTEMPTS`](@ref) runs in total. OpenMM does this now and then for a structure that
passes on the next run. Any other error is thrown at once.
"""
function _retryNaN(step::Function)
    for attempt in 1:OX2CIF_ATTEMPTS
        try
            return step()
        catch err
            nan =
                err isa ScaffoldError &&
                occursin("coordinate is NaN", sprint(showerror, err))
            (nan && attempt < OX2CIF_ATTEMPTS) || rethrow()
        end
    end
end

"""
The CPU threads that OpenMM gets: `threads`, or for 0 the CPU threads minus one, so that
one core stays free, and at least 1.
"""
_cpuThreads(threads::Integer)::Int =
    threads == 0 ? max(1, Sys.CPU_THREADS - 1) : Int(threads)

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
What the atomistic files of a scaffold depend on, as JSON: the hashes of the input files,
the settings and the program of the ox2cif step. Equal texts give equal files.

# Returns
The text.

# Exceptions
- `SystemError`: an input cannot be read.
"""
function _scaffoldManifest(
    inputs::Vector{String},
    settings::Vector{String},
)::String
    quoted(values) = join(("\"" * escape_string(v) * "\"" for v in values), ", ")
    hashes = [bytes2hex(open(sha256, path)) for path in inputs]
    program = bytes2hex(sha256(_OX2CIF_PY))
    return """
    {"inputs": [$(quoted(hashes))],
     "settings": [$(quoted(settings))],
     "ox2cif": "$program"}
    """
end

"The tag of the files that the `inputs` and the `settings` of a scaffold make."
_scaffoldTag(inputs::Vector{String}, settings::Vector{String}) =
    bytes2hex(sha256(_scaffoldManifest(inputs, settings)))[1:8]

"""
    buildScaffold(tools, input, dir; topology, format, lattice, platform, threads,
                temperature, salt, steps, iterations, report) -> Vector{String}

The atomistic mmCIF files of `input` in `dir`, one for each configuration.

With `topology`, `input` is an oxDNA configuration or trajectory, already simulated, so
oxDNA does not run again. Without it, `input` is a scaffold file of `format`: it is
converted and relaxed. The files are `<stem>_<tag>_frame0001.cif` and so on, with the stem
of `input` and a tag of what made them (the input files, the settings and the program). An
existing file is reused, so an interrupted build continues at the first missing file.
`report` gets one line for each step, as `<stage>: <text>`. The first line is
`stages: ...` with the stages of this input, in order: `convert` and `relax` (oxDNA, a
scaffold file only), `hydrogens`, `minimize` (OpenMM, each frame), `fit`.

# Returns
The paths, in the order of the frames.

# Exceptions
- `ScaffoldError`: no known format, no frame, or a step fails.
"""
function buildScaffold(
    tools::ScaffoldTools,
    input::AbstractString,
    dir::AbstractString;
    topology::Union{Nothing,AbstractString} = nothing,
    format::Union{Nothing,Symbol} = topology === nothing ? scaffoldFormat(input) : nothing,
    lattice::AbstractString = "auto",
    platform::AbstractString = "auto",
    threads::Integer = 0,
    temperature::Real = RELAX_TEMPERATURE,
    salt::Real = RELAX_SALT,
    steps::Integer = RELAX_MD_STEPS,
    iterations::Integer = MINIMIZE_ITERATIONS,
    report::Function = line -> println("scaffold: ", line),
)::Vector{String}
    topology === nothing && format === nothing &&
        throw(ScaffoldError("name the scaffold format of $input"))
    mkpath(dir)
    made = topology === nothing ? ["convert", "relax"] : String[]
    report("stages: " * join([made; "hydrogens"; "minimize"; "fit"], " "))
    stem = splitext(basename(input))[1]
    inputs = String[input]
    topology === nothing || push!(inputs, topology)
    args = format === nothing ? String[] : _formatArgs(format, input, lattice)
    settings = string.([
        format, args..., temperature, salt, RELAX_MIN_STEPS, steps,
        RELAX_BACKBONE_FORCE, MINIMIZE_TOLERANCE, iterations,
    ])
    tag = _scaffoldTag(inputs, settings)
    base = joinpath(dir, "$(stem)_$tag")
    top = topology === nothing ? base * "_relaxed.top" : String(topology)
    conf = topology === nothing ? base * "_relaxed.dat" : String(input)
    if topology === nothing && !(isfile(top) && isfile(conf))
        mktempdir(dir) do work
            report("convert: $(basename(input)) to oxDNA files")
            madeTop, made = convertScaffold(tools, format, input, work; args)
            report("relax: oxDNA relaxation")
            format === :tiamat && _tiamatMolecule(input) == "DNA" &&
                _uracilToThymine(madeTop)
            relaxed = relaxScaffold(
                tools, madeTop, made, joinpath(work, "relax"); temperature, salt, steps,
            )
            mv(madeTop, top; force = true)
            mv(relaxed, conf; force = true)
        end
    end
    frames = _splitFrames(conf)
    isempty(frames) && throw(ScaffoldError("no configuration in $conf"))
    cifs = map(enumerate(frames)) do (i, frame)
        cif = base * "_frame" * lpad(i, 4, '0') * ".cif"
        isfile(cif) && return cif
        stage(name) = report("$name: frame $i of $(length(frames)) (OpenMM)")
        mktempdir(dir) do work
            one = joinpath(work, "frame.dat")
            write(one, frame)
            made = ox2cif(
                tools, top, one, joinpath(work, "frame.cif"); platform, threads,
                iterations, stage,
            )
            mv(made, cif; force = true)
        end
        return cif
    end
    report("fit: $(length(cifs)) structure(s) ready")
    return cifs
end
