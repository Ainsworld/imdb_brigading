## 04_compare_models.R
##
## Which functional form actually characterises these histograms best?
## Three complementary views, deliberately not just "lowest AIC wins":
##
##   1. Win-rate table (AIC and BIC separately, since BIC penalises M3's
##      extra parameters harder -- with ~500 titles this comparison itself
##      is informative about whether the added complexity is earning its
##      keep in general or only on a few high-vote titles). Also includes
##      MN (see 03_fit_models.R) -- a Normal-core variant of M2: same
##      boundary-inflation mechanism (softmax3 pi1/pi10) and same k = 4,
##      but a capable of expressing distributions TIGHTER than a Binomial,
##      which Beta-Binomial structurally cannot (its alpha+beta -> infinity
##      limit IS a Binomial). Because both models carry their own
##      inflation term, MN winning a title does NOT mean "M2's inflation
##      idea is wrong" or "it's just a ceiling effect" -- it means only
##      that, given the same boundary-spike mechanism, a censored Normal
##      fits the smooth middle of the histogram better than a
##      Beta-Binomial does for that title -- see the MN-vs-M2 count below.
##      Also includes M4 (see 03_fit_models.R) -- M2 plus a third,
##      "mid-peak" inflation location. Respecified after the first draft
##      (fixed at the observed mean, costing only 1 df) won ~90% of
##      titles -- too good to be real, and traced to smuggling in a free
##      look at the data (see DECISIONS.md). The location is now a
##      genuinely FIT parameter (initialised at, not fixed at, the
##      observed mean), correctly costing 2 degrees of freedom.
##      Also includes M5 (see 03_fit_models.R) -- M2 with its
##      Beta-Binomial core tempered by a power exponent gamma (gamma=1
##      recovers M2 exactly), Mark's alternative to M4 that adds sharpness
##      without a relocatable free mass -- the direct test of whether
##      "M2's peak just isn't tall enough" (which tempering CAN fix) is a
##      fair description of most titles' residual, versus "the peak sits
##      somewhere M2's own (a,b) wouldn't put it" (which only M4's free
##      location can fix).
##   2. Nested likelihood-ratio tests. M0/M2/M3 are nested (M0 subset of M2
##      with pi1=pi10=0, subset of M3 with c1_1=c1_10=0), M4 is ALSO nested
##      over M2 specifically (M2 is exactly M4's piM=0 case, for ANY
##      location), and M5 is ALSO nested over M2 (M2 is exactly M5's
##      gamma=1 case, for ANY a, b) -- LRT tells you, per title, whether
##      the extra flexibility is buying a statistically real improvement
##      in fit rather than just chasing noise in a 10-cell multinomial. MN
##      is deliberately EXCLUDED from this section -- it's not nested in
##      the M0/M2/M3/M4/M5 chain at all (different parametric family
##      entirely), so a likelihood-ratio test against it wouldn't have a
##      valid null distribution. AIC/BIC (section 1) is the only valid way
##      to compare MN against the others.
##   3. Fitted-vs-actual histogram overlays for a stratified subsample --
##      the graphical/posterior-predictive check that should override (1)
##      and (2) if a model wins on paper but visibly misses the shape.
##      Includes a second version with each model's boundary-inflation
##      term stripped out (core shape only) -- see fitted_core_probs() in
##      03_fit_models.R -- per Mark's own framing: the better model is the
##      one that needs LESS extra 1s/10s to reach a given level of fit.
##   4. Which kinds of titles does each model win, by rating level and
##      vote count -- a cross-tab, not just an aggregate win-rate.

library(tidyverse)
source("R/00_db.R")
source("R/03_fit_models.R")  # for bb_pmf(), cub_pmf(), softmax3(), fitted_probs()
source("R/05_visualise.R")   # for model_colours, so every plot in the project uses the same palette

## Reads from the DuckDB warehouse as of the last rehydrate_db() call, not
## live from disk -- run rehydrate_db() first if you've fetched more titles
## since then (see 00_db.R / 00_files.R).
fits <- readRDS("data/processed/model_fits_full.rds")
titles <- db_read_titles()

# ---- 1. win-rate tables ----------------------------------------------------

best_by <- function(fits, criterion) {
  fits |>
    filter(!model %in% c('M4')) |> 
    group_by(tconst) |>
    slice_min(order_by = .data[[criterion]], n = 1, with_ties = FALSE) |>
    ungroup() |>
    count(model, name = "n_titles_best") |>
    mutate(pct = round(100 * n_titles_best / sum(n_titles_best), 1))
}

