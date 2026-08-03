## 03_fit_models.R
##
## Candidate functional forms for a single title's 1-10 vote histogram,
## fit by maximum likelihood (fast frequentist pass, per Mark's steer --
## Bayesian/hierarchical pooling is a deliberate later stage, not this one).
##
## All four models share one likelihood family (multinomial over 10 cells),
## so AIC/BIC are directly comparable. Each is implemented as an explicit,
## from-scratch log-likelihood rather than wrapping an external package's
## fitting function (e.g. the CUB package) verbatim -- this keeps every
## assumption visible and inspectable, and means the whole harness only
## depends on `extraDistr` for the Beta-Binomial pmf, nothing else exotic.
##
##   M0 -- shifted Beta-Binomial only.
##         The "smooth thing": genuinely no boundary inflation.
##
##   M1 -- CUB (feeling + uncertainty), Piccolo's shifted-Binomial +
##         Uniform mixture. An off-the-shelf ordinal-rating comparator,
##         included because it's the standard alternative in the ordinal-
##         data literature, not because we expect it to win here (it has no
##         boundary-specific term at all, just a flat uniform "noise" floor
##         across all 10 categories). NOTE: fit_M1's optimiser initialisation
##         had a real bug -- caught visually on Shawshank's plot, a perfectly
##         flat pi=0 fit for a title with >50% of votes at rating 10 -- see
##         fit_M1's own doc comment for the mechanism and fix. Any win-rate
##         table computed before that fix understates M1's true win share.
##
##   M2 -- Beta-Binomial + free inflation at 1 and 10 (pi1, pi10 estimated
##         independently per title). This is the original ChatGPT/Gemini
##         spec. Known weakness (flagged before this was built): pi1/pi10
##         and the Beta-Binomial's own boundary density trade off against
##         each other, so per-title estimates of "how much is contamination"
##         are not trustworthy in isolation. Still worth fitting per-title
##         here as the natural nested comparison against M3.
##
##   M3 -- Beta-Binomial + inflation at 1 and 10, where the inflation log-
##         odds are themselves linear in the Beta-Binomial's own mean mu.
##         This operationalises "some regular people just give extreme
##         ratings as a function of how good/bad the film already is" as
##         part of the smooth-shape family, rather than as a free residual.
##         Whatever's left over after M3 is the closest thing in this
##         solo-title framework to a genuine outlier signal -- though the
##         honest version of that comparison only becomes identifiable once
##         these are pooled across the full sample (later stage, not here).
##
## RESULT OF THE BAKE-OFF (500 titles, see DECISIONS.md): M2 wins 76.2%
## (AIC) / 80.4% (BIC), M3's extra mu-linkage mostly doesn't earn its
## complexity (6.2% -> 2.0%, AIC to BIC -- exactly what BIC's harsher
## per-parameter penalty should do to a refinement that's mostly chasing
## noise). Mark's own read after watching 5,000 titles fetch and playing
## with a manual 2/3-component blend on Twilight etc.: don't try to
## disentangle "divided audience" from "brigading" per title -- both this
## project's own identifiability analysis and a separate deep-dive
## conversation independently concluded the same thing (no per-vote timing
## data to anchor it, and the two processes are literally nested in the
## limit as a Beta-Binomial's concentration -> 0). Pivot: treat M2's
## inflation as ONE thing, and re-express its 4 parameters as something a
## non-statistician can read -- see R/07_polarisation_metrics.R for
## core_mean / polarised_mean / polarisation / core_dispersion, and the two
## scatterplots built from them.
##
##   MN -- a Normal-core variant of M2, NOT a standalone competitor to the
##         whole inflation idea. Interval-censored (quantised) Normal for
##         the "core" shape, PLUS the SAME boundary-inflation mechanism as
##         M2 (softmax3 pi1/pi10, added on top of the core, exactly as in
##         M2/M3). Same k = 4 as M2.
##
##         This is a deliberate correction of the first draft (see
##         DECISIONS.md for the full note) -- that version was a plain
##         censored Normal with NO inflation term at all, which made the
##         AIC comparison against M2 pointless: any title with a real
##         boundary spike would make M2 win purely because only M2 could
##         place mass there. That confounds two different questions --
##         "does this title need an inflation term at all" (already
##         answered per-title by the M0->M2 LRT in 04_compare_models.R)
##         and "which family fits the smooth middle better" -- into one
##         number that couldn't actually distinguish them. A Normal with
##         nothing to handle 1s and 10s was answering a question nobody
##         was asking.
##
##         With inflation added to both models alike, MN vs M2 on AIC now
##         isolates ONE clean question: given the SAME mechanism for the
##         boundary spike, is the smooth middle-of-histogram shape better
##         explained by a Beta-Binomial or by a censored Normal?
##         Beta-Binomial's alpha+beta -> infinity limit is exactly a
##         Binomial -- its tightest possible shape -- so a title with a
##         genuinely TIGHTER-than-Binomial consensus is exactly where MN
##         should win.
##
##         IMPORTANT: because both models now carry their own boundary
##         inflation term, "MN beats M2" is no longer evidence that a
##         title's polarisation is fake or just a ceiling effect (that was
##         the old, now-superseded framing, back when MN had no inflation
##         term of its own). It only says the CORE shape is better modelled
##         as a censored Normal than a Beta-Binomial -- the extra-votes
##         term is present and estimated in both models alike, so MN
##         winning says nothing about whether that term is real.
##
##         Still excluded from the M0/M2/M3 LRT chain (different core
##         family, not nested with Beta-Binomial), so AIC/BIC
##         (04_compare_models.R) remains the only valid comparison.
##
##   M4 -- M2 plus a THIRD, "mid-peak" inflation location, testing Mark's
##         anchoring hypothesis: watching the core-only overlay plot
##         (fitted_core_probs()), some titles (8 1/2 Weeks, The House of
##         Black and White, ...) show a modal spike neither M2's
##         Beta-Binomial nor MN's censored Normal core ever quite reaches
##         -- MN gets closer some of the time but "never makes it,"
##         because its core still has to fit the WHOLE shape, which
##         generally does look Beta-Binomial-like.
##
##         FIRST DRAFT (superseded, see DECISIONS.md for the full story):
##         the mid-peak's location was FIXED at the histogram's own
##         observed mean, held out of the likelihood entirely, so it only
##         cost 1 extra degree of freedom (the weight, piA) rather than 2.
##         That turned out to be a real mistake, not a shortcut: fixing
##         the location to a statistic computed from the SAME data being
##         fit smuggles in a free look at the data at zero DF cost --
##         closer to fitting a regression knot at the sample mean than to
##         a genuine, independently-motivated hypothesis test. It won on
##         AIC for ~90% of titles, which Mark correctly read as too good
##         to be a real, sparse psychological effect rather than an
##         artefact of the reverse-engineered location.
##
##         CURRENT DESIGN: the mid-peak's location is now a genuinely FIT
##         parameter (`mid_peak_loc`) -- initialised at the histogram's own
##         observed mean (a reasonable starting guess, nothing more), not
##         fixed there. It correctly costs 2 degrees of freedom over M2
##         (location + weight), not 1. `piM`, the mid-peak's vote-weight,
##         stays capped at M4_MID_PEAK_MAX (10%, Mark's continued
##         constraint "for now") via the same scaled-logistic transform as
##         before, carved off first, with the remaining budget split
##         between {no inflation, extra 1s, extra 10s} via the same
##         softmax3() M2 uses. `mid_peak_loc` is constrained to (1, 10) via
##         a logistic transform too -- purely a numerical-validity
##         requirement (mid_peak_pmf() splits weight between the two
##         nearest INTEGER ratings, which only makes sense on-scale), not a
##         hypothesis-driven restriction; the underlying optimiser
##         parameter is otherwise free, matching Mark's own framing ("its
##         value can be anything").
##
##         M2 is still exactly the piM = 0 special case of M4 (true for
##         ANY mid_peak_loc, since piM = 0 zeroes out its whole
##         contribution) -- so M2 -> M4 is still a genuinely nested,
##         proper likelihood-ratio test in 04_compare_models.R, now 2 df
##         rather than 1, directly answering Mark's own question: does
##         this extra flexibility earn its keep, or is it chasing noise
##         the way M3's did?
##
##         Per Mark's explicit instruction, `07_polarisation_metrics.R`'s
##         `core_mean` is now built from M4 (not M2), defined as the
##         Beta-Binomial core PLUS the mid-peak component combined -- the
##         logic being that "removal" should only ever mean removing the
##         boundary-polarised votes (pi1/pi10), not the mid-peak, which
##         Mark treats as a real (if mechanistically uncertain) feature of
##         the honest consensus rather than contamination. See 07's own
##         header for the full reasoning.
##
##   M5 -- M2 with its Beta-Binomial core "tempered" by a power exponent
##         gamma: p_gamma(k) ∝ [BB(k; a, b)]^gamma, renormalised over the
##         10 cells, THEN the SAME softmax3() boundary-inflation mechanism
##         as M2 layered on top. gamma = 1 recovers M2's core exactly, for
##         ANY a, b -- so M2 -> M5 is a genuinely nested, valid 1-df
##         likelihood-ratio test, same status as M2 -> M4's 2-df test.
##
##         Built directly in response to the M4 discomfort: M4's free
##         `mid_peak_loc` can relocate mass ANYWHERE, which means it can
##         patch not just a genuine off-mode phenomenon but also plain
##         Beta-Binomial-vs-reality misspecification, wherever that
##         happens to bite for a given title -- a generic flexibility
##         problem, not a specific test of anything. Tempering has no
##         location parameter at all: gamma can only sharpen (>1) or
##         flatten (<1) the peak the Beta-Binomial's OWN (a,b) already
##         imply. It cannot move mass anywhere else, so it cannot silently
##         absorb an off-mode misfit the way M4 can -- if M5 closes most of
##         M2's gap with M4 while leaving the same specific titles behind
##         (Mark's own examples: My Mom Jayne, Senna -- titles where M2 and
##         M4 visibly disagree), that's real evidence those titles have a
##         genuine off-mode feature, not just an under-sharpened peak.
##
##         Mark's own prior, going in: gamma < 1 (flattening) is probably
##         near-redundant with what (a,b) can already do alone (lower
##         alpha+beta already gives a more dispersed Beta-Binomial) --
##         gamma > 1 (sharpening BEYOND anything (a,b) alone can reach,
##         since alpha+beta -> infinity's limit is already the tightest a
##         Beta-Binomial can get, a plain Binomial) is where this should
##         actually earn its keep. fit_M5() originally tried multiple
##         starting values either side of gamma = 1 to guard against a
##         one-sided local-optimum trap (same practice as M1's xi, MN's
##         mu, M4's piM) -- DROPPED per Mark's request once a synthetic
##         pre-check showed gamma converging to the same value regardless
##         of starting point, unlike those other parameters' confirmed
##         pathologies. Single start now, same optim() cost as M0/M2/M3.

