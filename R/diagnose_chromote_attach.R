## diagnose_chromote_attach.R
##
## ONE-OFF DIAGNOSTIC. Follows directly from diagnose_www_cookie.R ruling
## out plain cookie-reuse for www.imdb.com (still a 202 WAF challenge page,
## byte-identical shape, even with a cookie captured from that exact page).
## The token clearly binds to something a plain httr2 client can't
## reproduce -- TLS/HTTP fingerprint is the leading candidate, not proven.
##
## This tests the real fallback that's been on the cards since the
## project's very first WAF block: attach chromote to Mark's OWN,
## ALREADY-RUNNING, already-authenticated Chrome (via --remote-debugging-
## port), rather than launching a fresh headless instance. That distinction
## matters -- a fresh chromote-launched Chrome was already tried (see
## 02_scrape_histograms.R's header) and hit an escalating block, almost
## certainly headless-Chrome fingerprinting, not a JS-execution problem
## per se. Driving Mark's real, visible, everyday browser window is a
## different thing: no fingerprint mismatch, because it genuinely isn't a
## different browser.
##
## HOW TO SET THIS UP (see chat for the full walkthrough):
##   1. Fully quit Chrome (all windows -- relaunching while an instance is
##      already running just hands off to it and ignores new flags).
##   2. Relaunch with: chrome.exe --remote-debugging-port=9222
##   3. Sanity check: http://localhost:9222/json/version should return JSON.
##
## This script then opens a NEW TAB in that same browser (via chromote's
## documented attach-to-existing-browser pattern -- Chromote$new(browser =
## ChromeRemote$new(host, port)), see
## https://rstudio.github.io/chromote/articles/example-attach-existing.html)
## rather than reusing one of Mark's existing tabs, navigates it to the
## ratings page, and polls briefly for the WAF JS challenge to resolve
## (challenge.js runs AwsWafIntegration.getToken().then(() =>
## window.location.reload(true)) -- a real browser executes that itself;
## we just need to wait for the reload rather than reading the DOM too
## early). Once resolved, extracts the same histogram shape found in
## Mark's View Source capture (__NEXT_DATA__ -> aggregateRatingsBreakdown
## -> histogram -> histogramValues) directly out of the live DOM.

if (!requireNamespace("chromote", quietly = TRUE)) {
  stop("Run install.packages(\"chromote\") first.")
}

library(chromote)
library(tidyverse)
library(stringr)

#' Pull the {rating, voteCount} pairs out of a raw HTML/JS string by
#' looking for the "histogramValues":[...] array literally, the same way
#' the __NEXT_DATA__ payload from Mark's View Source capture was read --
#' deliberately NOT a full JSON parse of the whole page (the surrounding
#' React Server Component payload isn't guaranteed to be one clean JSON
#' document), just a targeted regex extraction of the one array we know
#' the shape of.
extract_histogram_from_html <- function(html) {
  m <- str_match(html, '"histogramValues":\\[(.*?)\\](?=,"__typename":"Histogram"|\\})')
  if (is.na(m[1, 1])) return(NULL)
  pairs <- str_match_all(m[1, 2], '"voteCount":(\\d+),"rating":(\\d+)')[[1]]
  if (nrow(pairs) == 0) return(NULL)
  tibble(rating = as.integer(pairs[, 3]), vote_count = as.integer(pairs[, 2])) |>
    arrange(rating)
}

diagnose_chromote_attach <- function(tconst = "tt0111161", port = 9222,
                                      max_wait_seconds = 20, poll_seconds = 2) {
  rc <- ChromeRemote$new(host = "localhost", port = port)
  r  <- Chromote$new(browser = rc)
  b  <- r$new_session()
  on.exit(b$close(), add = TRUE)

  url <- paste0("https://www.imdb.com/title/", tconst, "/ratings/")
  message("Navigating new tab to ", url, " ...")
  b$Page$navigate(url, wait_ = TRUE)

  waited <- 0
  repeat {
    html <- b$Runtime$evaluate("document.documentElement.outerHTML")$result$value
    hist <- extract_histogram_from_html(html)
    challenge_page <- str_detect(html, fixed("gokuProps")) || str_detect(html, fixed("AwsWafIntegration"))

    if (!is.null(hist)) {
      message("Real histogram content found after ~", waited, "s.")
      print(hist)
      message("Total votes in histogram: ", sum(hist$vote_count))
      return(invisible(hist))
    }
    if (waited >= max_wait_seconds) {
      out_path <- file.path(debug_dir <- "data/raw/debug_graphql/chromote_test", paste0(tconst, ".html"))
      dir.create(dirname(out_path), recursive = TRUE, showWarnings = FALSE)
      writeLines(html, out_path)
      message(
        "Gave up after ", waited, "s -- no histogram found. ",
        if (challenge_page) "Still looks like a WAF challenge page -- " else "Doesn't look like a WAF challenge OR real content -- ",
        "raw DOM saved to ", out_path, " for a manual look."
      )
      return(invisible(NULL))
    }
    message("Not resolved yet (", waited, "s) -- ",
            if (challenge_page) "still a WAF challenge, waiting for its own reload..." else "checking again...")
    Sys.sleep(poll_seconds)
    waited <- waited + poll_seconds
  }
}

# diagnose_chromote_attach()
