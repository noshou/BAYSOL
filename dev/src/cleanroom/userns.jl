# SPDX-License-Identifier: GPL-3.0-or-later

# The Linux host: rootless user namespaces, root file system unpacking, run.

# --- the Linux host: rootless user namespaces

"Where the installer's folder and the workload folder appear inside the root file system."
const USERNS_HOST = "/mnt/host"
const USERNS_WORKLOAD = "/mnt/workload"

"""
The shell script that enters the root file system `\$1` as the user `\$2` (`0:0` or a name
the root file system knows): resolv.conf copied in, `/etc/mtab` linked (`fusermount3`
needs it; the cache folder must not be on a `nosuid` mount, or the setuid `fusermount3`
fails), `/dev` and `/proc` mounted (their
folders made first: the Fedora root file system has no `/dev`), a terminal device
instance of its own on `/dev/pts`, the
folders `\$3` (the installer's) and `\$4` (the workload's, may be empty) bound in, then
`chroot` with an empty environment. It runs inside `unshare --mount --pid --fork`, so the
mounts vanish with it; the network is the host's.
"""
const USERNS_SCRIPT = """
R="\$1"; U="\$2"; H="\$3"; W="\$4"
rm -f "\$R/etc/resolv.conf"; cp /etc/resolv.conf "\$R/etc/resolv.conf"
[ -e "\$R/etc/mtab" ] || [ -L "\$R/etc/mtab" ] || ln -s /proc/self/mounts "\$R/etc/mtab"
# the root is a mount point, as on a real system: pacman asks which one holds its cache
mount --bind "\$R" "\$R" || exit 97
mkdir -p "\$R/dev" "\$R/proc"
mount --rbind /dev "\$R/dev" && mount -t proc proc "\$R/proc" || exit 97
mount -t devpts -o newinstance,ptmxmode=0666,mode=620 devpts "\$R/dev/pts" || exit 97
if [ -n "\$H" ]; then
    mkdir -p "\$R$USERNS_HOST" && mount --bind "\$H" "\$R$USERNS_HOST" || exit 97
fi
if [ -n "\$W" ]; then
    mkdir -p "\$R$USERNS_WORKLOAD" && mount --bind "\$W" "\$R$USERNS_WORKLOAD" || exit 97
fi
exec env -i PATH=$GUEST_PATH HOME=/root chroot --userspec="\$U" "\$R" /bin/sh -s
"""

"Whether this process is root (a root host needs no user namespace for the runs)."
isroot()::Bool = ccall(:geteuid, Cint, ()) == 0

"""
    userns_prefix(; root = isroot()) -> Vector{String}

The command words that make this process root over a range of ids: `unshare
--map-root-user --map-auto` (the user's own id is 0 inside, the /etc/subuid range
fills 1..n through `newuidmap`), or nothing for a process that is root already.
"""
userns_prefix(; root::Bool = isroot())::Vector{String} =
    root ? String[] : ["unshare", "--map-root-user", "--map-auto"]

"""
    userns_available(; root = isroot()) -> Bool

Whether a user namespace with a subuid range can be made here: `unshare` and (for a user
that is not root) `newuidmap` are installed and `unshare --map-root-user --map-auto true`
works. The one probe of the Linux runner.
"""
function userns_available(; root::Bool = isroot())::Bool
    Sys.islinux() || return false
    Sys.which("unshare") === nothing && return false
    root || Sys.which("newuidmap") !== nothing || return false
    cmd = Cmd(vcat(userns_prefix(; root), "true"))
    return success(pipeline(ignorestatus(cmd); stdout = devnull, stderr = devnull))
end

"""
    userns_cmd(rootfs, user, host, workload; root = isroot()) -> Cmd

The command that runs a script (its stdin) in `rootfs` as `user` ("root" or a name):
[`userns_prefix`](@ref), then `unshare --mount --pid --fork sh -c USERNS_SCRIPT`.
"""
function userns_cmd(rootfs::AbstractString, user::AbstractString, host::AbstractString,
    workload::AbstractString; root::Bool = isroot())::Cmd
    spec = user == "root" ? "0:0" : String(user)
    words = ["unshare", "--mount", "--pid", "--fork", "sh", "-c", USERNS_SCRIPT, "sh",
        rootfs, spec, host, workload]
    return Cmd(vcat(userns_prefix(; root), words))
end

"Runs `script` (sh, on stdin) in the root file system `rootfs` as `user`: exit code and
output."
function userns_exec(rootfs::AbstractString, user::AbstractString, script::AbstractString,
    work::AbstractString; host::AbstractString = "",
    workload::AbstractString = "")::Tuple{Int,String}
    file = joinpath(work, "script.sh")
    write(file, script)
    out = joinpath(work, "out.txt")
    proc = Base.run(
        pipeline(ignorestatus(userns_cmd(rootfs, user, host, workload));
            stdin = file, stdout = out, stderr = out),
    )
    return proc.exitcode, read(out, String)
