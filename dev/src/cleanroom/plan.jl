# SPDX-License-Identifier: LGPL-3.0-or-later

# The plan: the runs this host can make, the skip reasons, the printed plan.

"""
One planned run: `kind` is :wsl, :musl, :userns,
:sandbox, :runner, :macos or :skip; `skip` the reason.
"""
struct Run
    target::String
    kind::Symbol
    skip::String
    installer::String
end

"One command of a scenario: `user` runs `script` (sh); `check(code, text)` gives
`(ok, detail)`; a nonempty `skip` says why it does not run."
struct Step
    name::String
    user::String
    script::String
    check::Function
    skip::String
end

"The outcome of a step: `status` is :ok, :fail or :skipped."
struct Result
    name::String
    status::Symbol
    detail::String
    seconds::Float64
end

const USERNS_SKIP =
    "needs unprivileged user namespaces: util-linux unshare, newuidmap (the uidmap " *
    "or shadow-utils package) and a range for this user in /etc/subuid"
const SANDBOX_ENABLE =
    "Enable-WindowsOptionalFeature -Online " *
    "-FeatureName Containers-DisposableClientVM -All"
const SANDBOX_SKIP_LINE =
    "the Windows Sandbox is not installed (WindowsSandbox.exe is missing): enable it " *
    "in an administrator PowerShell with `$SANDBOX_ENABLE`, then reboot (not run here)"

"The Windows Sandbox program (`WindowsSandbox.exe` in System32 of this Windows)."
sandbox_exe()::String = joinpath(get(ENV, "SystemRoot", "C:\\Windows"), "System32",
    "WindowsSandbox.exe")

"Whether the Windows Sandbox is installed on this machine."
sandbox_installed()::Bool = isfile(sandbox_exe())

"The target named `name`; a ToolError for an unknown name."
function target_named(name::AbstractString)
    i = findfirst(t -> t.name == name, LINUX_TARGETS)
    i === nothing && fail(
        WHO,
        "unknown target $name (" * join([t.name for t in LINUX_TARGETS], ", ") * ")",
    )
    return LINUX_TARGETS[i]
end

"""
    for_arch(t, arch) -> NamedTuple

The target `t` with the root file system of the processor `arch`: the amd64 fields of the
table, or, on an arm64 host (`:aarch64`), the `arm64` ones laid over them.
"""
for_arch(t, arch::Symbol = Platform.arch()) = arch === :aarch64 ? merge(t, t.arm64) : t

"""
Whether WSL can import the target on an x86-64 machine: one file, not a stack of layers.
Such a target is left out of a WSL run (a Linux host runs it).
"""
importable(name)::Bool = !hasproperty(target_named(name), :manifest)

"Whether the installer must refuse the target: only that check runs there."
refused(t)::Bool = t.musl || hasproperty(t, :refuses)

"Whether the target has a root file system for the processor `arch`."
has_image(t, arch::Symbol)::Bool = arch !== :aarch64 || hasproperty(t, :arm64)

"""
    plan(system, arch; targets, installer, userns, wsl, sandbox) -> Vector{Run}

The runs this host can do. The file decides: an `.exe` is planned in the Windows Sandbox
(a Windows host only), a `.run` in the WSL targets (a Windows host, or an x86-64 WSL
host without user namespaces: `wsl` is true there); an empty `installer` (the dry run)
plans both. A Linux host (x86-64 or arm64) plans its targets in user namespaces
(`userns`), each with the root file system of its processor; a host that cannot make one
gets the skip reason that names what is missing. A macOS host plans one sandboxed run of
a `.dmg`; any other system plans nothing. A Windows host runs only on x86-64 (an arm64
one gets the skip reasons). `userns` tells whether the host can make a user namespace
(see [`userns_available`](@ref)) and `sandbox` whether the Windows Sandbox is (a missing
Sandbox is a skip with its enabling command). Every skip is a failure of the run.
"""
function plan(system::Symbol = Platform.os(), arch::Symbol = Platform.arch();
    targets = nothing, installer::AbstractString = "", userns::Bool = false,
    wsl::Bool = false, sandbox::Bool = false, runner::Bool = false)::Vector{Run}
    names =
        targets === nothing ?
        filter(n -> has_image(target_named(n), arch), DEFAULT_TARGETS) :
        String.(targets)
    foreach(target_named, names)
    inst = basename(installer)
    if system === :macos
        isempty(inst) || lowercase(splitext(inst)[2]) == ".dmg" ||
            return [Run("installer", :skip, "the installer must be a .dmg", inst)]
        return [Run("macos", :macos, "", inst)]
    end
    system in (:windows, :linux) ||
        return [Run(string(system), :skip, "no clean-room run on this system", inst)]
    x64 = arch === :x86_64
    notx64 = "needs an x86-64 host, this is $arch"
    ext = lowercase(splitext(inst)[2])
    file = isempty(inst) ? :any : ext == ".exe" ? :exe : ext == ".run" ? :run : :other
    file === :other &&
        return [Run("installer", :skip, "the installer must be a .exe or a .run", inst)]
    if file === :exe && system !== :windows
        return [
            Run("installer", :skip,
                "the .exe is the Windows installer: run it on a " *
                "Windows host", inst),
        ]
    end
    wsl_runs() = [
        Run(n, refused(target_named(n)) ? :musl : :wsl, x64 ? "" : notx64, inst) for
        n in (targets === nothing ? filter(importable, names) : names)
    ]
    if system === :windows
        runs = Run[]
        if file in (:any, :exe) && runner
            why = x64 ? "" : notx64
            push!(runs, Run("runner", :runner, why, inst))
        elseif file in (:any, :exe)
            why = !x64 ? notx64 : sandbox ? "" : SANDBOX_SKIP_LINE
            push!(runs, Run("sandbox", :sandbox, why, inst))
        end
        file in (:any, :run) && append!(runs, wsl_runs())
        return runs
    end
    !userns && wsl && return wsl_runs()
    why = userns ? "" : USERNS_SKIP
    missing_image(n) = has_image(target_named(n), arch) ? "" : "no image for $arch"
    return [Run(n, :userns, isempty(why) ? missing_image(n) : why, inst) for n in names]
end

"""
    use_runner(system; flag, installer, env, sandbox) -> Bool

Whether the Windows clean room is the runner target (this machine) instead of the Windows
Sandbox. True for an `.exe` on Windows when the option `--runner` is given (`flag`), or
when the environment `env` says `GITHUB_ACTIONS=true` and there is no Sandbox. Every other
case is false. Pure: the caller passes the environment and the probes.
"""
function use_runner(system::Symbol; flag::Bool, installer::AbstractString = "",
    env::AbstractDict = Dict{String,String}(), sandbox::Bool = false)::Bool
    system === :windows || return false
    ext = lowercase(splitext(basename(installer))[2])
    isempty(ext) || ext == ".exe" || return false
    flag && return true
    return get(env, "GITHUB_ACTIONS", "") == "true" && !sandbox
end

"Prints the plan: a run line, or a `skipped:` line with its reason."
function print_plan(io::IO, runs::Vector{Run})
    for r in runs
        if r.kind === :skip
            println(io, "skipped: ", r.skip)
        elseif !isempty(r.skip)
            println(io, "skipped: ", r.target, ": ", r.skip)
        else
            println(io, "run     ", rpad(r.target, 22), " ", r.kind)
        end
    end
end
