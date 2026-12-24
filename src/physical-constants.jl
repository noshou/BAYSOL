# SPDX-License-Identifier: GPL-3.0-or-later

"""
Physical constants and units shared across BAYSOL.
"""
module PhysicalConstants

export AVOGADRO, PLANCK_CONSTANT, SPEED_OF_LIGHT, ELEMENTARY_CHARGE, ANGSTROM_PER_METER,
    HC_EV_ANGSTROM, energyEv, WATER_MOLAR_MASS, WATER_DENSITY_UNCERTAINTY,
    KELL_DENSITY_NUM, KELL_DENSITY_DEN, WATER_ELECTRONS, ANGSTROM3_PER_LITER, CM3_PER_LITER,
    PM_PER_ANGSTROM, NM_INV_PER_ANGSTROM_INV, UNIT_OF_δρ, NS_PER_S, MS_PER_S,
    STANDARD_TEMPERATURE_C, BACKBONE_ELECTRONS, KELVIN_OFFSET, LN10,
    EV_EXP_COEFF, FOUR_PI, LOG_TWO_PI

"Avogadro constant, mol⁻¹ (CODATA, exact since the 2019 SI redefinition)."
const AVOGADRO = 6.02214076e23

"Planck constant h, J·s (exact since the 2019 SI redefinition)."
const PLANCK_CONSTANT = 6.62607015e-34

"Speed of light in vacuum c, m·s⁻¹ (exact)."
const SPEED_OF_LIGHT = 299_792_458

"Elementary charge e, C (exact since the 2019 SI redefinition)."
const ELEMENTARY_CHARGE = 1.602176634e-19

"Å per metre."
const ANGSTROM_PER_METER = 1e10

"""
h·c in eV·Å, from the exact SI values of h, c and e: ≈ 12398.41984. Photon energy
from wavelength: E (eV) = `HC_EV_ANGSTROM` / λ (Å).
"""
const HC_EV_ANGSTROM =
    PLANCK_CONSTANT * SPEED_OF_LIGHT / ELEMENTARY_CHARGE * ANGSTROM_PER_METER

"""
    energyEv(value, unit)

The photon energy in eV of `value` read in `unit`: `"eV"` as it is, `"keV"` times 1000,
`"nm"` and `"A"` a wavelength (nm, Å), `HC_EV_ANGSTROM` over the wavelength in Å.

# Returns
- The energy in eV, a `Float64`.

# Exceptions
- `ArgumentError` for a unit that is none of the four.
"""
function energyEv(value::Real, unit)
    unit == "eV" && return Float64(value)
    unit == "keV" && return 1000.0 * value
    unit == "A" && return HC_EV_ANGSTROM / value
    unit == "nm" && return HC_EV_ANGSTROM / (10 * value)
    throw(
        ArgumentError(
            "energy unit $(repr(unit)): expected \"eV\", \"keV\", \"nm\" or \"A\"",
        ),
    )
end

"Molar mass of H₂O, g·mol⁻¹ (IAPWS-95 value)."
const WATER_MOLAR_MASS = 18.015268

"Absolute uncertainty on the Kell water density, kg·m⁻³
(≈ 20 ppm of ρ, nearly constant 0-150 °C)."
const WATER_DENSITY_UNCERTAINTY = 0.02

"""
Numerator coefficients (a₀, …, a₅) of the Kell equation, Kell (1975),
doi:10.1021/je60064a005, for the mass density of pure water at 1 atm,
kg·m⁻³, valid 0–150 °C:

    ρ(t) = (a₀ + a₁t + a₂t² + a₃t³ + a₄t⁴ + a₅t⁵) / (1 + b·t), t in °C

with b = [`KELL_DENSITY_DEN`](@ref).
"""
const KELL_DENSITY_NUM = (
    999.83952,
    16.945176,
    -7.9870401e-3,
    -46.170461e-6,
    105.56302e-9,
    -280.54253e-12,
)

"Denominator coefficient b of the Kell equation
(see [`KELL_DENSITY_NUM`](@ref)), °C⁻¹."
const KELL_DENSITY_DEN = 16.879850e-3

"Electrons per H₂O molecule (2 from H, 8 from O)."
const WATER_ELECTRONS = 10

"""
Electrons in the peptide backbone unit (-CH2CONH-, neutral, C2H3NO):
2×C(6) + 3×H(1) + N(7) + O(8) = 30 e. Added once per residue, on the same basis as
[`BACKBONE_PMV`](@ref BAYSOL.BulkElectronDensity.BACKBONE_PMV). Protein.json's
`electron_count` is a side-chain-only increment relative to glycine.
"""
const BACKBONE_ELECTRONS = 30

"Å³ per litre: 1 L = 10⁻³ m³ = 10²⁷ Å³."
const ANGSTROM3_PER_LITER = 1e27

"cm³ per litre."
const CM3_PER_LITER = 1e3

"pm per Å (the bundled ionic-radius table is in pm)."
const PM_PER_ANGSTROM = 100.0

"""
nm⁻¹ per Å⁻¹ (1 Å⁻¹ = 10 nm⁻¹). Convert a curve in nm⁻¹ with `q ./ NM_INV_PER_ANGSTROM_INV`.
It is an integer, so the division is bit-identical to `q ./ 10`.
"""
const NM_INV_PER_ANGSTROM_INV = 10

"Shell-contrast unit in e·Å⁻³ (CRYSOL's --dro);
`ρ_k` = `UNIT_OF_δρ` * `δρ_k`."
const UNIT_OF_δρ = 0.03

"Nanoseconds per second: converts `time_ns()` and Base's `*_time_ns()` counters to seconds."
const NS_PER_S = 1e9

"Milliseconds per second."
const MS_PER_S = 1e3

"""
Standard reference temperature, °C (298.15 K). The standard-state data, such as the
bundled partial-molar-volume tables, are at this temperature.
"""
const STANDARD_TEMPERATURE_C = 25.0

"Kelvin minus °C: T (K) = t (°C) + `KELVIN_OFFSET` (absolute zero is −`KELVIN_OFFSET` °C)."
const KELVIN_OFFSET = 273.15

"Natural logarithm of 10."
const LN10 = log(10)

"""
Coefficient (4π/3)^(2/3) / 4π of the excluded-volume exponent, used by
[`excludedVolumeFactor`](@ref BAYSOL.Scattering.excludedVolumeFactor) and by the
`c1` profiling.

It converts CRYSOL's *radius* parameterisation to the *volume* one used by
[`_gaussianDummy`](@ref BAYSOL.Scattering._gaussianDummy), via V = (4π/3) r³. That is
exactly `Geometry.sphereVolume`, so `rM` and the dummy volumes stay consistent.
"""
const EV_EXP_COEFF = (4π / 3)^(2 / 3) / (4π)

"""
The solid angle of the sphere, 4π: the prefactor of the
partial-wave expansion and the `s = q/4π` of the form factors.
"""
const FOUR_PI = 4π

"Natural logarithm of 2π, `log(2π)`: the constant of the Gaussian log density."
const LOG_TWO_PI = log(2π)

end # module
