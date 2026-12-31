# SPDX-License-Identifier: GPL-3.0-or-later

using Statistics
using Random
using BAYSOL
using BAYSOL.MolecularStructure: LocalPathSource
using BAYSOL.BulkElectronDensity: Solute, NonBiological
include(joinpath(@__DIR__, "..", "common.jl"))   # shared constants and helpers

const _FIXTURE_DIR = fixtureDir("SASDKT2")
const _DATA_PATH   = joinpath(_FIXTURE_DIR, "experimental_data", "SASDKT2.dat")

# ---------------------------------------------------------------------------
#                                 Source
# ---------------------------------------------------------------------------
#
# SASBDB SASDKT2: wild-type dENE (double Element for Nuclear Expression) RNA, bound to a
# poly(A) tail in the deposited cryo-EM model (7LJY). Paper: Torabi et al., PNAS 2021,
# DOI 10.1073/pnas.2026656118 ("Structural analyses of an RNA stability element interacting
# with poly(A)"). Beamline: NSLS-II 16-ID (LiX), Pilatus3 S 1M (SASBDB).
#
# Only short smoke runs were made (2026-12-31); no long fit. This is not a benchmark.
#
# Buffer (SASBDB, "50 mM KCl, 1.0 mM MgCl2, 10 mM MOPS, 25 uM EDTA", pH 7.0): MOPS 10 mM,
# KCl 50 mM, MgCl2 1 mM, EDTA 25 µM (entered as H2EDTA, the repository form of EDTA; the
# SASBDB record names no EDTA salt). No titrant is stated for the MOPS buffer; NaOH is
# assumed (the repository convention for Good's buffers). The temperature is the SASBDB cell
# temperature 10 °C (storage 4 °C is not used). Wavelength 0.092 nm (SASBDB).
#
# Curve units: Å⁻¹, taken as deposited. The SASBDB page labels the axis nm⁻¹, but that
# cannot be right: a Guinier fit of the file gives Rg = 25 to 28 in inverse q units, which
# fits a 72-nt RNA in Å and not in nm. The record itself says "1/A". The curve runs from
# 0.005 to 3.19 Å⁻¹ and is fitted whole.
#
# No reference fit: SASBDB lists no fit and no model for SASDKT2 ("There are no models
# related to this curve"). So `refChi2` is "none" and the script passes no references.
#
# Model: chain B of 7LJY (PDB-format copy of its ATOM records; the poly(A) chain A is
# dropped). The 7LJY chain B sequence (76 nt, from SEQRES) differs from the SASBDB sequence
# (72 nt, from the SASBDB record):
#   - 5' end: SASBDB GCUG, 7LJY GGG (SASBDB starts GCUGUAC, 7LJY GGGUAC).
#   - middle: SASBDB CUCAAAUAUGAG, 7LJY CUCAGGCGAAAGUCUGAG (7LJY: GAAA loop, +6 nt).
#   - 3' end: SASBDB ...AACGAGGCAGC, 7LJY ...AACGAGGCCC.
# The rest matches. The two are different constructs: 7LJY is the cryo-EM model and the
# SASBDB curve is the solution sample. The model is used as deposited (no sequence repair).
# Residue C69 of chain B has the sugar and only some base atoms (N1 and C6 are present, the
# ring atoms N3, C2, C4 and C5 are missing). pdb2pqr rebuilds the hydrogens from the heavy
# atoms that exist (ADD_HYDROGENS = true).
#
# ---------------------------------------------------------------------------

qvals, iExp, σ_exp = _readCurve(_DATA_PATH)
checkQAngstrom(qvals)

# ---------------------------------------------------------------------------
#                            Solution conditions
# ---------------------------------------------------------------------------

const PH, σ_pH      = 7.0, PH_METER_SIGMA   # SASBDB
const ENERGY_EV     = HC_EV_ANGSTROM / 0.92   # ≈ 13478 eV, wavelength 0.92 Å
const TEMPERATURE_C = 10.0   # SASBDB cell temperature

