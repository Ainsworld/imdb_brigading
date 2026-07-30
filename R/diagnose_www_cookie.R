## diagnose_www_cookie.R
##
## ONE-OFF DIAGNOSTIC. Follows directly from Mark's View Source upload of
## https://www.imdb.com/title/tt0111161/ratings/ (saved as .mhtml), which
## confirmed the genuine global histogram (and a top-5 country breakdown)
## IS server-rendered straight into the page's __NEXT_DATA__ payload -- no
## separate GraphQL call needed at all, and (as a bonus) the numbers there
## retroactively confirm `histogram_query_hash` (02_scrape_histograms.R)
## has been Turkey's filter all along (151,847 in the page's own
## ratingsSummaryByCountry vs 151,838 from that hash directly -- a few
## votes apart, consistent with natural growth between fetches).
##
## The open question this script tests: Mark's browser clearly solved AWS
## WAF's JS challenge to load that page at all (that's the only way View
## Source could show real content, not a challenge page). The GraphQL-
## earned cookie in data/raw/imdb_cookie.txt does NOT let a plain httr2
## GET through to www.imdb.com (confirmed: diagnose_ratings_page_html.R
## got HTTP 202 + a genuine WAF challenge page back). So: does a cookie
## captured from THIS SPECIFIC page -- www.imdb.com/title/.../ratings/
## itself, not caching.graphql.imdb.com -- work instead?
##
## If yes: no automation needed at all, just periodically refresh this
## cookie the same manual way (this was always going to be true for
## SOME cookie, the question is just whether a plain copy-paste is
## enough, or whether the token is bound more tightly than that -- e.g.
## to a TLS fingerprint the browser has and httr2 doesn't -- in which
## case this will fail too and the real fallback is automating Mark's
## own already-running, already-authenticated browser directly (chromote
## attached via --remote-debugging-port), not a fresh headless instance.
##
## HOW TO GET THE COOKIE (see chat for the full walkthrough):
##   1. Open https://www.imdb.com/title/tt0111161/ratings/ normally.
##   2. DevTools (F12) > Network tab > "Preserve log" > reload the page.
##   3. Click the TOP-MOST request (Type "document", the page itself --
##      NOT a "graphql"-filtered request, that's the other cookie).
##   4. Headers tab > Request Headers > copy the `cookie:` value whole.
##   5. Paste it as the only line in data/raw/imdb_www_cookie.txt
##      (already covered by .gitignore via /data/ -- never commit it).

source("R/02_scrape_histograms.R")

www_cookie_path <- "data/raw/imdb_www_cookie.txt"

get_imdb_www_cookie <- function() {
  if (!file.exists(www_cookie_path)) {
    stop(
      "Missing ", www_cookie_path, ".\n\n",
      "Capture it from a fresh reload of the ratings page ITSELF (not a ",
      "graphql-filtered request) -- see the header comment in this file, ",
      "or the chat walkthrough, for exact DevTools steps."
    )
  }
  cookie <- trimws(readLines(www_cookie_path, warn = FALSE, n = 1))
  if (nchar(cookie) < 20) {
    stop(www_cookie_path, " looks empty or too short to be a real cookie header.")
  }
  cookie
}

diagnose_www_cookie <- function(tconst = "tt0111161") {
  cookie <- get_imdb_www_cookie()
  out_dir <- file.path(debug_dir, "www_cookie_test")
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
  body <- tryCatch(resp_body_string(resp), error = function(e) "(unreadable)")
  raw_path <- file.path(out_dir, paste0(tconst, ".html"))
  writeLines(body, raw_path)

  markers <- c("__NEXT_DATA__", "aggregateRatingsBreakdown", "histogramValues",
               "aws-waf", "challenge", "gokuProps")
  found <- map_lgl(markers, ~ str_detect(body, fixed(.x)))
  names(found) <- markers

  message("HTTP status: ", status, " (", nchar(body), " characters, saved to ", raw_path, ")")
  message("Marker search (TRUE = found somewhere in the response):")
  print(found)

  if (found[["histogramValues"]]) {
    message(
      "\n>>> Real content came through. The plain-cookie approach works -- ",
      "no automation needed, just refresh this cookie manually when it ",
      "eventually stops working. Next: write a parser for this shape and ",
      "compare its histogram total against the GraphQL-hash cache already ",
      "on disk for a few titles, before deciding whether to re-fetch ",
      "everything through this route instead."
    )
  } else if (found[["challenge"]] || found[["gokuProps"]]) {
    message(
      "\n>>> Still a WAF challenge page. A plain copy-pasted cookie from ",
      "the page itself isn't enough either -- the token is likely bound to ",
      "something httr2 can't replicate (TLS fingerprint is the leading ",
      "candidate). Real fallback from here: attach chromote to Mark's own ",
      "already-running, already-authenticated browser via ",
      "--remote-debugging-port, so requests genuinely originate from the ",
      "browser that earned the token -- worth discussing before building, ",
      "not a small thing to reach for casually."
    )
  } else {
    message(
      "\n>>> Neither a clean pass nor a recognisable WAF challenge -- read ",
      raw_path, " directly before assuming either way."
    )
  }

  invisible(list(status = status, path = raw_path, markers = found))
}

# diagnose_www_cookie()
