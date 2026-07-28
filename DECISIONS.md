# Decisions and rationale

Context for picking this project back up cold, without the chat history it
was designed in. Written for a future Claude (or Mark) who needs the "why",
not just the "what" -- README.md has the what.

## Origin and the pivot away from "de-brigading"

The original idea (from a year-old ChatGPT conversation, prompted by
suspicion that Snow White (2025)'s IMDb score was polluted by political
vote-brigading): fit a Beta distribution to the "genuine" opinion
distribution, treat spikes at 1 and 10 as contamination from bad-faith
voters, and back out a "true" de-brigaded score.

**This was rejected as originally framed**, for a specific, checkable
reason, not a vague hunch:

A Beta(alpha, beta) with alpha, beta < 1 is *itself* U-shaped -- it puts
high density exactly at the 1/10 boundary. So from a single title's 10-cell
histogram, "20% of voters are genuine extremists" and "10% are genuine
extremists + 10% are brigaders" fit equally well. The contamination
proportion and the smooth distribution's own boundary density sit at
literally the same location in the data and trade off against each other.
This isn't a fitting difficulty to engineer around -- it's a structural
non-identifiability of the single-title model.

Corroborating evidence this is a real, general phenomenon and not just an
IMDb quirk: Schoenmueller, Netzer & Stahl (2020, *Journal of Marketing
Research* 57(5):853-877) found bimodal/polar rating distributions across
280M reviews on 25 platforms, driven by **"polarity self-selection"** --
people with extreme experiences are simply more likely to bother rating at
all. No manipulation required to produce the shape we were trying to
"correct."

Prior art check also debunked ChatGPT's claim that "no one has published a
formal model like this": a 2025 PLOS ONE paper on *Taskmaster UK*
(PMC12422456) fits essentially the same tri-modal architecture (delta at 1
+ delta at 10 + Gaussian for 2-9) to IMDb episode histograms -- but
explicitly treats the spikes as a **polarisation feature**, not a fraud
correction. That's the framing this project adopted.

**Current framing**: characterise the *shape* of rating distributions --
smooth consensus + extra boundary mass -- as a descriptive, explainable
decomposition applied at scale, useful in its own right (Mark has always
found the shapes interesting), without claiming to detect or remove fraud.

## Why pooling across titles matters (and why it's not built yet)

The identifiability problem above is specific to fitting one title in
isolation. Mark's insight that unlocked this: if you pool the relationship
between "how extreme is the smooth consensus" and "how much extra boundary
mass exists" across hundreds of titles, a title's *residual* after that
population-level relationship becomes a meaningful outlier signal --
because now you're not asking one title's 10 numbers to identify 4
parameters, you're asking hundreds of titles' worth of data to identify a
population relationship, with each title contributing one data point to
that larger estimation problem.

This is a genuine methodological upgrade, not just "more data" -- but **it
is not built yet**. Scripts 01-06 are all solo-title MLE fits (M0-M3 fit
independently per title). The natural "M4" -- a hierarchical/partial-pooling
model (title-level random effect on the residual boundary mass, likely via
`brms`/Stan given the fast-frequentist scripts already exist as a
prerequisite bake-off) -- is the acknowledged next stage, deliberately
deferred until the functional-form bake-off on ~500 titles confirms which
smooth-family + link-function combination is worth pooling in the first
place.

**Until M4 exists, do not over-interpret a single title's M2/M3 pi1/pi10 as
"this much of the rating is contamination."** That's exactly the claim the
identifiability argument above rules out at the solo-title level.

## Model architecture (M0-M3)

Built from named, citable statistical families rather than invented from
scratch:

- **M0** -- shifted Beta-Binomial(size=9, alpha, beta). Standard family for
  discrete rating-count data (cf. "Discrete Beta and Shifted Beta-Binomial
  models for rating and ranking data", *Environmental and Ecological
  Statistics* 31, 2024).
- **M1** -- CUB (Combination of Uniform and Binomial), Piccolo/Iannario's
  ordinal-rating decomposition into a shifted-Binomial "feeling" component
  and a Uniform "uncertainty" component. Included as the standard comparator
  from the ordinal-data literature (CRAN package `CUB` exists and has a
  shelter-effect extension, `cubshe`, for a *single* inflated category --
  see "not implemented" note below). Implemented here from the closed-form
  pmf directly rather than calling the package, to avoid depending on an
  R package API that couldn't be verified against in this environment (no R
  interpreter available while writing it).
- **M2** -- M0 + free inflation at 1 and 10 (pi1, pi10 as independent
  parameters). This is the original spec, kept as the nested comparison
  point against M3 -- known to be individually non-identifiable per the
  discussion above, fit anyway because the *comparison* M0 vs M2 (via LRT)
  is still informative about whether boundary inflation exists at all, even
  though *how much* isn't trustworthy per-title.
