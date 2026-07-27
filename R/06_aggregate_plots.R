## 06_aggregate_plots.R
##
## The headline aggregate view: for every title in the sample, compare
##   X = the smooth component's own central tendency (M3's Beta-Binomial
##       mean, mu = a/(a+b), rescaled to the 1-10 rating scale)
##   Y = the simple arithmetic mean of the raw votes (i.e. what you'd get
##       averaging the histogram directly -- NOT IMDb's own posted
##       averageRating, which is already run through their proprietary
##       weighting; using our own raw mean keeps this an apples-to-apples
##       comparison against the smooth-model mean)
##
## Points below the y=x line have a raw mean dragged down by boundary mass
## relative to what the smooth part alone implies; points above are dragged
## up. This is the plot that actually shows, at a glance, which titles have
## opinion distributions whose "average" is doing a lot of work hiding a
## polarised underlying shape.
##
## NOTE on model choice: mu is a property of the shared Beta-Binomial
## component present in M0, M2 and M3 alike (only M1/CUB has a structurally
## different smooth part). M3 is used here throughout for consistency --
## see DECISIONS.md for why M3 rather than "whichever model wins per title".

library(tidyverse)
library(ggrepel)
source("R/03_fit_models.R")
source("R/05_visualise.R")

d <- load_bakeoff_data()

raw_means <- d$histograms |>
  group_by(tconst) |>
  summarise(
    n_votes  = sum(vote_count),
    raw_mean = sum(rating * vote_count) / n_votes,
    .groups = "drop"
  )

smooth_means <- d$fits |>
  filter(model == "M3") |>
  rowwise() |>
  mutate(smooth_mean = 1 + 9 * params$mu) |>
  ungroup() |>
  select(tconst, smooth_mean)

plot_data <- raw_means |>
  inner_join(smooth_means, by = "tconst") |>
  left_join(d$titles |> select(tconst, primaryTitle, startYear, titleType),
            by = "tconst") |>
  mutate(gap = raw_mean - smooth_mean)

# label only the biggest divergences in each direction -- labelling all ~500
# points makes the plot unreadable
label_data <- plot_data |>
  slice_max(abs(gap), n = 20, with_ties = FALSE)

central_tendency_plot <- ggplot(plot_data, aes(x = smooth_mean, y = raw_mean)) +
  geom_abline(slope = 1, intercept = 0, linetype = "dashed", colour = "grey50") +
  geom_point(aes(size = n_votes, colour = gap), alpha = 0.75) +
  geom_text_repel(
    data = label_data,
    aes(label = paste0(primaryTitle, " (", startYear, ")")),
    size = 3, max.overlaps = 30, segment.size = 0.3
  ) +
  scale_colour_gradient2(
    low = "#4575B4", mid = "grey85", high = "#D73027", midpoint = 0,
    name = "raw mean -\nsmooth mean"
  ) +
  scale_size_continuous(name = "Votes", labels = scales::comma, range = c(1, 8)) +
  coord_fixed() +
  labs(
    title = "Smooth-component central tendency vs. raw arithmetic mean",
    subtitle = paste0(
      "M3's Beta-Binomial mean (x) vs. the naive mean of the raw histogram (y), ",
      nrow(plot_data), " titles"
    ),
    x = "Smooth central tendency (M3 mu, rescaled to 1-10)",
    y = "Raw arithmetic mean of votes"
  ) +
  theme_minimal(base_size = 12)

ggsave("data/processed/central_tendency_scatter.png",
       central_tendency_plot, width = 10, height = 8, dpi = 150)

write_csv(plot_data |> select(-titleType), "data/processed/central_tendency_data.csv")

message("Aggregate scatterplot written to data/processed/central_tendency_scatter.png")

# central_tendency_plot   # uncomment to display interactively