library(tidyverse)
library(extraDistr)  # dbbinom()
source("R/00_db.R")

m <- 10L        # number of rating categories
size <- m - 1L  # Beta-Binomial size parameter (ratings 1..10 <-> 0..9)
eps <- 1e-12
e1  <- c(1, rep(0, m - 1))  # indicator vector for rating 1, used by M2/M3/M4/MN
e10 <- c(rep(0, m - 1), 1)  # indicator vector for rating 10, used by M2/M3/M4/MN

# ---- shared helpers --------------------------------------------------------

bb_pmf <- function(a, b) {
  # f(1..10) from a shifted Beta-Binomial(size = 9, alpha = a, beta = b)
  extraDistr::dbbinom(0:size, size = size, alpha = a, beta = b)
}

cub_pmf <- function(pi, xi) {
  # Piccolo's CUB pmf: shifted-Binomial "feeling" + Uniform "uncertainty"
  r <- 1:m
  feeling <- choose(size, r - 1) * (1 - xi)^(r - 1) * xi^(size - (r - 1))
  pi * feeling + (1 - pi) * (1 / m)
}

## Interval-censored ("quantised") Normal over ratings 1..10: an ordinary
## Normal(mu, sigma) latent trait, cut at the half-integers (1.5, 2.5, ...,
## 8.5) for the 8 interior categories, with the two BOUNDARY categories
## (1 and 10) absorbing the entire outer tail rather than being cut off at
## 0.5/10.5 -- this is the standard "ordered probit" discretisation, and
## the "absorb the outer tail" choice is exactly the ceiling/floor-effect
## decision flagged in the header comment: it's what lets a merely wide
## (not bimodal) latent Normal produce real extra mass at 1 and 10, with
## no separate contamination term at all. Verified by hand (not just
## assumed) that this sums to 1 across a range of mu/sigma, including
## degenerate-looking cases (sigma so small the whole mass lands in one
## cell; sigma so large that only the two boundary cells get anything).
gaussian_pmf <- function(mu, sigma) {
  cuts  <- seq(1.5, 9.5, by = 1)  # 9 interior cut points -- 10 categories need 9 boundaries
  upper <- pnorm(c(cuts, Inf), mu, sigma)
  lower <- pnorm(c(-Inf, cuts), mu, sigma)
  upper - lower
}

