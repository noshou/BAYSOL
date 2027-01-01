# Scaffold fixtures

One molecule in the nine input formats of the scaffold chain: the 28 bp B-DNA duplex of
SASBDB SASDQ69 (`GGGGTTTTCGCCAGCTGGCGTTTTGGGG` and its complement, 56 nt). The test
`test/unit-tests/units/test-scaffold-real.jl` converts each file and fits the result to the
measured curve of SASDQ69 (`test/fixtures/experiments/SASDQ69.7z`).

## Layout

- One archive for each format: `<format>.7z` (7z, LZMA2, `-mx=9`, solid). Every entry path
  starts with `<format>/`. Pack and unpack with `bysl fixtures` (see `dev/README.md`).
- `ring.top` and `ring.dat` are plain files. The build reads them.

## Source of the duplex

The sequence and the structure are those of SASBDB SASDQ69 (Gedara et al., Nucleic Acids
Research 2023, DOI 10.1093/nar/gkad141). The structure is the deposited model
`SASDQ69_fit1_model1.pdb`.

## How each file was made

"Tool" means that the tool of that format, or its library, wrote the file. "Script" means
that a one-time script wrote it from the duplex geometry (the deposited model, converted by
tacoxDNA `PDB_oxDNA`), after the reader of the tacoxDNA converter at revision `d1a7488e`.
A script file shows what the converter reads. It does not show what the design tool writes.

| file in the archive | made by | sequence after conversion |
| --- | --- | --- |
| `scadnano/duplex.scadnano` | tool: scadnano 1.0.1 `write_scadnano_file` | SASDQ69 |
| `cadnano/duplex.json` | tool: scadnano 1.0.1 `write_cadnano_v2_file` | random |
| `pdb/duplex.pdb` | the deposited model | SASDQ69 |
| `cando/duplex.cndo` | script | SASDQ69 |
| `vhelix/duplex.ma` | script | SASDQ69 |
| `tiamat/duplex.dnajson` | script | SASDQ69 |
| `lammps/duplex.lammps` | script | SASDQ69 |
| `xyz/duplex.xyz` | script (the 28 base pair midpoints) | random |
| `rpoly/duplex.rpoly` | script: not the duplex, a ring of 8 nt on two helices | random |

## Limits

- The vHelix file is an ideal B duplex with the sequence of SASDQ69, not the deposited shape.
  The converter reads the helix axis from the pair centres, and uneven centres give a duplex
  that falls apart.
- A Tiamat position is near the outside of the helix: paired bases are 1.91 apart. The oxDNA
  nucleotide centres (1.11 apart) give a duplex that falls apart.
- A cadnano file and an XYZ centerline hold no sequence. The converters then take random
  bases. The shape is the same.
- An rpoly design is always a closed ring, so it cannot hold a linear duplex. The file gives
  the smallest ring that oxDNA accepts (8 nt, 3 strands). The test does not fit it.
- tacoxDNA is licensed under GNU GPL version 3. No tacoxDNA file is in these archives.
