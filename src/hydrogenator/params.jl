# SPDX-License-Identifier: GPL-3.0-or-later

# Tunable values of the scaffold chain (`scaffold-to-atomistic.jl`).

"Temperature of the oxDNA relaxation, in °C."
const RELAX_TEMPERATURE = 27.0

"Monovalent salt of the oxDNA2, oxRNA2 and oxNA models in the relaxation, in mol/L."
const RELAX_SALT = 0.5

"Steps of the oxDNA minimization that comes before the relaxation."
const RELAX_MIN_STEPS = 2000

"Molecular-dynamics steps of the oxDNA relaxation."
const RELAX_MD_STEPS = 1_000_000

"Largest backbone force of the oxDNA relaxation, in simulation units."
const RELAX_BACKBONE_FORCE = 5.0

"Force tolerance of the OpenMM minimization, in kJ/mol/nm."
const MINIMIZE_TOLERANCE = 10.0

"Largest number of iterations of the OpenMM minimization."
const MINIMIZE_ITERATIONS = 5000

"Runs of the ox2cif step at most, when OpenMM reports a NaN coordinate."
const OX2CIF_ATTEMPTS = 3

"The file extensions of an oxDNA configuration or trajectory."
const OXDNA_CONF_EXTENSIONS = (".dat", ".oxdna", ".conf")