- **M3** -- M2, but pi1/pi10's logit-scale parameters are linear functions
  of the Beta-Binomial's own mean (`mu = a/(a+b)`), operationalising "extra
  extreme ratings scale with how good/bad the consensus already is." This
  specific link function (endogenous inflation tied to the smooth
  component's own location) does not have a direct literature precedent
  found during the prior-art search -- it's the one genuinely novel piece
  here, not a lookup.

Nesting: M0 (subset of M2 via pi1=pi10=0) subset of M2 (subset of M3 via
c1_1=c1_10=0) subset of M3. Verified numerically (not just asserted) by
reimplementing the pmf formulas in Python and confirming exact reduction at
machine precision -- see the verification transcript in this project's build
history if you need to re-check; it's not stored as a file here, just
described so you know it was actually done rather than assumed.

M1 is *not* nested with the others (different smooth-component family
entirely), so it's a comparator, not part of the LRT chain.

### Not implemented: two-sided CUB shelter effect

CUB's shelter-effect extension (Iannario 2012) only supports a single
shelter category. A faithful CUB-family analogue of "extra mass at *both*
1 and 10" would need a custom two-shelter extension of the CUB package
internals. Skipped in favour of M2/M3 (Beta-Binomial-based), which handle
two-sided inflation natively. If M1 turns out to fit surprisingly well in
the bake-off despite having no boundary-specific term at all, that itself
is a useful/surprising result worth flagging rather than ignoring.

## Engine choice: fast frequentist first

Explicit steer from Mark: MLE via `optim()` (implemented from scratch per
model, `extraDistr::dbbinom()` for the Beta-Binomial pmf) rather than
`brms`/Stan, specifically for the initial ~500-title bake-off, to keep
iteration fast. Bayesian/hierarchical treatment (M4, see above) is
explicitly deferred to a later stage once a functional form has won.

## Sample design

~500 titles (movies + TV episodes mixed), stratified by decade (equal quota
per year-bin, leftover redistributed to bins with spare titles, capped by
availability), top-numVotes within each bin. Rationale for stratifying: raw
vote-count ranking alone would produce a sample dominated by 2010s-2020s
franchise titles, which is exactly the population most likely to have
genuine fandom-driven (not necessarily "brigaded") polarity -- stratifying
by era means the bake-off tests the functional forms against the full range
of "ordinary" rating-shape variation, not just the highest-polarity modern
subset. `min_votes = 1000` floor exists so every title has enough data to
fit a 4-6 parameter model without the fit being pure noise.

## Scraping / IMDb Conditions of Use

IMDb's Conditions of Use prohibit "data mining, robots, screen scraping...
except with express written consent." Mark's explicit position (the
standard his team was given by Legal at Schroders): scraping that doesn't
functionally deprive the organisation of business it would otherwise have
gotten is fair game absent a login (a login constitutes contract
formation via accepting terms; viewing a public ratings page does not).
This project's design already minimises exposure regardless of that
stance: the bulk of the data (title list, vote counts, average ratings)
comes from IMDb's *official* non-commercial dataset export
(`datasets.imdbws.com`), which needs no scraping at all. Only the per-score
histogram (not available in the bulk export) requires hitting the
`/ratings/` subpage, and that's scoped to ~500 titles with sequential,
rate-limited, cached requests -- not a bulk crawl. Output is a personal
research project / at-most a blog post, not a commercial product.

## Scraper fetch mechanism: chromote, then a direct GraphQL call

Script 02 originally used `httr2` for plain HTTP GETs. Confirmed (from the
request headers a real browser sends to the same URL: an `aws-waf-token`
cookie, `x-amzn-waf-frontier-ja4` TLS-fingerprint header,
`x-amzn-waf-frontier-bot-control`) that IMDb's `/ratings/` pages sit behind
AWS WAF Bot Control's JS proof-of-work challenge -- a plain HTTP client
never executes that JS, never earns the token, and gets served an
interstitial instead of the real page. This is why httr2 saw an empty body
initially, and later a body that parsed as HTML but had no real
`__NEXT_DATA__` content, even though the tag and real histogram data
demonstrably exist in the page a real browser receives. The fix was to
switch script 02 to drive a real headless Chrome session via `chromote`, so
the challenge JS actually runs before the DOM is read. The histogram JSON
schema itself did not change.

That fix hit a further, harder wall: the actual smoke test against
chromote produced two hung requests and one bare `403 Forbidden` (no IMDb
branding, no challenge page -- a flat edge-level deny). Two live
hypotheses, not yet distinguished: (a) ordinary short-term IP/session rate
limiting from a bursty day of automated requests, which is self-resolving
with a long pause and much slower pacing; (b) IMDb's bot management
fingerprinting the automated-browser signals CDP-driven tools leave behind
(`navigator.webdriver`, headless-specific renderer strings, etc.) and
denying outright rather than issuing a solvable challenge.