end

"""
    layer_digests(manifest) -> Vector{String}

The SHA-256 of the layers a container image manifest names, in their order.
"""
function layer_digests(manifest::AbstractString)::Vector{String}
    start = findfirst("\"layers\"", manifest)
    start === nothing && fail(WHO, "the image manifest names no layers")
    tail = manifest[first(start):end]
    return [String(m[1]) for m in eachmatch(r"sha256:([0-9a-f]{64})", tail)]
end

"""
    ensure_layers(t, work) -> Vector{String}

The files to unpack, in order, for the target `t`: its root file system, or, for a target
with a `manifest`, every layer of that image. The manifest is checked against its digest
and each layer against the digest the manifest gives it.
"""
function ensure_layers(t, work::AbstractString)::Vector{String}
    t = for_arch(t)
    hasproperty(t, :manifest) || return [ensure_rootfs(t, work)]
    token = rootfs_headers((; token_url = pull_token(t.repo)))
    io = IOBuffer()
    Downloads.download(REGISTRY * t.repo * "/manifests/sha256:" * t.manifest, io;
        headers = [
            token;
            "Accept" =>
                "application/vnd.oci.image.manifest.v1+json, " *
                "application/vnd.docker.distribution.manifest.v2+json"
        ])
    text = take!(io)
    bytes2hex(sha256(text)) == t.manifest ||
        fail(WHO, "the manifest of $(t.repo) does not match its digest")
    return [
        ensure_rootfs(
            (; file = "layer-" * d[1:16] * ".tar.gz", sha256 = d,
                url = REGISTRY * t.repo * "/blobs/sha256:" * d,
                token_url = pull_token(t.repo), arm64 = NamedTuple()),
            work) for d in layer_digests(String(text))
    ]
end

"""
    userns_unpack(rootfs_file, dir)

Unpacks the root file system archive into `dir` as the root of a user namespace (so the
files get the namespace's ids; device nodes under `dev` are left out, `/dev` is bound in
at run time). `tar` finds the compression itself.
"""
function userns_unpack(rootfs_file::AbstractString, dir::AbstractString)
    words = ["tar", "--numeric-owner", "--exclude=./dev/*", "--exclude=dev/*", "-xf",
        rootfs_file, "-C", dir]
    Base.run(Cmd(vcat(userns_prefix(), words)))
end

"Removes `dir` as the root of a user namespace (its files belong to subordinate ids)."
function userns_remove(dir::AbstractString)
    Base.run(ignorestatus(Cmd(vcat(userns_prefix(), ["rm", "-rf", dir]))))
    rm(dir; recursive = true, force = true)
end

"The lock of the downloads of [`run_userns`](@ref)."
const LAYERS_LOCK = ReentrantLock()

"""
    run_userns(t, installer, work; workload, project, io) -> Bool

Unpacks the root file system of the target (its architecture is this host's), runs the
steps of [`scenario`](@ref) in a user namespace and removes the tree in a `finally`.
`installer` is a file of this machine and `workload` a folder of this machine (the
folders are bound into the root file system, see `USERNS_HOST`).
"""
function run_userns(t, installer::AbstractString, work::AbstractString;
    workload = nothing, project::AbstractString = "SASDMJ9", io::IO = stdout)::Bool
    t = for_arch(t)
    # one download at a time: two targets that run together may need the same file
    layers = lock(() -> ensure_layers(t, work), LAYERS_LOCK)
    root = joinpath(work, "root-" * t.name)
    userns_remove(root)
    mkpath(root)
    scratch = joinpath(work, "run-" * t.name)
    mkpath(scratch)
    host = dirname(abspath(installer))
    wl = workload === nothing ? "" : abspath(workload)
    ok = false
    try
        foreach(file -> userns_unpack(file, root), layers)
        exec =
            (user, script) -> userns_exec(root, user, script, scratch; host,
                workload = wl)
        steps = scenario(t; installer = USERNS_HOST * "/" * basename(installer),
            workload = workload === nothing ? nothing : USERNS_WORKLOAD, project)
        results = execute(steps, exec; io)
        ok = all(r -> r.status !== :fail, results) && length(results) == length(steps)
    finally
        userns_remove(root)
        rm(scratch; recursive = true, force = true)
        println(io, "removed ", t.name, ": ", isdir(root) ? "STILL PRESENT" : "gone")
    end
    return ok
end
