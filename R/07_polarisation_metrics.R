## 07_polarisation_metrics.R
##
## Re-expresses M2's 4 parameters (a, b, pi1, pi10) as four numbers a
## non-statistician can read, per Mark's own framing after watching 5,000
## titles fetch and playing with a manual 2/3-component blend on Twilight
## and a few others. His conclusion, which this script takes as settled
## rather than re-litigating: don't try to disentangle "divided audience"
## from "brigading" per title (both this project's identifiability
## analysis and a separate deep-dive conversation independently landed on
## the same call -- no per-vote timing data to anchor the split, and the
## two processes are literally nested in the limit as a Beta-Binomial's
## concentration -> 0). Instead: treat M2's extra-votes term as ONE thing,
## and characterise it plainly.
##
## The four numbers (Mark's own names, kept verbatim so they map directly
## onto conversation and any write-up):
##
##   core_mean            -- where the smooth Beta-Binomial consensus
##                            sits, 1-10 scale: 1 + 9*a/(a+b). The
##                            "ordinary audience opinion" anchor.
##   polarised_mean        -- where the EXTRA votes at 1 and 10 sit, as a
##                            pi1:pi10-weighted average of 1 and 10. NA
##                            when there's essentially no extra mass to
##                            average (see polarisation_floor below) --
##                            deliberately not a number computed from
##                            noise.
##   polarisation          -- pi1 + pi10: what share of ALL votes are the
##                            "extra" 1s/10s rather than the smooth
##                            consensus.
##   core_dispersion       -- NOT a or b in isolation (neither is
##                            individually interpretable without the
##                            other) -- the Beta-Binomial's own intraclass
##                            correlation, rho = 1 / (a + b + 1). This is
##                            a standard, already-named quantity in the
##                            overdispersion literature: rho -> 0 as
##                            a+b -> infinity (a Beta-Binomial's OWN limit,
##                            where it collapses to a plain Binomial --
##                            "everyone is essentially drawing from one
##                            shared p"), rho -> 1 as a+b -> 0 (maximal
##                            extra-binomial spread). Directly answers "how
##                            different is this from an infinite-beta
##                            shape" as one bounded 0-1 number.
##   polarised_divergence  -- polarised_mean - core_mean. The sign and
##                            size of this is the actual story: near zero
##                            means the extra 1s/10s just mirror the
##                            ordinary consensus (a passionate title, not a
##                            divided one); large in either direction means
##                            the extra votes disagree with the consensus
##                            in a specific direction.
##
## Two views, per Mark's spec:
##
##   1. core_mean vs polarised_mean -- do the "extra" voters agree with
##      the smooth consensus at all? Prior (Mark's, going in): often yes,
##      broadly correlated -- consistent with essentially all titles
##      having somewhat more 1s/10s than a pure Beta-Binomial predicts, not
##      just the contentious ones. The interesting titles are the
##      divergences, not the correlation itself.
##   2. polarised_divergence (y) vs core_dispersion (x), size = numVotes,
##      colour = polarisation -- the "where does the divergence actually
##      live" map: is it titles with a tight, confident consensus (low
##      core_dispersion) that the extra voters disagree with hardest? Or
##      loose-consensus titles where everything is a bit more contested
##      throughout?
##
## This deliberately does NOT attempt to label any title "brigaded" vs
## "genuinely divided" -- per Mark's own read, that's not resolvable from
## marginal vote counts alone, and this script's whole point is to give a
## map to look at rather than a classifier. See DECISIONS.md for the full
## reasoning.
##
## mn_vs_m2.csv (04_compare_models.R) is joined in below as a separate
## flag, but NOTE its meaning: MN now carries the SAME boundary-inflation
## term as M2 (a correction -- see 03_fit_models.R's header for why the
## first, inflation-free draft of MN made this comparison meaningless), so
## "MN beats M2" is NOT a reason to distrust a title's polarisation
## figure. It only flags that, for that title, the smooth CORE of the
## histogram is better modelled as a censored Normal than a
## Beta-Binomial -- a comment on core_mean's shape family, not on whether
## the extra votes are real.

library(tidyverse)
library(ggrepel)
source("R/03_fit_models.R")
source("R/05_visualise.R")  # load_bakeoff_data()

## Below this share of votes being "extra," polarised_mean is an average
## of a handful of noisy percentage points, not a meaningful location --
## NA is more honest than a number. Adjust freely; this is a judgement
## call, not a derived constant.
polarisation_floor <- 0.01

# ---- derive the four metrics from M2 ---------------------------------------

d <- load_bakeoff_data()

polarisation_metrics <- function(fits, floor = polarisation_floor) {
  fits |>
    filter(model == "M2") |>
    rowwise() |>
    mutate(
      a = params$a, b = params$b, pi1 = params$pi1, pi10 = params$pi10
    ) |>
    ungroup() |>
    mutate(
      ## Computed via the model-agnostic core_mean_from_pmf() (03_fit_models.R)
      ## rather than the closed-form Beta-Binomial mean, on principle: "core
      ## mean" should always be the observed weighted mean of the ratings the
      ## non-inflated part of the distribution generates, not a raw model
      ## parameter -- for Beta-Binomial the two are numerically identical
      ## (this line's answer doesn't change), but the closed form does NOT
      ## generalise to other core families (MN's mu, in particular, is not
      ## the mean of its own censored distribution -- see that function's
      ## doc comment), so this is the version to keep using if core_mean
      ## is ever computed from a title's winning model rather than always M2.
      core_mean       = core_mean_from_pmf(bb_pmf(a, b)),
      polarisation    = pi1 + pi10,
      polarised_mean  = if_else(
        polarisation > floor, (pi1 * 1 + pi10 * 10) / polarisation, NA_real_
      ),
      core_dispersion = 1 / (a + b + 1),
      polarised_divergence = polarised_mean - core_mean
    ) |>
    select(tconst, core_mean, polarised_mean, polarisation,
           core_dispersion, polarised_divergence, a, b, pi1, pi10)
}