softmax3 <- function(z1, z10) {
  # {no contamination, extra-1s, extra-10s} as a 3-way softmax with the
  # "no contamination" category fixed at reference log-odds 0. Guarantees
  # pi1, pi10 >= 0 and pi1 + pi10 <= 1 for any real z1, z10.
  #
  # Root cause of a real crash: this used to be `w <- c(1, exp(z1),
  # exp(z10)); w <- w / sum(w)` -- textbook-unstable softmax. If BFGS's
  # line search (unbounded, no reason not to) pushes z1 or z10 past ~710,
  # exp() overflows to Inf; `Inf / Inf` in R is NaN, not an error, so
  # optim() happily returns a "successful" fit with $value = NaN rather
  # than throwing -- which then broke fit_with_restarts()'s own
  # `fit$value < best$value` comparison (NA where TRUE/FALSE was needed),
  # crashing the ENTIRE 5,043-title parallel run ~8% of the way through on
  # one bad title. Fixed the standard way: subtract the max logit before
  # exponentiating (mathematically identical -- softmax is shift-invariant
  # -- but now the largest shifted logit is always exactly 0, so exp()
  # never overflows; the smallest can safely underflow to 0, which is a
  # correct, harmless answer, unlike Inf/NaN).
  z <- c(0, z1, z10) - max(0, z1, z10)
  w <- exp(z)
  w <- w / sum(w)
  list(p_none = w[1], pi1 = w[2], pi10 = w[3])
}

## M5's power-tempering: p_gamma(k) ∝ [f(k)]^gamma, renormalised over the
## 10 cells. Deliberately NOT computed as the naive `core <- f^gamma;
## core / sum(core)` -- that underflows to an all-zero vector (0/0 = NaN)
## whenever gamma pushes every f^gamma entry below double-precision's
## smallest representable value, which BFGS's unbounded line search can
## reach for a large enough gamma (log(gamma) itself would need to
## overflow exp(), i.e. > ~710, to hit this exactly -- rare, but this is
## the SAME class of bug as softmax3()'s (see its own comment): a
## numerically-unstable normalisation that's mathematically fine but can
## silently produce NaN under an aggressive optimiser. Fixed the same way
## -- work in log-space and subtract the max shifted log-weight before
## exponentiating, so the largest entry is always exactly exp(0) = 1 and
## nothing can overflow; only genuinely-infinite gamma (not just large)
## can still produce NaN here, which neg_loglik_multinom()'s existing
## `!is.finite(p)` guard already catches and converts to a safe Inf.
## `pmax(f, eps)` guards log(0) for any rating cell dbbinom() returns as
## an exact zero (possible at extreme a/b), so log_f is always finite.
temper_pmf <- function(f, gamma) {
  log_f <- log(pmax(f, eps))
  z <- gamma * log_f
  z <- z - max(z)
  w <- exp(z)
  w / sum(w)
}

## Point-mass pmf for M4's mid-peak inflation component: all its weight
## split between the two integer ratings nearest `loc`, in proportion to
## distance -- e.g. loc 7.8 puts 0.8 on rating 8 and 0.2 on rating 7.
## `loc` is now a genuinely FIT parameter (see fit_M4()) initialised at,
## not fixed at, the histogram's own observed mean -- this function
## itself is agnostic to that; it just needs any location on the 1-10
## scale. Guards the edge case where `loc` lands exactly on (or, via
## floating-point rounding of an extreme logistic-transform input,
## effectively at) the top of the scale (frac = 0, floor_r == ceil_r
## after the min() clamp) by accumulating into the same cell rather than
## overwriting.
mid_peak_pmf <- function(loc) {
  floor_r <- floor(loc)
  frac    <- loc - floor_r
  ceil_r  <- min(floor_r + 1, m)
  pmf <- rep(0, m)
  pmf[floor_r] <- pmf[floor_r] + (1 - frac)
  pmf[ceil_r]  <- pmf[ceil_r] + frac
  pmf
}

