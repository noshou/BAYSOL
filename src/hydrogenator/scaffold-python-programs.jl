# SPDX-License-Identifier: GPL-3.0-or-later

# The Python programs of the scaffold chain, as texts: the scaffold chain gives them to
# `python -c`, and `bysl pkg` compiles the same texts into `baysol-pytools`
# (subcommands `oxdna` and `ox2cif`).

"""
The Python program of the oxDNA step: it runs the oxDNA input file named by its argument
through `oxpy`, the Python binding of oxDNA (minimization or molecular dynamics, as the file
says). The configuration goes to the `lastconf_file` of the input.
"""
const _OXDNA_PY = raw"""
import sys
import oxpy

with oxpy.Context():
    options = oxpy.InputFile()
    options.init_from_filename(sys.argv[1])
    manager = oxpy.OxpyManager(options)
    manager.run_complete()
    del manager
"""

"""
The Python program of the ox2cif step: OAT writes the atomistic PDB of one configuration,
OpenMM adds the hydrogens, minimizes with AMBER14 and implicit solvent, and writes mmCIF.
Arguments: topology, configuration, output `.cif`, tolerance, iterations, platform. The
5' end of a linear strand keeps no phosphate, as the AMBER 5' residues have none. A
circular strand is closed with a bond.
"""
const _OX2CIF_PY = raw"""
import io, random, re, sys
import openmm as mm
from openmm import app
from oxDNA_analysis_tools.UTILS import RyeReader as rye
from oxDNA_analysis_tools import oxDNA_PDB as oat

top, conf, out, tolerance, iterations, platform = sys.argv[1:]
# A platform that did not load (no driver, no plugin) is missing from this list.
count = mm.Platform.getNumPlatforms()
loaded = [mm.Platform.getPlatform(i).getName() for i in range(count)]


def probe(name):
    # "" when a context opens on the platform, else the first line of the error
    try:
        one = mm.System()
        one.addParticle(1.0)
        mm.Context(one, mm.VerletIntegrator(0.001), mm.Platform.getPlatformByName(name))
        return ""
    except Exception as err:
        return (str(err).strip().splitlines() or ["no reason given"])[0]


note = ""
if platform == "auto":
    # A platform can load and still have no device (no driver, no GPU): open a context.
    note = probe("OpenCL") if "OpenCL" in loaded else "OpenCL did not load"
    platform = "CPU" if note else "OpenCL"
    note = f" (OpenCL is not usable: {note})" if note else ""
elif platform in loaded and platform != "CPU":
    note = probe(platform)
    if note:
        sys.exit(f"OpenMM platform {platform} is not usable: {note}")
print("platform: " + platform + note, flush=True)
if platform not in loaded:
    sys.exit(f"OpenMM platform {platform} is not here; loaded: {', '.join(loaded)}")
# `addHydrogens` places each hydrogen at random: one seed gives one structure.
random.seed(0)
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
# A `stage:` line tells the caller which step runs now (`ox2cif`, `stage`).
print("stage: hydrogens", flush=True)
model.delete([a for a in model.topology.atoms() if a.element is app.element.hydrogen])
model.addHydrogens(field, variants=variants,
                   platform=mm.Platform.getPlatformByName(platform))
print("stage: minimize", flush=True)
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
