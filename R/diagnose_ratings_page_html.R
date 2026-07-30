## diagnose_ratings_page_html.R
##
## ONE-OFF DIAGNOSTIC. Watching the actual page load (not just filtering
## network traffic by "graph") showed the ratings-breakdown widget doesn't
## fire ANY separate client-visible GraphQL call when it first renders --
## every "graph"-matching request captured around the moment the graph
## appeared (ListCollectionConnection x2, TitleAllTopics, RVI_Items) was
## for an unrelated widget (curated lists, the single aggregate rating
## number, a recently-viewed sidebar). That's a real, useful negative
## result: it means the default/unfiltered histogram is most likely
## rendered server-side directly into the page's initial HTML/JSON
## payload, not fetched by the browser as a separate call at all -- which
## is exactly where this project started (scraping __NEXT_DATA__ from
## https://www.imdb.com/title/{tconst}/ratings/), before that got blocked
## by AWS WAF and the project pivoted to the GraphQL endpoint instead.
##
## The key difference this time: back then, there was no genuinely
## browser-earned aws-waf-token cookie behind the request at all -- every
## attempt was a bare httr2 GET with no real session backing it up, which
## is exactly what WAF is designed to catch. The cookie this project has
## used successfully against caching.graphql.imdb.com ever since was
## earned by a real browser session, and AWS WAF challenge cookies are
## typically scoped to the whole apex domain (.imdb.com), not one
## subdomain -- so it's genuinely plausible (not guaranteed) that the
## SAME cookie now lets a plain httr2 GET through to www.imdb.com too,
## where it never could before.
##
## This script just fetches the raw ratings page HTML with that cookie,
## saves it whole, and searches for a few keywords that would indicate
## where the histogram data lives in the page (without committing to a
## specific parser yet -- IMDb's front end might use classic Next.js
## __NEXT_DATA__ or newer streamed React Server Component chunks, worth
## seeing what's actually there before writing a parser for either).

source("R/02_scrape_histograms.R")

diagnose_ratings_page_html <- function(tconst = "tt0111161") {
  cookie <- get_imdb_cookie()
  out_dir <- file.path(debug_dir, "ratings_page_html")
  dir.create(out_dir, recursive = TRUE, showWarnings = FALSE)

  resp <- request(paste0("https://www.imdb.com/title/", tconst, "/ratings/")) |>
    req_headers(
      `Accept`     = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
      `User-Agent` = user_agent_string,
      `Cookie`     = cookie
    ) |>
    req_error(is_error = \(resp) FALSE) |>
    req_perform()

  status <- resp_status(resp)
  message("HTTP status: ", status)

  body <- tryCatch(resp_body_string(resp), error = function(e) "(unreadable)")
  raw_path <- file.path(out_dir, paste0(tconst, ".html"))
  writeLines(body, raw_path)
  message("Full page saved to ", raw_path, " (", nchar(body), " characters)")

  ## Not trying to parse anything yet -- just checking what's actually in
  ## the response, so the next step can be aimed rather than guessed.
  markers <- c("__NEXT_DATA__", "self.__next_f", "aggregateRatingsBreakdown",
               "histogramValues", "aws-waf", "challenge")
  found <- map_lgl(markers, ~ str_detect(body, fixed(.x)))
  names(found) <- markers
  message("Marker search (TRUE = found somewhere in the response):")
  print(found)

  invisible(list(status = status, path = raw_path, markers = found))
}

# diagnose_ratings_page_html()