# Given a fitted model's name and its params list (as stored in the `params`
# list-column produced below), return the length-10 fitted probability
# vector for ratings 1:10. Shared by 04_compare_models.R (posterior-predictive
# overlays) and 05_visualise.R (per-title browser / Shiny app) so there's one
# definition of "what does this model predict" rather than two copies that
# can drift apart.
fitted_probs <- function(model, params) {
  switch(model,
    M0 = bb_pmf(params$a, params$b),
    M1 = cub_pmf(params$pi, params$xi),
    M2 = {
      f <- bb_pmf(params$a, params$b)
      c(params$pi1 + (1 - params$pi1 - params$pi10) * f[1],
        (1 - params$pi1 - params$pi10) * f[2:9],
        params$pi10 + (1 - params$pi1 - params$pi10) * f[10])
    },
    M3 = {
      f <- bb_pmf(params$a, params$b)
      c(params$pi1 + (1 - params$pi1 - params$pi10) * f[1],
        (1 - params$pi1 - params$pi10) * f[2:9],
        params$pi10 + (1 - params$pi1 - params$pi10) * f[10])
    },
    MN = {
      f <- gaussian_pmf(params$mu, params$sigma)
      c(params$pi1 + (1 - params$pi1 - params$pi10) * f[1],
        (1 - params$pi1 - params$pi10) * f[2:9],
        params$pi10 + (1 - params$pi1 - params$pi10) * f[10])
    },
    M4 = {
      f <- bb_pmf(params$a, params$b)
      p_none <- 1 - params$pi1 - params$pi10 - params$piM
      p_none * f + params$pi1 * e1 + params$pi10 * e10 +
        params$piM * mid_peak_pmf(params$mid_peak_loc)
    },
    M5 = {
      f <- bb_pmf(params$a, params$b)
      core <- temper_pmf(f, params$gamma)
      c(params$pi1 + (1 - params$pi1 - params$pi10) * core[1],
        (1 - params$pi1 - params$pi10) * core[2:9],
        params$pi10 + (1 - params$pi1 - params$pi10) * core[10])
    }
  )
}

#' Same idea as fitted_probs(), but with the boundary-inflation term's
#' CONTRIBUTION removed rather than the bare core renormalised to sum to 1
#' on its own -- scaled by the model's own `1 - pi1 - pi10` (its
#' "p_none"), the SAME scaling the core gets inside the full mixture. The
#' returned vector does NOT sum to 1 for M2/M3/MN (it sums to p_none) --
#' deliberately: the point is for this curve to sit at the SAME SCALE as
#' fitted_probs()'s full-mixture curve everywhere, so the two only
#' visibly diverge where the inflation term actually adds mass -- ratings
#' 1 and 10, nowhere else. An earlier version renormalised the bare core
#' pmf to sum to 1 on its own, which shifted the whole curve upward
#' relative to both the full fit and the observed data across every
#' rating, not just the boundary cells -- Mark caught this directly: "the
#' visual effect should be a simple divergence at the 1 + 10 points," not
#' a gap running the whole width of the plot. For M0/M1 (no inflation
#' term at all, p_none = 1 implicitly) this is identical to fitted_probs().
#'
#' NOTE for M4 specifically: this strips OUT the mid-peak term too (pi1,
#' pi10, AND piM all removed), unlike `core_mean` in
#' `07_polarisation_metrics.R`, which now deliberately KEEPS the mid-peak
#' as part of "core." These are different questions on purpose -- this
#' function asks "how much is the naked Beta-Binomial/Normal family
#' leaning on ANY inflation to fit the data" (the diagnostic this plot was
#' built for); `core_mean` asks "where does the honest, non-boundary-
#' polarised consensus sit" (a reporting question, per Mark's own framing
#' that only the 1s/10s should count as removed).
#'
#' NOTE for M5: "core" here is the TEMPERED Beta-Binomial (f^gamma,
#' renormalised) with only the boundary inflation stripped -- gamma itself
#' stays baked into the core shape, since tempering isn't a form of
#' inflation in the M2/M4 sense (no separate vote-share parameter, no
#' location of its own) -- it's a reshaping of the SAME core family.
fitted_core_probs <- function(model, params) {
  switch(model,
    M0 = bb_pmf(params$a, params$b),
    M1 = cub_pmf(params$pi, params$xi),
    M2 = (1 - params$pi1 - params$pi10) * bb_pmf(params$a, params$b),
    M3 = (1 - params$pi1 - params$pi10) * bb_pmf(params$a, params$b),
    MN = (1 - params$pi1 - params$pi10) * gaussian_pmf(params$mu, params$sigma),
    M4 = (1 - params$pi1 - params$pi10 - params$piM) * bb_pmf(params$a, params$b),
    M5 = {
      f <- bb_pmf(params$a, params$b)
      core <- temper_pmf(f, params$gamma)
      (1 - params$pi1 - params$pi10) * core
    }
  )
}

#' Weighted mean rating implied by a pmf over ratings 1:10. Does not need
#' to sum to 1 (normalises internally via the division), so this works
#' equally well on a bare core pmf (bb_pmf()/gaussian_pmf() output, sums
#' to 1) or a p_none-scaled core contribution (fitted_core_probs()'s
#' M2/M3/MN output, sums to p_none < 1) -- same answer either way, since
#' scaling both numerator and denominator by the same constant cancels.
#'
#' Always compute a "core mean" this way -- from the model's OWN core pmf
#' -- rather than reaching for a raw parameter that happens to be named
#' similarly. For Beta-Binomial (M0/M2/M3) this is numerically identical
#' to the textbook closed form (1 + size*a/(a+b)) -- just a different
#' route to the same number, included here for verification, not because
#' M2's own core_mean in 07_polarisation_metrics.R needed to change. It is
#' NOT generally identical to a raw parameter for other families: MN's own
#' `mu` is the mean of the UNCENSORED Normal, not the mean of the
#' discretised, boundary-absorbing distribution gaussian_pmf() actually
#' produces -- and now that fit_MN's `mu` is free to sit outside 1-10 (see
#' its own doc comment for why), the two can diverge substantially. Using
#' raw `mu` as a stand-in "core mean" for MN would be wrong; this function
#' is the correct, family-agnostic way to get it, whichever core family
#' ends up in use.
core_mean_from_pmf <- function(pmf) {
  sum((1:10) * pmf) / sum(pmf)
}

neg_loglik_multinom <- function(counts, p) {
  # Defensive guard, on top of the softmax3() fix: pmax(NaN, eps) returns
  # NaN, not eps -- R's pmax/pmin propagate NaN by default -- so if `p`
  # ever contains a NaN/Inf from a bad set of parameters (any future
  # numerical corner, not just the one already fixed in softmax3), the old
  # code would silently produce a NaN log-likelihood instead of erroring.
  # optim() doesn't treat a NaN objective as an error -- it can return a
  # "successful" fit with $value = NaN -- which then breaks
  # fit_with_restarts()'s own comparison. Returning Inf here instead is
  # the correct signal to optim() ("this point is invalid, move away from
  # it"), and Inf compares just fine, unlike NaN.
  if (any(!is.finite(p))) return(Inf)
  p <- pmax(p, eps)
  p <- p / sum(p)  # guard against tiny numerical drift
  -sum(counts * log(p))
}