win_table_aic <- best_by(fits, "aic")
win_table_bic <- best_by(fits, "bic")

message("Best model by AIC:"); print(win_table_aic)
message("Best model by BIC:"); print(win_table_bic)

## MN vs M2, specifically: SAME k (4 vs 4) and the SAME inflation
## mechanism now, so this comparison isolates one clean question -- given
## an identical boundary-spike term in both, does the smooth MIDDLE of the
## histogram fit better as a Beta-Binomial or as a censored Normal? This
## is deliberately NOT a test of whether polarisation is "real" -- both
## models estimate their own pi1/pi10, so a title where MN wins still has
## its own extra-votes estimate, just built on a different core shape.
## Read a title flagged here as "the core-shape story --Beta-Binomial vs
## Normal-- is closer than usual for this title," not as a reason to
## doubt its polarisation figure from 07_polarisation_metrics.R.
mn_vs_m2 <- fits |>
  filter(model %in% c("M2", "MN")) |>
  select(tconst, model, aic) |>
  pivot_wider(names_from = model, values_from = aic) |>
  mutate(mn_beats_m2 = MN < M2)

message(
  "Titles where MN (censored Normal + inflation) beats M2 (Beta-Binomial + inflation) on AIC: ",
  sum(mn_vs_m2$mn_beats_m2, na.rm = TRUE), " / ", nrow(mn_vs_m2),
  " -- means the smooth core fits better as a Normal for these, not that their polarisation is spurious."
)
write_csv(mn_vs_m2, "data/processed/mn_vs_m2.csv")

## Mark's own visual read of the overlay plot: MN "wins, though rarely
## decisively." Quantify that rather than just eyeballing it -- median
## |AIC gap| to the runner-up, split by who actually won.
mn_vs_m2_margins <- mn_vs_m2 |> mutate(margin = abs(MN - M2))

message(
  "Median AIC margin when MN wins: ",
  round(median(mn_vs_m2_margins$margin[mn_vs_m2_margins$mn_beats_m2], na.rm = TRUE), 2),
  "  |  when M2 wins: ",
  round(median(mn_vs_m2_margins$margin[!mn_vs_m2_margins$mn_beats_m2], na.rm = TRUE), 2),
  " (bigger margin = more decisive win; near-zero means the two are practically indistinguishable for that title)"
)

# delta-AIC relative to the best model, per title -- shows not just "who
# wins" but by how much, and whether a losing model is close or way off
delta_aic <- fits |>
  group_by(tconst) |>
  mutate(delta_aic = aic - min(aic)) |>
  ungroup()

# ---- 2. nested likelihood-ratio tests --------------------------------------
# M0 -> M2 adds 2 df (pi1, pi10 freed from zero)
# M2 -> M3 adds 2 df (c1_1, c1_10 freed from zero) -- note M3 has MORE total
# params (6) than M2 (4), but M2 is recovered from M3 by fixing c1_1=c1_10=0,
# so the LRT direction is M2 (restricted) vs M3 (full), 2 df.
# M2 -> M4 adds 2 df (piM AND mid_peak_loc both freed from M2's implicit
# piM=0 -- the location is now genuinely fit, not fixed/data-derived, so
# unlike the first draft it DOES count as a parameter). This is the direct
# test of Mark's own question: does the mid-peak component earn its 2
# extra degrees of freedom, or is it chasing noise the way M3's extra 2
# df mostly didn't?
# M2 -> M5 adds 1 df (gamma freed from M2's implicit gamma=1) -- the
# tempering alternative to M4: sharpens/flattens M2's OWN peak in place,
# no relocatable mass, so a win here specifically supports "the peak just
# needed to be sharper," not "the peak needed to move."

lrt_table <- fits |>
  select(tconst, model, loglik) |>
  pivot_wider(names_from = model, values_from = loglik) |>
  mutate(
    lr_stat_M0_M2 = 2 * (M2 - M0),
    p_M0_M2       = pchisq(lr_stat_M0_M2, df = 2, lower.tail = FALSE),
    lr_stat_M2_M3 = 2 * (M3 - M2),
    p_M2_M3       = pchisq(lr_stat_M2_M3, df = 2, lower.tail = FALSE),
    lr_stat_M2_M4 = 2 * (M4 - M2),
    p_M2_M4       = pchisq(lr_stat_M2_M4, df = 2, lower.tail = FALSE),
    lr_stat_M2_M5 = 2 * (M5 - M2),
    p_M2_M5       = pchisq(lr_stat_M2_M5, df = 1, lower.tail = FALSE)
  )

