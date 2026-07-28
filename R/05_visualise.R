## 05_visualise.R
##
## Title-by-title visual inspection: observed histogram + all four fitted
## models overlaid, plus a small Shiny app (app.R, project root) that wraps
## this in a searchable browser so you don't have to hand-edit a tconst
## every time you want to look at a different film/episode.
##
## Load order matters: source 03 first (defines bb_pmf/cub_pmf/fitted_probs
## and the M0-M3 fitting functions), then this file.

library(tidyverse)
source("R/00_db.R")
source("R/03_fit_models.R")

# ---- data loaders -----------------------------------------------------------
# Centralised here so 05, the Quarto report, and app.R all load the same way.
# Returns a list so callers can do `d <- load_bakeoff_data(); d$fits` etc.
#
# Histograms and titles now come straight from the shared DuckDB store
# (00_db.R) rather than fixed CSV paths -- so this always reflects
# whichever titles have been fetched across every sample wave, not just
# whichever CSV happened to be named here. Model fits are a separate,
# still-file-based artefact (03_fit_models.R's own output), unrelated to
# the scraping/sample-wave coupling this change is about.
load_bakeoff_data <- function(fits_path = "data/processed/model_fits_full.rds") {
  fits <- readRDS(fits_path)
  histograms <- db_read_histograms() |>
    complete(tconst, rating = 1:10, fill = list(vote_count = 0))
  titles <- db_read_titles()
  list(fits = fits, histograms = histograms, titles = titles)
}

# ---- per-title plot ---------------------------------------------------------

model_colours <- c(
  M0 = "#4C72B0", M1 = "#DD8452", M2 = "#55A868", M3 = "#C44E52"
)

#' Observed vote histogram for one title, with M0-M3 fits overlaid.
#'
#' @param tconst    IMDb title id, e.g. "tt0111161"
#' @param fits      output of load_bakeoff_data()$fits (has a `params` list-col)
#' @param histograms output of load_bakeoff_data()$histograms
#' @param titles    output of load_bakeoff_data()$titles (for the plot title)
#' @param models    which of M0:M3 to draw (default all four)
plot_title_fit <- function(tconst, fits, histograms, titles = NULL,
                            models = c("M0", "M1", "M2", "M3")) {

  obs <- histograms |>
    filter(tconst == .env$tconst) |>
    mutate(observed_prop = vote_count / sum(vote_count))

  if (nrow(obs) == 0) {
    stop("No histogram data for ", tconst, " -- check it's been fetched into the database (see 02_scrape_histograms.R)")
  }

  title_fits <- fits |>
    filter(tconst == .env$tconst, model %in% models)

  fitted_long <- title_fits |>
    rowwise() |>
    mutate(fitted = list(fitted_probs(model, params))) |>
    ungroup() |>
    select(model, fitted) |>
    unnest_longer(fitted, indices_to = "rating") |>
    mutate(rating = as.integer(rating))

  meta <- if (!is.null(titles)) titles |> filter(tconst == .env$tconst) else NULL
  plot_title <- if (!is.null(meta) && nrow(meta) > 0) {
    paste0(meta$primaryTitle[1], " (", meta$startYear[1], ")")
  } else tconst
  n_votes <- sum(obs$vote_count)

  aic_labels <- title_fits |>
    arrange(aic) |>
    mutate(rank = row_number(),
           label = paste0(model, ": AIC=", round(aic, 1),
                           if_else(rank == 1, " (best)", "")))

  ggplot() +
    geom_col(data = obs, aes(x = rating, y = observed_prop),
             fill = "grey82", width = 0.7) +
    geom_line(data = fitted_long, aes(x = rating, y = fitted, colour = model),
              linewidth = 1) +
    geom_point(data = fitted_long, aes(x = rating, y = fitted, colour = model),
               size = 1.8) +
    scale_colour_manual(values = model_colours, name = "Model") +
    scale_x_continuous(breaks = 1:10) +
    labs(
      title = plot_title,
      subtitle = paste0(tconst, " -- ", scales::comma(n_votes), " votes  |  ",
                         paste(aic_labels$label, collapse = "   ")),
      x = "Rating", y = "Proportion of votes"
    ) +
    theme_minimal(base_size = 12) +
    theme(legend.position = "top")
}

#' Tidy parameter + fit-quality table for one title, for display alongside
#' the plot (e.g. in the Shiny app or a Quarto chunk).
title_param_table <- function(tconst, fits) {
  fits |>
    filter(tconst == .env$tconst) |>
    arrange(aic) |>
    rowwise() |>
    mutate(params_str = paste(
      names(params), round(unlist(params), 3), sep = "=", collapse = ", "
    )) |>
    ungroup() |>
    select(model, loglik, aic, bic, converged, params_str)
}

# ---- example usage (not run on source) --------------------------------------
# d <- load_bakeoff_data()
# plot_title_fit("tt0111161", d$fits, d$histograms, d$titles)
# title_param_table("tt0111161", d$fits)