# ---- model definitions ------------------------------------------------------
# Each fit_M*() takes a length-10 integer vector of counts (rating 1..10) and
# returns a tibble row: model, k (n free params), loglik, aic, bic, converged,
# plus model-specific parameter estimates in a named list-column.

fit_with_restarts <- function(nll_fn, inits, n_restarts = 3, seed_jitter = 0.5) {
  best <- NULL
  for (i in seq_len(n_restarts)) {
    start <- if (i == 1) inits else inits + rnorm(length(inits), 0, seed_jitter)
    fit <- tryCatch(
      optim(start, nll_fn, method = "BFGS", control = list(maxit = 500)),
      error = function(e) NULL
    )
    ## is.finite() guard is the direct fix for the crash Mark hit: optim()
    ## can return a "successful" result with a non-finite $value without
    ## ever throwing an R error, so tryCatch()'s error handler alone isn't
    ## enough -- this is what actually stops a NaN/Inf from ever being
    ## compared or accepted as `best`.
    if (!is.null(fit) && is.finite(fit$value) &&
        (is.null(best) || fit$value < best$value)) {
      best <- fit
    }
  }
  best
}

fit_M0 <- function(counts) {
  nll <- function(par) {
    a <- exp(par[1]); b <- exp(par[2])
    neg_loglik_multinom(counts, bb_pmf(a, b))
  }
  fit <- fit_with_restarts(nll, inits = c(log(2), log(2)))
  tibble(
    model = "M0", k = 2L,
    loglik = -fit$value, converged = fit$convergence == 0,
    params = list(list(a = exp(fit$par[1]), b = exp(fit$par[2])))
  )
}

#' CUB has a well-known optimiser pathology for exactly this reason: `pi`
#' (the feeling component's weight) has a degenerate local optimum at ~0
#' (pure Uniform) whenever the starting `xi` is badly matched to the data.
#' Near a badly-matched xi, INCREASING pi looks like it worsens the fit to
#' a local, first-order optimizer -- because the feeling shape it would be
#' upweighting doesn't resemble the data yet -- so pi collapses toward 0
#' instead of xi first moving to the right region and pi then growing.
#' Caught empirically: The Shawshank Redemption (tt0111161, 3.2M votes,
#' >50% of votes at rating 10) fit to a perfectly flat pi=0 Uniform(1/10)
#' line under the old single-symmetric-start-plus-narrow-jitter scheme --
#' visibly wrong for a distribution this concentrated, confirmed by
#' cub_pmf(0, xi) reducing to exactly 1/m for every cell regardless of xi.
#' The old scheme (inits = c(qlogis(0.5), qlogis(0.5)), jittered by only
#' +-0.5 SD) never explores xi far enough from 0.5 to escape this basin
#' for ANY meaningfully skewed title -- which is most successful titles,
#' not just extreme ones -- so this almost certainly wasn't a Shawshank-
#' specific fluke; re-run the corpus after this fix, since every prior M1
#' fit may be similarly degenerate and prior win-rate tables under-state
#' M1's true performance (a broken fit can only make AIC worse, never
#' better, so fixing it can only raise M1's win share).
#'
#' Fix: try several qualitatively different starting points rather than
#' jittering around one -- most importantly, a DATA-INFORMED xi. CUB's
#' feeling component is a shifted-Binomial(size = 9, p = 1 - xi) on
#' ratings 1:10, whose mean is `10 - 9*xi` -- inverting that from the
#' histogram's own empirical mean starts xi near the region the data
#' actually needs, rather than at the xi=0.5 (mean 5.5) a symmetric title
#' alone would suggest. Paired with a few different pi starting levels
#' (not just 0.5) and the old symmetric start kept as a fallback.
fit_M1 <- function(counts) {
  nll <- function(par) {
    pi <- plogis(par[1]); xi <- plogis(par[2])
    neg_loglik_multinom(counts, cub_pmf(pi, xi))
  }

  mean_rating <- sum(counts * seq_len(m)) / sum(counts)
  xi_hat <- min(max((10 - mean_rating) / 9, eps), 1 - eps)

  init_candidates <- list(
    c(qlogis(0.9), qlogis(xi_hat)),
    c(qlogis(0.7), qlogis(xi_hat)),
    c(qlogis(0.5), qlogis(xi_hat)),
    c(qlogis(0.5), qlogis(0.5))  # old default, kept as a fallback
  )
  candidate_fits <- init_candidates |>
    map(\(inits) fit_with_restarts(nll, inits = inits)) |>
    compact()
  fit <- candidate_fits[[which.min(map_dbl(candidate_fits, "value"))]]

  tibble(
    model = "M1", k = 2L,
    loglik = -fit$value, converged = fit$convergence == 0,
    params = list(list(pi = plogis(fit$par[1]), xi = plogis(fit$par[2])))
  )
}

fit_M2 <- function(counts) {
  nll <- function(par) {
    a <- exp(par[1]); b <- exp(par[2])
    sm <- softmax3(par[3], par[4])
    f <- bb_pmf(a, b)
    p <- c(sm$pi1 + sm$p_none * f[1],
           sm$p_none * f[2:9],
           sm$pi10 + sm$p_none * f[10])
    neg_loglik_multinom(counts, p)
  }
  fit <- fit_with_restarts(nll, inits = c(log(2), log(2), qlogis(0.05), qlogis(0.05)))
  sm <- softmax3(fit$par[3], fit$par[4])
  tibble(
    model = "M2", k = 4L,
    loglik = -fit$value, converged = fit$convergence == 0,
    params = list(list(
      a = exp(fit$par[1]), b = exp(fit$par[2]),
      pi1 = sm$pi1, pi10 = sm$pi10
    ))
  )
}