message(
  "Titles where M2 beats M0 at p < .05: ",
  sum(lrt_table$p_M0_M2 < 0.05, na.rm = TRUE), " / ", nrow(lrt_table)
)
message(
  "Titles where M3 beats M2 at p < .05: ",
  sum(lrt_table$p_M2_M3 < 0.05, na.rm = TRUE), " / ", nrow(lrt_table)
)
message(
  "Titles where M4 (mid-peak) beats M2 at p < .05: ",
  sum(lrt_table$p_M2_M4 < 0.05, na.rm = TRUE), " / ", nrow(lrt_table)
)
message(
  "Titles where M5 (tempered core) beats M2 at p < .05: ",
  sum(lrt_table$p_M2_M5 < 0.05, na.rm = TRUE), " / ", nrow(lrt_table)
)

write_csv(lrt_table, "data/processed/lrt_results.csv")

# ---- 3. fitted-vs-actual overlays for a stratified subsample ---------------

# one title per year_bin (highest-vote title in that bin), for a compact
# visual sanity check spanning the full time range
example_tconsts <- titles |>
  #group_by(year_bin) |> slice_max(numVotes, n = 2, with_ties = FALSE) |> ungroup() |>
  slice_sample(n = 30) |>
  pull(tconst)

histograms_raw <- db_read_histograms() |>
  complete(tconst, rating = 1:10, fill = list(vote_count = 0))

## M0/M1/M2/MN/M4/M5, not M3 -- MN is the Normal-core alternative; M4 is
## the mid-peak model (now respecified with a fit, not fixed, location --
## see 03_fit_models.R's header); M5 is the tempered-core alternative to
## M4 (gamma exponent, no relocatable mass). 07_polarisation_metrics.R's
## communicable summary is still built from M4 (see its own header) --
## that hasn't changed just because M5 exists as a comparison point. M1
## added back in per Mark's direct request, after seeing it fixed and
## taking a bigger win share than the broken version implied.
plot_data <- fits |>
  filter(tconst %in% example_tconsts, model %in% c("M0", "M1", "M2", "MN", "M4", "M5")) |>
  rowwise() |>
  mutate(fitted = list(fitted_probs(model, params))) |>
  ungroup() |>
  select(tconst, model, fitted) |>
  unnest_longer(fitted, indices_to = "rating_idx") |>
  mutate(rating = rating_idx) |>
  left_join(
    histograms_raw |>
      group_by(tconst) |>
      mutate(observed_prop = vote_count / sum(vote_count)) |>
      ungroup(),
    by = c("tconst", "rating")
  ) |>
  left_join(titles |> select(tconst, primaryTitle, startYear), by = "tconst")

ggplot(plot_data, aes(x = rating)) +
  geom_col(aes(y = observed_prop), position = "identity", fill = "grey80") +
  geom_line(aes(y = fitted, colour = model, group = model), linewidth = 1, alpha = 0.7) +
  #geom_point(aes(y = fitted, colour = model), size = 1.5) +
  facet_wrap(~ paste0(primaryTitle, " (", startYear, ")"), scales = "free_y") +
  scale_x_continuous(breaks = 1:10) +
  scale_colour_manual(values = model_colours) +
  labs(
    title = "Observed vote histograms vs. M0 (smooth-only), M1 (CUB), M2 (+ extra votes), MN (Normal core), M4 (+ mid-peak), M5 (tempered core)",
    x = "Rating", y = "Proportion of votes", colour = "Model"
  ) +
  theme_minimal()

ggsave("data/processed/fitted_vs_actual.png", width = 12, height = 8, dpi = 150)

## Same titles, same observed bars -- but M2, MN, M4, and M5 each also get
## a dashed line showing their own core shape (bb_pmf / gaussian_pmf, with
## M5's core additionally tempered by gamma) with every inflation term
## stripped out entirely, using the SAME fitted core parameters as the
## solid full-fit line. Per Mark's framing: the more the dashed line
## already looks like the data on its own, the less that model is leaning
## on inflation to get there -- "the better model is the one with less
## need for extra 1s/10s, at least systematically speaking." M0 and M1
## have no inflation term to strip, so they only get the one (solid) line
## each, included as a reference.
##
## The final plot below is filtered to just M2/M4/M5 (Mark's own edit) --
## this is the direct three-way test he wants: does M5's tempering close
## most of M2's gap with M4 while still leaving the same specific titles
## behind (e.g. My Mom Jayne, Senna), which would support "M4's edge on
## those is genuinely about location, not just sharpness"? Change the
## `model %in% c(...)` filter just below to widen/narrow it.
plot_data_core <- fits |>
  filter(tconst %in% example_tconsts, model %in% c("M2", "MN", "M4", "M5")) |>
  rowwise() |>
  mutate(fitted = list(fitted_core_probs(model, params))) |>
  ungroup() |>
  select(tconst, model, fitted) |>
  unnest_longer(fitted, indices_to = "rating_idx") |>
  mutate(rating = rating_idx, curve = "core only (no extra 1s/10s)") |>
  left_join(
    histograms_raw |>
      group_by(tconst) |>
      mutate(observed_prop = vote_count / sum(vote_count)) |>
      ungroup(),
    by = c("tconst", "rating")
  ) |>
  left_join(titles |> select(tconst, primaryTitle, startYear), by = "tconst")

