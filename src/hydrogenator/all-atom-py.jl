# SPDX-License-Identifier: GPL-3.0-or-later

# The Python program of the all-atom step, as a text: the design chain gives it to
# `python -c`, and `bysl pkg` compiles the same text into `baysol-pytools`.

"""
The Python program of the all-atom step: OAT writes the all-atom PDB of one configuration,
OpenMM adds the hydrogens, minimizes with AMBER14 and implicit solvent, and writes mmCIF.
Arguments: topology, configuration, output `.cif`, tolerance, iterations, platform. The
5' end of a linear strand keeps no phosphate, as the AMBER 5' residues have none. A
circular strand is closed with a bond.
"""
const _ALL_ATOM_PY = raw"""
import io, random, re, sys
import openmm as mm
from openmm import app
from oxDNA_analysis_tools.UTILS import RyeReader as rye
from oxDNA_analysis_tools import oxDNA_PDB as oat

top, conf, out, tolerance, iterations, platform = sys.argv[1:]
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
# A `stage:` line tells the caller which step runs now (`allAtomCif`, `stage`).
print("stage: hydrogens", flush=True)
model.delete([a for a in model.topology.atoms() if a.element is app.element.hydrogen])
model.addHydrogens(field, variants=variants)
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