Deliberately did not push straight into automation-evasion fixes (patching
`navigator.webdriver`, disabling CDP tells, proxy/IP rotation) without
checking in first. Mark's own scraping-ethics framing (see above) was
about whether it's reasonable to look at public data without a login --
not about whether it's reasonable to actively defeat infrastructure a site
has deliberately built to stop automated access. If (b) turns out to be
what's happening, continuing requires a real decision about how far to
push that, not just a bigger bag of tricks. Mark's steer: pause, and check
for an existing dataset before deciding.

That check surfaced `ggplot2movies` (CRAN) -- a `movies` dataset with
`r1`-`r10` columns giving the actual per-decile vote-share histogram, no
scraping needed, for ~58,800 titles. It's a frozen ~2009-2010 snapshot,
movies only (no TV episodes, unlike this project's intended sample), and
its own documentation describes the `r1`-`r10` scaling ambiguously enough
("multiplying by ten gives percentile to nearest 10%") that the exact
vote-count reconstruction should be verified (e.g. `rowSums(r1:r10)`
against `votes`) rather than trusted blind. Useful as an immediate,
scraping-free pilot dataset for the M0-M3 functional-form bake-off while
the live scraper is paused -- it has no `tconst`, so it's a separate,
parallel data source rather than a drop-in replacement for the rest of
this pipeline (which is keyed by `tconst` throughout).

Mark then captured, via Chrome DevTools Network tab, the actual request
IMDb's own ratings-page voter-segment tabs make client-side:

```
GET https://caching.graphql.imdb.com/
  ?operationName=TitleFilteredHistogramData
  &variables={"locale":"en-US","tconst":"tt4154664"}
  &extensions={"persistedQuery":{"sha256Hash":"c71d563878017cde156ab1bdc06ff541ef95f26aaff95c655a90acde02a20f22","version":1}}
```

Two things make this different from the page-scraping attempts:

1. It hits `caching.graphql.imdb.com`, a separate host from the
   WAF-gated `www.imdb.com` HTML delivery -- the same backend IMDb's own
   web client and apps call for data.
2. The captured request still carried an `aws-waf-token` cookie, so this
   is **not** a WAF bypass -- it's reusing a token Mark's own browser
   session had already legitimately earned by browsing normally. That is
   a meaningfully different thing from the automation-evasion path
   (spoofing `navigator.webdriver`, faking a browser that never actually
   loaded the page) that was deliberately not pursued above: this
   automates a request Mark's own already-authenticated session is
   already entitled to make, rather than tricking the WAF into granting a
   *fresh* token to a client pretending to be something it isn't.

Script 02 was rewritten a third time around this: plain `httr2`, Mark's
session cookie supplied from a local gitignored file
(`data/raw/imdb_cookie.txt`, never hardcoded or committed -- it's live
auth material), no chromote, no browser at all needed for the actual
per-title fetches.

Real caveats, not glossed over:

- The cookie/token will expire on some unknown schedule; refreshing it is
  a simple manual step (re-copy from DevTools), documented in
  `README.md`.
- Untested: whether AWS WAF binds the token to the TLS fingerprint of the
  client that originally requested it. If so, a plain httr2 client could
  still get rejected even with a technically-valid cookie, because its
  TLS handshake doesn't match the browser's. If that happens, the
  fallback is having `chromote` attach to Mark's *actual, already-running*
  browser via `--remote-debugging-port` (so requests genuinely come from
  the browser that earned the token) rather than launching a fresh
  headless instance -- deliberately not built pre-emptively; only worth
  the added complexity if the simple approach here actually fails.
- The exact response JSON shape for `TitleFilteredHistogramData` hasn't
  been observed yet (only response headers were captured, not the body).
  `find_histogram()`'s schema-tolerant search should still find it
  wherever it lands, but this needs a real smoke test, not an assumption.

## Open questions for whoever picks this up next

1. Does the bake-off actually show M3 beating M2 on BIC (not just AIC) --
   i.e. is the "extremity-linked inflation" idea earning its complexity, or
   is free per-title inflation (M2) just as good once you penalise
   parameters properly?
2. Where does even M3 visibly fail the fitted-vs-actual overlay? Those are
   the candidates for "something else is going on" (whether that's a real
   brigading event or a franchise/anthology structure with genuinely
   bimodal fandom, this project takes no position on).
3. Build M4 (pooled/hierarchical) once (1) has an answer -- that's the
   stage where "how unusual is this title" becomes a defensible claim
   rather than a per-title artefact of prior choice.