# Buffer components (the measured macromolecule is deliberately NOT listed: ρₑ is the
# buffer's electron density). The MOPS counter-ion is from the NaOH titration at pH 7.0
# with pKa 7.2 (MOPS, 25 °C): anionic fraction 1/(1 + 10^(7.2 − 7.0)) = 0.387, so Na⁺ =
# 10 mM × 0.387 = 3.87 mM. FLAG: no Davies correction and no 22 °C shift are applied here
# (the ionic strength is about 0.06 M); σ = 1.0 mM covers that approximation.
const SOLUTES = Solute[
    NonBiological(0.010, 0.0002, "mops"),                 # 10 mM, ±2 %
    NonBiological(0.050, 0.001, "potassium chloride"),    # 50 mM, ±2 %
    NonBiological(0.001, 0.00002, "magnesium chloride"),  # 1 mM, ±2 %
    NonBiological(0.000025, 0.000001, "H2EDTA"),          # 25 µM EDTA (no salt named), ±4 %
    # Na⁺ of the MOPS titration (see above)
    NonBiological(0.00387, 0.001, "sodium(1+)"),
]

# ---------------------------------------------------------------------------
#                       Forward-model / sampler wiring
# ---------------------------------------------------------------------------

# The spherical-harmonic band limit lMax is not set here: `seedModel` takes it from the
# diameter of the scatterer cloud and the largest fitted q (ceil(qMax * D)), and bins the
# curve to the Shannon channels that diameter allows (see `rebin` there).

# ADD_HYDROGENS = true: the hydrogens are built by pdb2pqr at PH (see the model note above).
const ADD_HYDROGENS = true

# Largest q fitted (Å⁻¹); Inf = the whole curve (the curve ends at 3.19 Å⁻¹).
const Q_MAX_FIT = Inf

# One run per atomic model. There is no deposited fit, so no reference curve is read.
const RUNS = [
    (
    tag = "7LJY_chainB",
    refChi2 = "none",
    pdb = "SASDKT2_7LJY_chainB.pdb",
    fit = nothing,
    fitScale = 1.0,
    fitCol = 0,
    rescale = false,
    software = "none",
),   # no deposited fit or model in SASBDB
]

"""
    fitSubset() -> (q, I, σ)

`qvals`/`I_exp`/`σ_exp` restricted to `q ≤ Q_MAX_FIT` and `σ_exp > 0`.
(`seedModel` bins the curve and drops the bins with non-positive intensity.)
"""
function fitSubset()
    keep = findall(i -> qvals[i] ≤ Q_MAX_FIT && σ_exp[i] > 0, eachindex(qvals))
    return qvals[keep], iExp[keep], σ_exp[keep]
end

# Builds the Seed that `runSasdkt2` samples. It is separate only because the developer tools
# in test/utils/ build a fit's Seed without running the fit; if you are reading this script
# as an example you can skip it: `runSasdkt2` below is the whole story (build the seed, then
# sample it).
function seedSasdkt2(run)
    qFit, iFit, σ_fit = fitSubset()

    s = BAYSOL.seedModel(
        LocalPathSource(joinpath(_FIXTURE_DIR, run.pdb)), ENERGY_EV, qFit, iFit,
        σ_fit, PH, σ_pH, SOLUTES;
        addHydrogens = ADD_HYDROGENS, t = TEMPERATURE_C,
    )
    return s, (s.shannon.q, s.shannon.I, s.shannon.σ)   # the binned curve the fit saw
end

function runSasdkt2(
    run;
    nSamples::Int = N_SAMPLES,
    nAdapt::Int = N_ADAPT,
)
    s, data = seedSasdkt2(run)
    res = BAYSOL.runModel(s, nSamples, nAdapt)
    return res, s.fw.formFactorLog, s.fw.nAtoms, data
end

for run in RUNS
    # one set of outputs per run; a single-run entry keeps the plain `res*` names
    suffix = length(RUNS) == 1 ? "" : "_" * run.tag

    result, formFactorLog, nAtoms, (qFit, iFit, σ_fit) = runSasdkt2(run)

    # `results` writes the figures, the workbook and this run's section of the folder's run
    # log; `refChi2` is the depositor's χ² for the log ("none": SASBDB deposits no fit).
    BAYSOL.results(
        result, (qFit, iFit, σ_fit);
        dir = @__DIR__, name = "res$(suffix)", references = BAYSOL.Reference[],
        formFactorLog = formFactorLog, nAtoms = nAtoms,
        refChi2 = run.refChi2,
    )

    # `@__DIR__` (this SASDKT2/ folder), not the caller's cwd.
    BAYSOL.printSummary(result)
end