fit_M3 <- function(counts) {
  nll <- function(par) {
    a <- exp(par[1]); b <- exp(par[2])
    mu <- a / (a + b)
    z1  <- par[3] + par[4] * (1 - mu)
    z10 <- par[5] + par[6] * mu
    sm <- softmax3(z1, z10)
    f <- bb_pmf(a, b)
    p <- c(sm$pi1 + sm$p_none * f[1],
           sm$p_none * f[2:9],
           sm$pi10 + sm$p_none * f[10])
    neg_loglik_multinom(counts, p)
  }
  fit <- fit_with_restarts(nll, inits = c(log(2), log(2), qlogis(0.05), 0, qlogis(0.05), 0))
  a <- exp(fit$par[1]); b <- exp(fit$par[2]); mu <- a / (a + b)
  tibble(
    model = "M3", k = 6L,
    loglik = -fit$value, converged = fit$convergence == 0,
    params = list(list(
      a = a, b = b, mu = mu,
      c0_1 = fit$par[3], c1_1 = fit$par[4],
      c0_10 = fit$par[5], c1_10 = fit$par[6]
    ))
  )
}

#' M2 plus Mark's "mid-peak" component -- see the header comment for the
#' full motivation, including why this is a respecification of an earlier,
#' fixed-location draft that turned out to smuggle in a free look at the
#' data (see DECISIONS.md).
#'
#' `mid_peak_loc` (par[6]) is now a genuinely FIT parameter -- initialised
#' at the histogram's own observed mean (`loc_init` below), not fixed
#' there. Mapped through `1 + 9*plogis(.)` so it always lands strictly
#' inside (1, 10), a numerical-validity requirement for mid_peak_pmf()'s
#' nearest-integer split, not a hypothesis-driven restriction -- the
#' underlying optimiser parameter itself is unconstrained. `piM` (par[5]),
#' the mid-peak's vote-weight, is still mapped through a scaled logistic
#' (`M4_MID_PEAK_MAX * plogis(.)`) so it can never exceed Mark's
#' continued 10%-of-votes cap regardless of what the optimiser does with
#' it. `piM` is carved off FIRST, and the remaining budget (`1 - piM`) is
#' split between {no inflation, extra 1s, extra 10s} via the exact same
#' softmax3() M2 uses -- so pi1 + pi10 + piM + p_none always sums to
#' exactly 1, for any parameter values, with no risk of a negative p_none.
#'
#' M2 is still exactly the piM = 0 special case of this (true for ANY
#' mid_peak_loc, since piM = 0 zeroes out its whole contribution
#' regardless of location) -- so this is still genuinely nested over M2,
#' now a valid 2-df likelihood-ratio test (location + weight), unlike MN
#' -- see 04_compare_models.R.
#'
#' Same multi-start robustness practice as M1/MN's fixes: three starting
#' values for piM (roughly 0.5%, 5%, 9.5% of the 10% cap), all sharing the
#' SAME location start (the observed mean, per Mark's explicit choice --
#' not varied, unlike piM), rather than a single fixed start for piM --
#' mixture-weight parameters are exactly the kind of thing that collapses
#' to a corner (piM -> 0 or piM -> cap) under a badly-placed single start.
#' `loc_init`'s fraction is clamped away from exactly 0/1 before the
#' logit transform, guarding a real edge case this project has already
#' seen (near-unanimous titles like Felina, almost all votes at one
#' boundary) where the raw observed mean sits right at the scale's edge
#' and qlogis() would otherwise return +-Inf.

M4_MID_PEAK_MAX <- 0.1

fit_M4 <- function(counts) {
  mean_rating <- sum(counts * seq_len(m)) / sum(counts)
  loc_init_frac <- pmin(pmax((mean_rating - 1) / 9, eps), 1 - eps)
  loc_init <- qlogis(loc_init_frac)

  nll <- function(par) {
    a   <- exp(par[1]); b <- exp(par[2])
    piM <- M4_MID_PEAK_MAX * plogis(par[5])
    loc <- 1 + 9 * plogis(par[6])
    sm  <- softmax3(par[3], par[4])
    remaining <- 1 - piM
    f <- bb_pmf(a, b)
    p <- remaining * (sm$p_none * f + sm$pi1 * e1 + sm$pi10 * e10) +
      piM * mid_peak_pmf(loc)
    neg_loglik_multinom(counts, p)
  }

  init_candidates <- list(
    c(log(2), log(2), qlogis(0.05), qlogis(0.05), qlogis(0.05), loc_init),  # piM ~ 0.5% of votes
    c(log(2), log(2), qlogis(0.05), qlogis(0.05), qlogis(0.50), loc_init),  # piM ~ 5% of votes
    c(log(2), log(2), qlogis(0.05), qlogis(0.05), qlogis(0.95), loc_init)   # piM ~ 9.5% of votes
  )
  candidate_fits <- init_candidates |>
    map(\(inits) fit_with_restarts(nll, inits = inits)) |>
    compact()
  fit <- candidate_fits[[which.min(map_dbl(candidate_fits, "value"))]]

  piM <- M4_MID_PEAK_MAX * plogis(fit$par[5])
  loc <- 1 + 9 * plogis(fit$par[6])
  sm  <- softmax3(fit$par[3], fit$par[4])
  remaining <- 1 - piM
  tibble(
    model = "M4", k = 6L,
    loglik = -fit$value, converged = fit$convergence == 0,
    params = list(list(
      a = exp(fit$par[1]), b = exp(fit$par[2]),
      pi1 = remaining * sm$pi1, pi10 = remaining * sm$pi10,
      piM = piM, mid_peak_loc = loc
    ))
  )
}