metrics <- polarisation_metrics(d$fits) |>
  left_join(d$titles |> select(tconst, primaryTitle, startYear, titleType, numVotes, sample_source),
            by = "tconst")

## Caveat flag from 04_compare_models.R, if it's been run -- doesn't block
## this script if not (join just leaves mn_beats_m2 as NA), but strongly
## worth running 04 first so this flag is actually populated.
mn_vs_m2_path <- "data/processed/mn_vs_m2.csv"
if (file.exists(mn_vs_m2_path)) {
  metrics <- metrics |>
    left_join(read_csv(mn_vs_m2_path, show_col_types = FALSE) |> select(tconst, mn_beats_m2),
              by = "tconst")
} else {
  metrics$mn_beats_m2 <- NA
  message("Note: ", mn_vs_m2_path, " not found -- run 04_compare_models.R first ",
          "to populate the 'might just be a ceiling effect' flag below.")
}

write_csv(metrics, "data/processed/polarisation_metrics.csv")

message(
  nrow(metrics), " titles with an M2 fit. ",
  sum(!is.na(metrics$polarised_mean)), " have polarisation > ",
  polarisation_floor * 100, "% (a computable polarised_mean); ",
  sum(metrics$polarisation <= polarisation_floor, na.rm = TRUE), " are essentially unpolarised."
)
if (!all(is.na(metrics$mn_beats_m2))) {
  message(
    sum(metrics$mn_beats_m2, na.rm = TRUE), " of those titles are flagged where a censored-Normal ",
    "core (MN) fits at least as well as M2's Beta-Binomial core -- this is a comment on core_mean's ",
    "shape family, not a reason to doubt polarisation/polarised_mean (MN estimates its own extra ",
    "votes too)."
  )
}

# ---- view 1: core mean vs polarised mean -----------------------------------

view1_data <- metrics |> filter(!is.na(polarised_mean))

label1 <- view1_data |> slice_max(abs(polarised_divergence), n = 15, with_ties = FALSE)

core_vs_polarised_plot <- ggplot(view1_data, aes(core_mean, polarised_mean)) +
  geom_abline(slope = 1, intercept = 0, linetype = "dashed", colour = "grey50") +
  geom_point(aes(size = numVotes, colour = polarisation), alpha = 0.65) +
  geom_text_repel(
    data = label1, aes(label = paste0(primaryTitle, " (", startYear, ")")),
    size = 3, max.overlaps = 30, segment.size = 0.3
  ) +
  scale_colour_viridis_c(name = "Polarisation\n(share of extra 1s/10s)", labels = scales::percent) +
  scale_size_continuous(name = "Votes", labels = scales::comma, range = c(1, 8)) +
  coord_fixed(xlim = c(1, 10), ylim = c(1, 10)) +
  labs(
    title = "Do the 'extra' 1s/10s agree with the smooth consensus?",
    subtitle = paste0(
      "Dashed line = perfect alignment. ", nrow(view1_data), " titles with polarisation > ",
      polarisation_floor * 100, "%. Off the line = the extra voters disagree with the crowd."
    ),
    x = "Core mean (smooth Beta-Binomial consensus)",
    y = "Polarised mean (weighted avg. of the extra 1s/10s)"
  ) +
  theme_minimal(base_size = 12)

ggsave("data/processed/core_vs_polarised_mean.png", core_vs_polarised_plot,
       width = 10, height = 8, dpi = 150)

# ---- view 2: where the divergence lives ------------------------------------

view2_data <- metrics |> filter(!is.na(polarised_divergence))

label2 <- view2_data |> slice_max(abs(polarised_divergence), n = 15, with_ties = FALSE)

divergence_map_plot <- ggplot(view2_data, aes(core_dispersion, polarised_divergence)) +
  geom_hline(yintercept = 0, linetype = "dashed", colour = "grey50") +
  geom_point(aes(size = numVotes, colour = polarisation), alpha = 0.65) +
  geom_text_repel(
    data = label2, aes(label = paste0(primaryTitle, " (", startYear, ")")),
    size = 3, max.overlaps = 30, segment.size = 0.3
  ) +
  scale_colour_viridis_c(name = "Polarisation\n(share of extra 1s/10s)", labels = scales::percent) +
  scale_size_continuous(name = "Votes", labels = scales::comma, range = c(1, 8)) +
  labs(
    title = "Where the divergence lives",
    subtitle = "Does a tight consensus (low core_dispersion) get contradicted harder by the extra voters?",
    x = "Core dispersion (rho -- 0 = binomial-tight consensus, 1 = maximally loose)",
    y = "Polarised divergence (polarised mean - core mean)"
  ) +
  theme_minimal(base_size = 12)

ggsave("data/processed/divergence_map.png", divergence_map_plot,
       width = 10, height = 8, dpi = 150)

message(
  "Plots written to data/processed/core_vs_polarised_mean.png and divergence_map.png. ",
  "Underlying data in data/processed/polarisation_metrics.csv."
)

# core_vs_polarised_plot   # uncomment to display interactively
# divergence_map_plot      # uncomment to display interactively
