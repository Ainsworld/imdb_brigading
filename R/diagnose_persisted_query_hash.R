## diagnose_persisted_query_hash.R
##
## ONE-OFF DIAGNOSTIC, follows on from diagnose_locale_filter.R once that
## ruled out locale/headers/IP as the mechanism. Mark then found, by
## watching IMDb's own ratings-breakdown page while clicking its country
## filter buttons (USA / UK), that each filter fires a GraphQL request
## with the SAME operationName ("TitleFilteredHistogramData") and the
## SAME variables ({"locale":"en-US","tconst":...}) but a DIFFERENT
## persisted-query sha256Hash. That's the actual mechanism: Apollo
## persisted queries are keyed by the exact query TEXT the client would
## send, and IMDb evidently has a separately-registered query per named
## filter rather than one parameterised query -- so each filter really is
## just a different hash, nothing to do with locale, headers, or the
## requesting IP (all now ruled out directly).
##
## This makes the ~3-5% ratio finding documented in DECISIONS.md very
## plausibly explained by `histogram_query_hash` (02_scrape_histograms.R,
## used for every fetch so far) being ONE SPECIFIC country's filter, not
## the global/unfiltered view -- fitting the earlier observation that
## Turkish-language titles capture 70-90% of their vote count under that
## hash while everything else captures single digits.
##
## This script fetches ONE well-known, very-high-vote title (Shawshank,
## tt0111161, real numVotes ~3,213,043) under every hash currently known,
## side by side, so the relative sizes are directly comparable. If the
## USA hash returns a much bigger share than the hash this project has
## used all along, that's further confirmation the original hash was
## never the unfiltered view.
##
## Add more rows to `known_hashes` as you capture more filter buttons
## (e.g. if IMDb's dropdown literally has a "Turkey" option -- capturing
## and comparing THAT directly against the original hash would be the
## single most direct possible confirmation of which country it is).
##
## This does NOT find the genuine default/unfiltered hash -- per the
## chat discussion, clicking "unfilter" produced no new network request,
## so that view is likely loaded before any filter interaction (the
## page's first GraphQL call, or embedded in the initial SSR payload) --
## go looking for it by reloading with the Network tab already filtering
## on "graph" before the page finishes loading.

source("R/02_scrape_histograms.R")

known_hashes <- tribble(
  ~label,              ~hash,
  "original (in use)", "c71d563878017cde156ab1bdc06ff541ef95f26aaff95c655a90acde02a20f22",
  "USA filter",        "c39905b6538e87fdd467c58b593deed81148e69336757ff507852c408674bc15",
  "UK filter",         "c500787d0404988d0478814219dc54f018ab5c26beb3b30caff751bda67bfc83"
)

diagnose_persisted_query_hash <- function(tconst = "tt0111161") {
  cookie <- get_imdb_cookie()
  out_dir <- file.path(debug_dir, "hash_diagnostic")
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

  variables_json <- toJSON(list(locale = "en-US", tconst = tconst), auto_unbox = TRUE)

  results <- known_hashes |>
    rowwise() |>
    mutate(result = list({
      extensions_json <- toJSON(list(persistedQuery = list(sha256Hash = hash, version = 1)), auto_unbox = TRUE)

      resp <- request("https://caching.graphql.imdb.com/") |>
        req_url_query(
          operationName = "TitleFilteredHistogramData",
          variables = as.character(variables_json),
          extensions = as.character(extensions_json)
        ) |>
        req_headers(
          `Accept`             = "application/graphql+json, application/json",
          `Content-Type`        = "application/json",
          `Origin`              = "https://www.imdb.com",
          `Referer`             = "https://www.imdb.com/",
          `X-Imdb-Client-Name`  = "imdb-web-next-localized",
          `User-Agent`          = user_agent_string,
          `Cookie`              = cookie
        ) |>
        req_error(is_error = \(resp) FALSE) |>
        req_perform()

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

  message("Hash comparison for ", tconst, " (real numVotes ~3,213,043 for Shawshank):")
  print(results |> select(label, hash, status, total_votes))
  message(
    "\nIf 'USA filter' is much bigger than 'original (in use)', that's ",
    "further confirmation the original hash isn't the global/unfiltered view. ",
    "Raw responses saved under ", out_dir, " for a manual look either way."
  )
  invisible(results)
}

# diagnose_persisted_query_hash()