plot_data_combined <- bind_rows(plot_data |> mutate(curve = "full fit"), plot_data_core)

plot_data_combined |>
  filter(model %in% c('M2', 'M5')) |>
  ggplot(aes(x = rating)) +
  geom_col(aes(y = observed_prop), position = "identity", fill = "grey85") +
  geom_line(aes(y = fitted, colour = model, linetype = curve,
                group = interaction(model, curve)), linewidth = 1.5, alpha = 0.7) +
  facet_wrap(~ paste0(primaryTitle, " (", startYear, ")"), scales = "free_y") +
  scale_x_continuous(breaks = 1:10) +
  scale_colour_manual(values = model_colours) +
  scale_linetype_manual(values = c(
    "full fit" = "solid", "core only" = 11
  )) +
  labs(
    title = "Full fit (solid) vs. each model's own core shape with all inflation stripped out (dashed, M2/M4/M5)",
    subtitle = "A model leaning less on the solid-to-dashed gap is capturing more of the shape without extra votes",
    x = "Rating", y = "Proportion of votes", colour = "Model", linetype = "Curve"
  ) +
  theme_minimal()

ggsave("data/processed/fitted_vs_actual_core_only.png", width = 12, height = 8, dpi = 150)

# ---- 4. which kinds of titles does each model win? -------------------------
# Mark's direct ask, after seeing MN win more often on tighter-than-Binomial
# titles: characterise which titles each model wins by RATING LEVEL and
# VOTE COUNT, not just an aggregate win-rate. Tiers are rank-based tertiles
# (ntile()), not fixed cutoffs, so they adapt to this corpus's own
# distribution rather than being distorted by numVotes' heavy right skew.
# Rating tier uses the RAW, model-free vote-weighted mean rating straight
# from the histogram -- deliberately, so the tiering variable doesn't build
# in a dependency on whichever model happens to fit best for a title.
title_summary <- histograms_raw |>
  group_by(tconst) |>
  summarise(
    mean_rating = sum(rating * vote_count) / sum(vote_count),
    n_votes = sum(vote_count),
    .groups = "drop"
  ) |>
  mutate(
    rating_tier = factor(ntile(mean_rating, 3), labels = c("low", "medium", "high")),
    votes_tier  = factor(ntile(n_votes, 3), labels = c("few", "medium", "many"))
  )

winner_by_tier <- fits |>
  group_by(tconst) |>
  slice_min(order_by = aic, n = 1, with_ties = FALSE) |>
  ungroup() |>
  select(tconst, model) |>
  left_join(title_summary, by = "tconst") |>
  count(rating_tier, votes_tier, model) |>
  group_by(rating_tier, votes_tier) |>
  mutate(pct = round(100 * n / sum(n), 1)) |>
  ungroup()

message("Win rate (AIC) by rating tier x vote tier:")
print(winner_by_tier |> arrange(rating_tier, votes_tier, desc(pct)))
write_csv(winner_by_tier, "data/processed/winner_by_tier.csv")

ggplot(winner_by_tier, aes(x = votes_tier, y = pct, fill = model)) +
  geom_col(position = "stack") +
  facet_wrap(~ rating_tier, labeller = labeller(rating_tier = \(x) paste("Rating:", x))) +
  labs(
    title = "Which model wins on AIC, by rating level and vote count",
    x = "Votes tier", y = "Share of titles (%)", fill = "Model"
  ) +
  theme_minimal()

ggsave("data/processed/winner_by_tier.png", width = 9, height = 4, dpi = 150)

message("Comparison artefacts written to data/processed/: ",
        "lrt_results.csv, fitted_vs_actual.png, fitted_vs_actual_core_only.png, ",
        "winner_by_tier.csv, winner_by_tier.png")
