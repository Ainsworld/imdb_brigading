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
##         across all 10 categories).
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
##   MN -- NOT part of the M0-M3 inflation family at all: an
##         interval-censored (quantised) Normal on {1,...,10}, boundary
##         cells absorbing the ENTIRE outer tail. Included because
##         Beta-Binomial can only ever be as-wide-or-wider than a plain
##         Binomial (its own alpha+beta -> infinity limit) -- it structurally
##         cannot express a genuinely TIGHT consensus narrower than that.
##         A quantised Normal can. This also means MN can produce boundary
##         mass that looks superficially like M2's "extra votes" purely as
##         a ceiling/floor-censoring artefact of a wide-ish latent Normal
##         hitting a hard edge -- NOT a separate contamination process at
##         all. Comparing MN against M2 per title is a genuine, sharp check:
##         for any title where MN fits as well or better, "polarisation"
##         may just be censoring, not extra votes -- see 07's flagging of
##         this. MN is directly AIC/BIC-comparable to the rest (same
##         multinomial-over-10-cells likelihood) but is NOT nested in the
##         M0/M2/M3 chain (different parametric family), so it's excluded
##         from the LRT section of 04_compare_models.R.

library(tidyverse)
library(extraDistr)  # dbbinom()
source("R/00_db.R")

m <- 10L        # number of rating categories
size <- m - 1L  # Beta-Binomial size parameter (ratings 1..10 <-> 0..9)
eps <- 1e-12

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
  w <- c(1, exp(z1), exp(z10))
  w <- w / sum(w)
  list(p_none = w[1], pi1 = w[2], pi10 = w[3])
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
    MN = gaussian_pmf(params$mu, params$sigma)
  )
}

neg_loglik_multinom <- function(counts, p) {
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
    if (!is.null(fit) && (is.null(best) || fit$value < best$value)) best <- fit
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

fit_M1 <- function(counts) {
  nll <- function(par) {
    pi <- plogis(par[1]); xi <- plogis(par[2])
    neg_loglik_multinom(counts, cub_pmf(pi, xi))
  }
  fit <- fit_with_restarts(nll, inits = c(qlogis(0.5), qlogis(0.5)))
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

#' Interval-censored Normal -- see gaussian_pmf() and the header comment for
#' what this is and why it's here (NOT another inflation-family model; a
#' genuinely different generative story that can also produce boundary
#' mass, purely from a wide-ish latent trait hitting a hard ceiling/floor).
#' NOTE: `mu` here is the Normal's location on the NATIVE 1-10 rating
#' scale directly (e.g. 7.2), unlike M3's `mu`, which is the Beta-Binomial
#' mean as a 0-1 fraction -- same name, deliberately different meaning,
#' never compared to each other directly since each row's `params` list
#' only ever holds its own model's fields.
fit_MN <- function(counts) {
  nll <- function(par) {
    mu <- par[1]
    sigma <- exp(par[2])
    neg_loglik_multinom(counts, gaussian_pmf(mu, sigma))
  }
  fit <- fit_with_restarts(nll, inits = c(5.5, log(2)))
  tibble(
    model = "MN", k = 2L,
    loglik = -fit$value, converged = fit$convergence == 0,
    params = list(list(mu = fit$par[1], sigma = exp(fit$par[2])))
  )
}

# ---- per-title driver --------------------------------------------------------

fit_all_models <- function(counts, tconst, n_votes) {
  fits <- bind_rows(
    fit_M0(counts), fit_M1(counts), fit_M2(counts), fit_M3(counts), fit_MN(counts)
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
run_all_titles <- function() {
  histograms <- db_read_histograms()

  by_title <- histograms |>
    complete(tconst, rating = 1:10, fill = list(vote_count = 0)) |>
    group_by(tconst) |>
    arrange(rating, .by_group = TRUE) |>
    summarise(counts = list(vote_count), n_votes = sum(vote_count), .groups = "drop") |>
    filter(n_votes > 0)

  results <- by_title |>
    mutate(fit = pmap(list(counts, tconst, n_votes), \(counts, tconst, n_votes) {
      message("Fitting ", tconst, " (n = ", n_votes, ") ...")
      fit_all_models(counts, tconst, n_votes)
    })) |>
    pull(fit) |>
    bind_rows()

  write_csv(
    results |> select(-params),
    "data/processed/model_fits_summary.csv"
  )
  saveRDS(results, "data/processed/model_fits_full.rds")
  results
}

# Uncomment once script 02 has fetched at least some histograms into the DB:
fits <- run_all_titles()