#' M2 with the Beta-Binomial core "tempered" by a power exponent gamma --
#' see the header comment above for the full motivation (Mark's proposed
#' alternative to M4's free-floating mid-peak location). gamma is mapped
#' through exp() so it's unconstrained in the optimiser but always > 0;
#' gamma = 1 (par[3] = 0 = log(1)) recovers M2's core exactly, which is
#' also this function's first starting value.
#'
#' Single starting value (gamma = 1, i.e. M2's own core), relying on
#' fit_with_restarts()'s own 3 jittered restarts rather than the
#' multiple-qualitatively-different-starts scheme M1/MN/M4 needed --
#' DROPPED per Mark's explicit request once a synthetic pre-check (see
#' DECISIONS.md) showed BFGS converging to the SAME gamma from four very
#' different starting points (0.5, 1, 2, 4) on a test histogram, unlike
#' M1's xi or MN's mu, which had a genuine, confirmed one-sided
#' local-optimum trap. gamma appears to be a well-behaved, close-to-convex
#' parameter for this likelihood, not a corner-collapsing mixture weight,
#' so the extra 9 optim() calls/title the 4-candidate scheme cost weren't
#' earning their keep -- this cuts M5 from 12 to 3 optim() calls/title,
#' the same cost as M0/M2/M3. If a future corpus run turns up titles where
#' this single start clearly under-performs the old 4-candidate version
#' (compare loglik directly, it's the only way to tell), that's the signal
#' to reinstate multi-start, not a hunch either way.
fit_M5 <- function(counts) {
  nll <- function(par) {
    a     <- exp(par[1]); b <- exp(par[2])
    gamma <- exp(par[3])
    sm    <- softmax3(par[4], par[5])
    f     <- bb_pmf(a, b)
    core  <- temper_pmf(f, gamma)
    p <- c(sm$pi1 + sm$p_none * core[1],
           sm$p_none * core[2:9],
           sm$pi10 + sm$p_none * core[10])
    neg_loglik_multinom(counts, p)
  }

  fit <- fit_with_restarts(
    nll, inits = c(log(2), log(2), log(1), qlogis(0.05), qlogis(0.05))
  )

  a <- exp(fit$par[1]); b <- exp(fit$par[2]); gamma <- exp(fit$par[3])
  sm <- softmax3(fit$par[4], fit$par[5])
  tibble(
    model = "M5", k = 5L,
    loglik = -fit$value, converged = fit$convergence == 0,
    params = list(list(
      a = a, b = b, gamma = gamma,
      pi1 = sm$pi1, pi10 = sm$pi10
    ))
  )
}

#' Interval-censored Normal + the SAME boundary-inflation term as M2 -- see
#' gaussian_pmf() and the header comment above for what this is and why the
#' inflation term had to be added (a censored Normal with no way to place
#' mass at 1/10 couldn't be fairly compared to M2 at all). Structurally
#' this is "M2 with the Beta-Binomial core swapped for a censored Normal
#' core" -- same softmax3() inflation mechanism, same k = 4.
#' NOTE: `mu` here is the Normal's location on the NATIVE 1-10 rating
#' scale directly (e.g. 7.2), unlike M3's `mu`, which is the Beta-Binomial
#' mean as a 0-1 fraction -- same name, deliberately different meaning,
#' never compared to each other directly since each row's `params` list
#' only ever holds its own model's fields. `pi1`/`pi10` mean exactly the
#' same thing here as in M2/M3: estimated extra vote share at 1 and 10,
#' on top of the core.
#' `mu` is already fully unconstrained here (par[1] enters with an identity
#' transform, no clip to 1-10) -- gaussian_pmf() happily accepts mu outside
#' that range, and that's exactly what lets MN express a steep, accelerating
#' upslope for a heavily-skewed title: ratings 1-10 all sit in the rising
#' left tail of a Normal whose peak lies beyond 10, so density keeps
#' increasing all the way to the rating-10 cell, which then absorbs
#' whatever's left of the tail beyond 9.5. Mark's own hunch, watching the
#' fitted-vs-actual overlay: "I imagine Normal could do better if it were
#' allowed to have a mean outside of 1-10" -- it already is allowed to;
#' the question is whether the optimiser ever finds that region.
#'
#' It may well not have been: this had the SAME initialisation pathology
#' fit_M1 turned out to have -- a single, fixed, central start (mu=5.5)
#' plus a narrow jitter, which a gradient-based search may never carry far
#' enough from the middle of the scale to discover an outside-range mu
#' improves the fit, especially for a sharply peaked, high-vote title where
#' the likelihood surface is correspondingly sharp. Fixed the same way:
#' start from the histogram's own empirical mean/SD (which can already sit
#' outside 1-10 for a near-unanimous title) plus two deliberate probes
#' pushed further outside the range, alongside the old symmetric default
#' as a fallback -- keep whichever converges best.
fit_MN <- function(counts) {
  nll <- function(par) {
    mu <- par[1]; sigma <- exp(par[2])
    sm <- softmax3(par[3], par[4])
    f <- gaussian_pmf(mu, sigma)
    p <- c(sm$pi1 + sm$p_none * f[1],
           sm$p_none * f[2:9],
           sm$pi10 + sm$p_none * f[10])
    neg_loglik_multinom(counts, p)
  }

  mean_rating <- sum(counts * seq_len(m)) / sum(counts)
  var_rating  <- sum(counts * (seq_len(m) - mean_rating)^2) / sum(counts)
  sd_rating   <- sqrt(max(var_rating, eps))
  log_sigma0  <- log(max(sd_rating, eps))

  init_candidates <- list(
    c(mean_rating,     log_sigma0, qlogis(0.05), qlogis(0.05)),
    c(mean_rating + 2, log_sigma0, qlogis(0.05), qlogis(0.05)),  # probe beyond 1-10
    c(mean_rating - 2, log_sigma0, qlogis(0.05), qlogis(0.05)),  # probe beyond 1-10
    c(5.5,             log(2),     qlogis(0.05), qlogis(0.05))  # old default, kept as a fallback
  )
  candidate_fits <- init_candidates |>
    map(\(inits) fit_with_restarts(nll, inits = inits)) |>
    compact()
  fit <- candidate_fits[[which.min(map_dbl(candidate_fits, "value"))]]

  sm <- softmax3(fit$par[3], fit$par[4])
  tibble(
    model = "MN", k = 4L,
    loglik = -fit$value, converged = fit$convergence == 0,
    params = list(list(
      mu = fit$par[1], sigma = exp(fit$par[2]),
      pi1 = sm$pi1, pi10 = sm$pi10
    ))
  )
}

# ---- per-title driver --------------------------------------------------------

