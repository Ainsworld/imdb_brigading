## diagnose_locale_filter.R
##
## ONE-OFF DIAGNOSTIC, not part of the pipeline -- run this interactively
## to test Mark's hypothesis that the ~3-5% hist_total/numVotes ratio
## (see DECISIONS.md) is because TitleFilteredHistogramData is scoped to
## US voters specifically, not IMDb's whole voter base. Two signals point
## at this: the captured request's `locale` variable is "en-US" (a
## country-specific locale, not just a language tag), and the headers
## carry `X-Imdb-User-Country: US` explicitly. "TitleFilteredHistogramData"
## -- filtered by exactly that, plausibly.
##
## This makes a handful of one-off requests against a single, well-known,
## very-high-vote title (Shawshank, tt0111161 -- ~3.2M real votes, so any
## genuine change in scope should be obvious rather than lost in noise),
## varying `locale` and the country/language headers, and prints the total
## vote_count each variant returns plus saves the full raw response so the
## actual JSON can be inspected for any field that names the scope
## explicitly (e.g. a country/region field alongside the histogram, which
## `find_histogram()` doesn't surface since it only looks for the
## {rating, voteCount} shape).
##
## Interpreting the result:
##   - If varying `locale` (or dropping the country/language headers)
##     produces a meaningfully bigger total for the same title -> the
##     hypothesis is confirmed, and every histogram fetched so far is a
##     US-scoped (or otherwise locale-scoped) subsample, not global. That
##     would mean: (a) fetch_histogram()'s request needs fixing to ask for
##     the unscoped/global view (once we find what value actually means
##     that), and (b) every title already in the cache needs re-fetching,
##     not just topping up -- a bigger deal than the migration script
##     handled, worth discussing before doing it.
##   - If nothing changes across variants -> the ~3-5% ratio isn't a
##     locale/country scoping issue (at least not one controlled by these
##     specific variables/headers) -- worth looking at the raw saved JSON
##     for anything else that hints at scope (a time window, a "top
##     reviewers" flag, etc.) before assuming which explanation is right.

source("R/02_scrape_histograms.R")

diagnose_locale_filter <- function(tconst = "tt0111161") {
  cookie <- get_imdb_cookie()
  out_dir <- file.path(debug_dir, "locale_diagnostic")
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

  ## Each variant: a locale value to try, and whether to send the
  ## X-Imdb-User-Country/-Language headers at all. Add more locale guesses
  ## here if the obvious ones don't move the number -- this is meant to be
  ## edited and re-run, not a fixed final list.
  variants <- tribble(
    ~label,               ~locale,  ~send_country_headers,
    "en-US (current)",    "en-US",  TRUE,
    "en-US, no headers",  "en-US",  FALSE,
    "en-GB",              "en-GB",  TRUE,
    "en",                 "en",     TRUE,
    "en, no headers",     "en",     FALSE
  )

  variables_json_for <- function(locale) toJSON(list(locale = locale, tconst = tconst), auto_unbox = TRUE)
  extensions_json <- toJSON(
    list(persistedQuery = list(sha256Hash = histogram_query_hash, version = 1)),
    auto_unbox = TRUE
  )

  results <- variants |>
    rowwise() |>
    mutate(result = list({
      base_headers <- list(
        `Accept`             = "application/graphql+json, application/json",
        `Content-Type`        = "application/json",
        `Origin`              = "https://www.imdb.com",
        `Referer`             = "https://www.imdb.com/",
        `X-Imdb-Client-Name`  = "imdb-web-next-localized",
        `User-Agent`          = user_agent_string,
        `Cookie`              = cookie
      )
      if (send_country_headers) {
        base_headers[["X-Imdb-User-Country"]]  <- "US"
        base_headers[["X-Imdb-User-Language"]] <- "en-US"
      }

      req <- request("https://caching.graphql.imdb.com/") |>
        req_url_query(
          operationName = "TitleFilteredHistogramData",
          variables = as.character(variables_json_for(locale)),
          extensions = as.character(extensions_json)
        )
      # do.call() rather than req_headers(!!!base_headers) -- avoids
      # depending on rlang dynamic-dots support being available for this
      # exact call, which wasn't worth assuming untested.
      req <- do.call(req_headers, c(list(.req = req), base_headers))
      resp <- req |> req_error(is_error = \(resp) FALSE) |> req_perform()

      status <- resp_status(resp)
      raw_path <- file.path(out_dir, paste0(gsub("[^A-Za-z0-9]+", "_", label), ".json"))

      if (status != 200) {
        writeLines(c(paste("HTTP", status), tryCatch(resp_body_string(resp), error = function(e) "(unreadable)")), raw_path)
        return(tibble(status = status, total_votes = NA_integer_, raw_saved = raw_path))
      }

      body <- tryCatch(resp_body_json(resp, simplifyVector = FALSE), error = function(e) NULL)
      writeLines(toJSON(body, auto_unbox = TRUE, pretty = TRUE), raw_path)
      hist_node <- find_histogram(body)
      total <- if (!is.null(hist_node)) sum(map_dbl(hist_node, ~ as.numeric(.x$voteCount))) else NA_integer_
      tibble(status = status, total_votes = total, raw_saved = raw_path)
    })) |>
    ungroup() |>
    unnest(result)

  message("Diagnostic results for ", tconst, " (real numVotes should be looked up separately, e.g. from the titles table):")
  print(results |> select(label, locale, send_country_headers, status, total_votes))
  message("\nFull raw responses saved under ", out_dir, " -- worth a manual read regardless of ",
          "whether the totals moved, in case there's a field naming the scope explicitly ",
          "that find_histogram() doesn't surface.")
  invisible(results)
}

diagnose_locale_filter()
