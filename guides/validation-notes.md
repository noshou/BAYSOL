# Notes on validating and reporting results

Written down on 25 November 2026 from a discussion of the x86_64 macOS build; it has not been
reviewed by a statistician, and it is guidance, not a validation.

- *Reproducing CRYSOL curves does not validate the posterior.* It shows that the forward model
  gives CRYSOL-quality curves. Whether the credible intervals are honest is a separate question:
  different parameter sets can give the same curve (the mode counts of the fitting tests). The
  `SYN-` entries have known true parameters, so the coverage of the intervals of `rhoE` and
  `c1` over many synthetic runs can be checked directly.
- *Report:* the constrained parameters (`rhoE`, `c1`) with credible intervals, not only the MAP;
  chi² with its q range, `nQChi2` and degrees of freedom; whether R̂, ESS and the divergence
  checks passed, the number of modes and the ladder rung that passed (the retries change the
  sampler settings); the commit, the seed and the architecture; the weakly constrained
  parameters (`deltaRho1` to `3`, `scale`, `bkgrndCorr`) as nuisance parameters with their
  intervals, labelled as weakly identified.
- *Do not report:* a single value of a weakly constrained parameter as a physical quantity (a
  MAP of a multimodal region is the mode that run found); a chi² far below 1 as evidence of a
  good fit; a result found by trying seeds until one converges, without saying so (give the
  rate over seeds). The seed of SASDJ66 and SASDAP8 on macOS x86_64 is such a workaround.
- *Sensitivity checks that are safe:* the seed, the q range and binning, and the priors of the
  weakly constrained parameters; if `rhoE` and `c1` do not move, the claim about them is
  supported. Fixing the hydration-shell contrasts is an ablation to try: compare the widths of
  the intervals as well as the values, since fixing a nuisance parameter makes the others look
  too sure. Do not remove the per-draw fitted `scale`, background and `c1`: they define how the
  curve is scored.