## Wrapped in its own tryCatch so ONE pathological title can never again
## take down an entire multi-thousand-title parallel run the way it just
## did -- that crash aborted the whole future_pmap() call ~8% of the way
## through 5,043 titles, losing everything already computed in that run.
## softmax3()'s overflow bug (see its own comment) is now fixed at the
## root, and fit_with_restarts()'s is.finite() guard should catch most
## remaining numerical corners -- but this is the backstop: if a title
## somehow still fails all the way through (every restart, every model),
## it's skipped with a logged message rather than crashing the batch.
## Skipped titles simply won't appear in the output -- compare
## `by_title$tconst` against `results$tconst` (or check the message log)
## to find and re-run them individually once this returns.
fit_all_models <- function(counts, tconst, n_votes) {
  fits <- tryCatch(
    bind_rows(
      fit_M0(counts), fit_M1(counts), fit_M2(counts), fit_M3(counts), fit_MN(counts),
      fit_M4(counts), fit_M5(counts)
    ),
    error = function(e) {
      message("SKIPPED ", tconst, " -- fitting failed: ", conditionMessage(e))
      tibble(model = character(), k = integer(), loglik = double(),
             converged = logical(), params = list())
    }
  )
  fits |>
    mutate(
      tconst = tconst, .before = 1,
      aic = 2 * k - 2 * loglik,
      bic = k * log(n_votes) - 2 * loglik
    )
}

# ---- batch runner --------------------------------------------------------

## Reads every fetched histogram from the DuckDB warehouse (00_db.R) as it
## stood at the last rehydrate_db() call -- NOT a live view of the .rds
## cache files themselves (that's read_all_cached_histograms(), 00_files.R).
## Call rehydrate_db() explicitly first if you've fetched more titles (wave
## 1, wave 2, fetch_missing()) since the last rehydrate -- this function
## deliberately doesn't do that for you, so a warehouse refresh is always a
## visible, separate step, not a side effect of fitting models.
## Every title's fit is completely independent of every other title's --
## no shared state, nothing sequential about it -- so this is an
## embarrassingly parallel loop, and by far the biggest lever available
## for speed. Each title now runs ~45 optim() calls across the 7 models
## (M0/M2/M3/M5 at 3 each; M4 at 9; M1/MN at 12 each, needing multi-start
## after their own confirmed initialisation-pathology fixes -- M5 tried
## multi-start too but dropped it once a synthetic pre-check showed no
## sign of the same pathology, see fit_M5()'s own doc comment);
## parallelising across titles is the direct countermeasure to that added
## cost, not just a generic speed-up.
##
## Uses `future`/`furrr` (`install.packages(c("future", "furrr"))` if not
## already installed) rather than `parallel::mclapply()`, because mclapply
## forks the process and is Unix/Mac-only -- it silently runs serially on
## Windows. `future::multisession` spins up background R processes and
## works cross-platform, and `future_pmap()` is close to a drop-in
## replacement for the plain `pmap()` this used to be.
##
## Progress display: plain message()s from background workers don't
## reliably stream into the console live under multisession -- they tend
## to arrive batched once results come back, not real-time. `progressr`
## (`install.packages("progressr")`) is specifically designed to signal
## progress FROM inside a future and relay it live to the main session,
## which plain message() doesn't guarantee -- so it replaces the earlier
## per-title message() entirely here, rather than sitting alongside it.
## Default handler is a plain text bar (`txtprogressbar`, no extra
## dependency beyond progressr itself) -- swap the `handlers(...)` line
## for `handlers("cli")` if you have the `cli` package and prefer its
## nicer live-updating bar.
library(furrr)
library(progressr)

run_all_titles <- function(workers = max(1, parallel::detectCores() - 1)) {
  histograms <- db_read_histograms()

  by_title <- histograms |>
    complete(tconst, rating = 1:10, fill = list(vote_count = 0)) |>
    group_by(tconst) |>
    arrange(rating, .by_group = TRUE) |>
    summarise(counts = list(vote_count), n_votes = sum(vote_count), .groups = "drop") |>
    filter(n_votes > 0)

  plan(multisession, workers = workers)
  message("Fitting ", nrow(by_title), " titles across ", workers, " worker processes ...")

  handlers("txtprogressbar")

  results <- with_progress({
    p <- progressor(steps = nrow(by_title))
    by_title |>
      mutate(fit = future_pmap(
        list(counts, tconst, n_votes),
        \(counts, tconst, n_votes) {
          p(sprintf("%s (%s votes)", tconst, scales::comma(n_votes)))
          fit_all_models(counts, tconst, n_votes)
        },
        .options = furrr_options(seed = TRUE)
      )) |>
      pull(fit) |>
      bind_rows()
  })

  plan(sequential)  # release the worker processes

  ## Surface any titles fit_all_models() had to skip (see its own tryCatch)
  ## rather than making Mark go looking for them.
  skipped <- setdiff(by_title$tconst, unique(results$tconst))
  if (length(skipped) > 0) {
    message(
      length(skipped), " title(s) skipped due to fitting failures -- see ",
      "'SKIPPED ...' messages above. tconsts: ", paste(skipped, collapse = ", ")
    )
    writeLines(skipped, "data/processed/failed_fits.txt")
  }

  write_csv(
    results |> select(-params),
    "data/processed/model_fits_summary.csv"
  )
  saveRDS(results, "data/processed/model_fits_full.rds")
  results
}

# Run this line yourself, deliberately, when you actually want to (re)fit
# the full corpus -- e.g. after fetching more titles, or after a model
# definition changes (as just happened for M1/MN/M4). Left commented out,
# not live, because 03_fit_models.R gets sourced from several other
# scripts purely for its function definitions (04_compare_models.R,
# 05_visualise.R, 07_polarisation_metrics.R -- and 04 now sources 05 too,
# which sources 03 again) -- an uncommented call here would silently
# trigger a full, expensive corpus refit (now parallelised, but still real
# CPU-hours) every time ANY of those scripts is merely sourced for its
# functions, overwriting model_fits_full.rds as a side effect nobody asked
# for in that moment.
 
if (FALSE) {
  fits <- run_all_titles()
} 
