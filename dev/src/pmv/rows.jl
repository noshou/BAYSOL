# SPDX-License-Identifier: LGPL-3.0-or-later

# a polymers row for a finished run and its wiring into the tables (module Rows)

"a polymers row for a finished run and its wiring into the tables"
module Rows

using ...Common
using ..Config
using ..Tables
using ..Model
using ..Layout
using OrderedCollections: OrderedDict

export make_row, wire, RUN_NOTE

const RUN_NOTE =
    "AmberTools 3D-RISM, cSPC/E, KH, GAFF2/AM1-BCC, RDKit conformers, " *
    "(bysl extract pmv) [monomer, infinite dilution, not micellar]"

"""
    make_row(name, smiles, names, aliases, mdl, res) -> Dict

A polymers row for the finished RISM run `name`: raw conformer mean plus the Bayesian
correction, basis `estimated`, note as the tables carry it. `names` is (common, iupac,
formula, charge).
"""
function make_row(name, smiles, names, aliases, mdl, res)
    common, iupac, formula, charge = names
    n, mu, csd = res[name]
    v, sd = estimate(name, smiles, mdl, res)
    corr, psd = correction(smiles, mdl)
    note =
        "3D-RISM raw value $(ff(1, mu)) (SD $(ff(1, csd)) over $n conformers) plus the " *
        "Bayesian group correction $(ffs(1, corr)) (predictive sd $(ff(1, psd))); sd in " *
        "quadrature of predictive sd, conformer error and unmodelled chemistry " *
        "$EXTRA_SD (at least $MIN_SD); $RUN_NOTE"
    return Dict{String,Any}(
        "common" => common,
        "iupac" => iupac,
        "formula" => formula,
        "charge" => charge,
        "v" => round(v; digits = 2),
        "sd" => round(sd; digits = 2),
        "basis" => "estimated",
        "note" => note,
        "aliases" => aliases,
    )
end

"The JSON text of the entries of `sel` (name => [z, v, sd]) as polymers.json is laid out."
_sel_text(sel) = dumps(sel; indent = 2)

"""
    wire(rows, apply) -> Nothing

Appends the rows to polymers.tsv, polymers.json and polymers_lookup.json. Idempotent: a
row whose iupac key exists is skipped; an alias is added only if no lookup (Polymers or
NonBiological) already owns it. Without `apply` it only reports.
"""
function wire(rows, apply::Bool)
    pdir = POLYMERS()
    tsv, js, lk = (
        joinpath(pdir, f) for f in
        ("polymers.tsv", "polymers.json", "polymers_lookup.json")
    )
    nb = loads(read(NONBIO_LOOKUP(), String))
    sel = loads(read(js, String))
    ltext = read(lk, String)
    look = loads(ltext)
    text = read(tsv, String)
    !isempty(text) && !endswith(text, "\n") && (text *= "\n")
    groups = OrderedDict{String,String}[]
    for r in rows
        key = lowercase(r["iupac"])
        if haskey(sel, key)
            println("skip existing ", key)
            continue
        end
        z = electrons(r["formula"], r["charge"])
        sel[key] = Any[z, r["v"], r["sd"]]
        fields = [r["common"], r["iupac"], r["formula"], string(r["charge"]),
            pyfloat(r["v"])]
        text *= join([fields; pyfloat(r["sd"]); r["basis"]; r["note"]], "\t") * "\n"
        group = OrderedDict{String,String}()
        for alias in [key; r["common"]; r["aliases"]]
            a = lowercase(alias)
            if (haskey(look, a) && look[a] != key) || haskey(nb, a)
                println("alias taken, skipped: ", a)
                continue
            end
            look[a] = key
            group[a] = key
        end
        push!(groups, group)
        println("row ", r["common"], ": Z ", z, ", V ", pyfloat(r["v"]), " +- ",
            pyfloat(r["sd"]), " (", r["basis"], ")")
    end
    apply || return nothing
    write(tsv, text)
    write(js, _sel_text(sel))
    body = rstrip(chopsuffix(rstrip(ltext), "}"))
    for g in groups   # one blank-line-separated group per row, as the file is laid out
        lines = [dumps(k) * ": " * dumps(v) for (k, v) in g]
        body *= ",\n\n  " * join(lines, ",\n  ")
    end
    write(lk, body * "\n}")
    return nothing
end

end

using .Rows
