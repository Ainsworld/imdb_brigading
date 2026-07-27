## 04_compare_models.R
##
## Which functional form actually characterises these histograms best?
## Three complementary views, deliberately not just "lowest AIC wins":
##
##   1. Win-rate table (AIC and BIC separately, since BIC penalises M3's
##      extra parameters harder -- with ~500 titles this comparison itself
##      is informative about whether the added complexity is earning its
##      keep in general or only on a few high-vote titles).
##   2. Nested likelihood-ratio tests, because the model family is actually
##      nested: M0 (subset of M2 with pi1=pi10=0) subset of M2 (subset of M3
##      with c1_1=c1_10=0) subset of M3. LRT tells you, per title, whether
##      the extra flexibility is buying a statistically real improvement in
##      fit rather than just chasing noise in a 10-cell multinomial.
##   3. Fitted-vs-actual histogram overlays for a stratified subsample --
##      the graphical/posterior-predictive check that should override (1)
##      and (2) if a model wins on paper but visibly misses the shape.

library(tidyverse)
source("R/03_fit_models.R")  # for bb_pmf(), cub_pmf(), softmax3()

fits <- readRDS("data/processed/model_fits_full.rds")
titles <- read_csv("data/processed/bakeoff_sample_titles.csv", show_col_types = FALSE)

# ---- 1. win-rate tables ----------------------------------------------------

best_by <- function(fits, criterion) {
  fits |>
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

lrt_table <- fits |>
  select(tconst, model, loglik) |>
  pivot_wider(names_from = model, values_from = loglik) |>
  mutate(
    lr_stat_M0_M2 = 2 * (M2 - M0),
    p_M0_M2       = pchisq(lr_stat_M0_M2, df = 2, lower.tail = FALSE),
    lr_stat_M2_M3 = 2 * (M3 - M2),
    p_M2_M3       = pchisq(lr_stat_M2_M3, df = 2, lower.tail = FALSE)
  )

message(
  "Titles where M2 beats M0 at p < .05: ",
  sum(lrt_table$p_M0_M2 < 0.05, na.rm = TRUE), " / ", nrow(lrt_table)
)
message(
  "Titles where M3 beats M2 at p < .05: ",
  sum(lrt_table$p_M2_M3 < 0.05, na.rm = TRUE), " / ", nrow(lrt_table)
)

write_csv(lrt_table, "data/processed/lrt_results.csv")

# ---- 3. fitted-vs-actual overlays for a stratified subsample ---------------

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
    }
  )
}

# one title per year_bin (highest-vote title in that bin), for a compact
# visual sanity check spanning the full time range
example_tconsts <- titles |>
  group_by(year_bin) |>
  slice_max(numVotes, n = 1, with_ties = FALSE) |>
  ungroup() |>
  pull(tconst)

histograms_raw <- read_csv("data/processed/histograms_raw.csv", show_col_types = FALSE) |>
  complete(tconst, rating = 1:10, fill = list(vote_count = 0))

plot_data <- fits |>
  filter(tconst %in% example_tconsts, model %in% c("M0", "M3")) |>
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

overlay_plot <- ggplot(plot_data, aes(x = rating)) +
  geom_col(aes(y = observed_prop), fill = "grey80") +
  geom_line(aes(y = fitted, colour = model, group = model), linewidth = 1) +
  geom_point(aes(y = fitted, colour = model), size = 1.5) +
  facet_wrap(~ paste0(primaryTitle, " (", startYear, ")"), scales = "free_y") +
  scale_x_continuous(breaks = 1:10) +
  labs(
    title = "Observed vote histograms vs. M0 (smooth-only) and M3 (self-referential inflation)",
    x = "Rating", y = "Proportion of votes", colour = "Model"
  ) +
  theme_minimal()

ggsave("data/processed/fitted_vs_actual.png", overlay_plot, width = 12, height = 8, dpi = 150)

message("Comparison artefacts written to data/processed/: ",
        "lrt_results.csv, fitted_vs_actual.png")
