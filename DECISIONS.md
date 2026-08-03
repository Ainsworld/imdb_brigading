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

~500 core titles (movie+tvEpisode candidates combined, stratified by decade:
equal quota per year-bin, leftover redistributed to bins with spare titles,
capped by availability, top-numVotes within each bin), **plus** a further
~250-title tvEpisode-only top-up using the same decade-stratification logic.
Rationale for stratifying: raw vote-count ranking alone would produce a
sample dominated by 2010s-2020s franchise titles, which is exactly the
population most likely to have genuine fandom-driven (not necessarily
"brigaded") polarity -- stratifying by era means the bake-off tests the
functional forms against the full range of "ordinary" rating-shape
variation, not just the highest-polarity modern subset. `min_votes = 1000`
floor exists so every title has enough data to fit a 4-6 parameter model
without the fit being pure noise.

**Why a separate TV top-up**: the core sample's stratified selection ranks
movie and tvEpisode candidates together by vote count within each decade
bin, and individual TV episodes essentially never out-vote movies -- so in
practice the ~500 core titles end up almost entirely movies despite
tvEpisode being an eligible type from the start. Mark wanted at least 1/3
TV representation, so rather than changing the core selection's behaviour
(and risk re-litigating a sampling design that's already been reasoned
through), a second, independent stratified draw of ~250 tvEpisode-only
titles is layered on top (excluding anything already in the core sample),
giving TV a guaranteed, deliberate share of the combined ~750-title sample
rather than leaving it to vote-count competition. A `sample_source` column
(`core` vs `tv_topup`) records which draw each row came from.

Known-brigaded titles (see below) are excluded from the candidate pool
*before* either draw, so neither the core sample nor the TV top-up can pull
in a title already flagged as contaminated.

## Sample selection refactor: three reasons for inclusion, one shared driver

By the time wave 2 (a votes-weighted draw, `01b_wave2_sample.R`) and a
generalised "fetch more, faster" top-up (`01c_topup_sample.R`) both
existed alongside the original core/tv_topup stratified logic in
`01_get_title_list.R`, Mark called the result out directly: "this whole
thing is crying out to be refactored... the code is feeling very un-DRY."
He was right, and diagnosed the actual cause correctly too, not just the
symptom -- there wasn't one copy-pasted bug to fix, there were three
different *reasons* a title deserves to be in the sample, each
implemented as its own bespoke script:

1. **Notable for its era** -- most-voted-on within each decade (the
   original core/tv_topup design).
2. **Representative of the whole population** -- votes-weighted random
   draw (wave 2).
3. **Deliberately interesting** -- a named, curated case. Mark pointed out
   that being known-brigaded is exactly this kind of reason, in the same
   sense the other two are reasons -- it just calls for its own explicit
   tag rather than a statistical draw at all.

**What changed** (`R/00_sampling.R`, new): each reason became a small,
pure "pool in, selected rows out" strategy function --
`sample_stratified_by_era()`, `sample_pps()`, `sample_explicit()` -- and
every script's job shrank to "which pool, which strategy, which tag,"
routed through one shared driver, `draw_sample()`. That function is the
only place that (a) excludes every tconst already in any
`*sample_titles*.csv` on disk, (b) tags the result with `sample_source`,
and (c) writes the CSV -- so none of that logic gets re-implemented, or
re-broken, the next time a new reason for inclusion shows up.

**The concrete trigger for doing this now, not just a tidiness pass**:
Mark asked whether bumping wave 2's `wave2_target_n` and re-running
`01b_wave2_sample.R` would safely draw "the extra ones." It wouldn't
have, for two reasons worth being explicit about rather than fixing
silently: (1) `wave2_target_n` was a per-run draw size, not a running
total, since the pool already excluded previous draws -- raising it
wouldn't cap the grand total at that number, it would draw that many
*more*; (2) re-running the script overwrote `wave2_sample_titles.csv`
wholesale, so the previous batch's entries would vanish from every sample
manifest on disk even though their `.rds` histogram caches were still
sitting there -- orphaned, no longer visible to `rehydrate_db()` or
analysis. `draw_sample()`'s `unique_sample_path()` fixes this at the
root: the first draw under a given tag gets a clean filename
(`core_sample_titles.csv`, `representative_sample_titles.csv`, ...), and
any later draw under that same tag gets an auto-timestamped filename
instead of silently overwriting the previous one -- so repeated tinkering
is safe by default, not just safe if you remember to rename something.

**Known-brigaded titles are now genuinely fetched, not only excluded**:
`01c_sample_curated.R` draws them (via `sample_explicit()`) into their
own `curated_brigaded`-tagged cohort, built from `basics`/`ratings`
directly rather than the `min_votes`-filtered `candidates` pool (a
curated case is worth fetching regardless of vote count). They're still
excluded from `candidates`, so `core`/`tv_topup`/`representative` can't
accidentally include them -- but their actual histograms are now on disk
and taggable, so a title flagged as known-brigaded can be directly
compared against the rest of the sample instead of only ever being kept
out of it. This is what makes the Taskmaster UK Series 18 question
(below) something this project can actually go and check.

**Concrete file changes**: `01b_wave2_sample.R` and `01c_topup_sample.R`
are gone (deleted, not left as stale duplicates -- see the note on file
permissions if you're wondering why that needed an explicit ask).
`01b_sample_representative.R` replaces both: one script, no fixed seed,
re-run any time with a new `target_n` for another batch.
`01c_sample_curated.R` is new, for the known-brigaded fetch.
`01_get_title_list.R`'s `core`/`tv_topup` draws became three lines calling
`draw_sample()` instead of a hand-rolled quota-allocation block -- but see
the next section for a further split that this refactor itself needed,
once it surfaced a genuine bug in the original single-file design.

**A second split, found while wiring this up, not planned in advance**:
the original single `01_get_title_list.R` both built `candidates` (needed
by `01b`/`01c` too, via `source()`) *and* drew the `core`/`tv_topup`
cohorts in the same file. That meant every time `01b` or `01c` sourced it
just to get `candidates`, the core/tv_topup `draw_sample()` calls at the
bottom ran again too -- and because `draw_sample()` auto-timestamps
rather than silently overwriting on a collision (the whole point of that
design, see above), each re-source would draw a *fresh, unwanted* extra
core/tv_topup batch rather than either skipping or clobbering. Caught
before it shipped, not after: `01_get_title_list.R` was split into
`01_build_universe.R` (bulk data + `candidates` + known-brigaded
resolution -- no draw, safe to source from anywhere any number of times)
and `01a_sample_core.R` (the one-time core/tv_topup draw, sourcing
`01_build_universe.R` itself). `01b`/`01c` now source `01_build_universe.R`
directly, never `01a`. The general lesson, worth stating plainly rather
than filing away silently: a "safe to re-run" primitive
(`draw_sample()`'s exclusion + auto-timestamp) doesn't make everything
built on top of it automatically safe to re-run too, if that thing is
being re-run as a side effect of sourcing a file for an unrelated reason.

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

**Update**: Mark's smoke test confirmed this works. The TLS-fingerprint-binding
concern above turned out not to matter in practice.

## Request pacing: kept deliberate, didn't try "fast until blocked"

Once the GraphQL approach worked, the natural next question was whether to
speed up requests for the ~750-title batch. Decided against it, for reasons
worth recording since "just go fast and back off if blocked" is the more
obvious instinct:

- The signal that flags automation here isn't really about speed -- ~750
  sequential requests against ~750 different titles with no other browsing
  in between is an obviously non-human *pattern* whether it takes 2 minutes
  or an hour. A short delay's main value is staying under simple
  per-window rate-count thresholds, not disguising the shape of the
  traffic.
- This session had already tripped two escalating blocks earlier the same
  day (chromote's hang-then-403). Whatever heuristic did that has already
  seen suspicious activity from this session/IP, so it's a reasonable
  guess that it's primed to react faster to anything else unusual, not a
  clean slate to test limits on.
- Recovery isn't obviously symmetric with slowing down after the fact --
  the observed pattern that day (hang, hang, then a flat deny) suggests
  these systems can ratchet up state that a "back off" strategy doesn't
  cleanly unwind. Given the actual cost of patience here is trivial (~750
  titles at 3-6s each is well under an hour, for a project with no
  deadline), and the cost of a bad outcome is re-authenticating or a
  harder block, this wasn't judged a close call.

Kept `fetch_histogram_cached(min_delay = 3, max_delay = 6)` rather than
tuning it down, and suggested running the ~750-title batch in a couple of
chunks (cheap given the on-disk cache) rather than one unbroken run.

**Update for wave 2**: that caution was explicitly conditional on not yet
knowing whether the GraphQL approach would hold up at all. It has --
~250+ fetches into wave 1 at the 3-6s pace, with no blocks. That's real
evidence updating the earlier risk assessment, not just impatience, so
wave 2 asks for faster pacing (0.75-1.5s, passed explicitly at the
`run_full_batch()` call site -- see `R/01b_wave2_sample.R`) rather than
literally zero delay. Reasoning for not going all the way to zero: the
pattern that would flag automation (many sequential single-title lookups
with no other browsing in between) doesn't go away just because it's
faster, so there's little real benefit to removing the last second of
pacing, and it costs nothing to keep it. `fetch_histogram_cached()`'s own
*default* stayed at 3-6s rather than being changed globally, so any future
call site that doesn't think about this explicitly still gets the
conservative behaviour by default.

## Histogram fetch failures: a real silent-signaling bug, found and fixed

After wave 2, Mark reported that "at some point" IMDb stopped actually
returning histograms, but that this happened without any visible error,
and that the scraper kept writing a cache file for each title regardless
-- which meant a later `fetch_missing()` run would never know those
titles needed retrying, because a file existing at all was the only
thing `histogram_is_cached()` checked.

This was investigated properly rather than patched on the strength of the
description alone -- Mark's own preference is for verified claims, and
"a bug fix based on a guess about what happened" isn't verification. No R
interpreter was available, so `duckdb` and `pyreadr` were installed in
this session's Python sandbox to query the actual `.duckdb` warehouse and
read the actual `.rds` cache files directly (3,750 of them). Two
genuinely separate things turned up, not one:

**1. The literal bug, confirmed.** Every cached histogram file was either
a 10-row tibble (a real fetch) or a 0-row tibble (any failure at all --
HTTP error, unparseable JSON, or a response with no recognisable
histogram in it, all funnelled through one generic `tryCatch`). Of 3,750
attempted fetches, 2,152 (57%) were 0-row. Every one of those 2,152 had
been silently treated by `histogram_is_cached()` as a *permanently
resolved* attempt -- indistinguishable from IMDb genuinely having nothing
to offer, whether or not that's actually what happened. That's the real
bug, confirmed exactly as reported: any future run would treat those
2,152 as done, forever, regardless of the actual reason they failed.

**2. What was actually causing the failures -- NOT what the framing
suggested.** Checking `data/raw/debug_graphql/` (which the old code
already saved a response dump to on every failure) showed all 2,152
failures were the *same*, well-formed response shape:

```json
{
  "data": { "title": { "aggregateRatingsBreakdown": { "histogram": {} } } },
  "extensions": { "disclaimer": "...", "experimentalFields": { "janet": [], "ratings": [] } }
}
```

`"histogram": {}` -- an empty object, not an error, not a WAF challenge
page, not a rate-limit response. Cross-referencing the failure rate
against each title's `numVotes` (from the bulk dataset, already in the
`titles` table) showed a strong, monotonic relationship with vote count,
not with time or fetch order:

| numVotes bucket | fetch count | failure rate |
|---|---|---|
| 1,000-2,000 | 177 | 89.8% |
| 2,000-5,000 | 358 | 82.1% |
| 5,000-10,000 | 324 | 69.1% |
| 10,000-50,000 | 711 | 65.1% |
| 50,000-100,000 | 536 | 61.2% |
| 100,000-500,000 | 1,283 | 49.3% |
| 500,000+ | 361 | 14.4% |

This is the opposite of what "IMDb stopped giving me histograms at some
point" would predict (a step change at some point in time). It looks
like a genuine, vote-count-dependent cutoff: IMDb doesn't compute a
ratings-demographic breakdown for a title until it has enough activity,
and returns an honest empty object rather than an error when it doesn't.
The reason it *felt* like something changed partway through wave 2 is
almost certainly that both `01a_sample_core.R`'s and
`01b_sample_representative.R`'s output CSVs are written/fetched
ordered by descending `numVotes` -- so later in any given run means
systematically lower-vote titles, which correlates directly with a
higher empty-response rate. Not a block. Not a time-based failure. A
real, stable feature of the data source that the old code had no way to
tell apart from an actual problem.

**What changed** (`R/02_scrape_histograms.R`, `R/00_files.R`):
`fetch_histogram()` now always returns a structured `fetch_result()`
(`tconst`/`status`/`detail`/`fetched_at`/`data`) instead of throwing on
an expected failure shape, with four statuses: `"ok"` (real histogram),
`"no_data"` (the confirmed empty-object case above -- final, not a
failure, not retried), `"http_error"` / `"parse_error"` (NOT final --
`histogram_is_cached()` returns `FALSE` for these, so `fetch_missing()`
will retry them). This is the actual fix: a genuine future block or
schema change now gets retried instead of silently fossilising as "done"
forever, while the (very common, entirely expected) "this title doesn't
have enough votes for IMDb to show a breakdown" case correctly stops
being retried pointlessly.

**Migration**: `R/migrate_histogram_cache_schema_once.R` (one-time, not
part of the numbered pipeline) rewrites all 3,750 existing cache files
into the new schema. It does NOT assume every existing 0-row file is
`"no_data"` -- it re-checks each one's saved `debug_graphql` response
against the exact confirmed empty-object shape, and only classifies it as
`"no_data"` if that matches. Anything that doesn't match (missing debug
file, different shape) becomes `"unknown_legacy_failure"` -- NOT final,
so it'll be retried rather than the migration quietly assuming it's fine.
Safe to re-run (already-migrated files, recognisable by already having a
`$status` field, are left untouched).

**A separate, NOT-yet-resolved finding, flagged rather than fixed**:
looking at the 1,598 histograms that DID come back successfully, the sum
of `vote_count` across all 10 ratings is consistently only ~3-5% of the
title's real `numVotes` (median ratio ~4.2%, tight in the 3.5-4.9%
interquartile range, stable across the entire fetch history from the
very first smoke-tested title onward -- Shawshank Redemption, tt0111161,
3,213,043 real votes vs 151,802 in the fetched histogram, a 4.7% ratio,
present in the very first "confirmed working" smoke test, not something
that developed later). This is NOT a duplicate/garbage-response problem
-- every title's histogram is genuinely unique (checked: zero duplicate
vote-count vectors across all 1,598), and the ratio correlates strongly
with total votes (r = 0.97), which rules out a fixed-size sample and is
consistent with either a genuinely representative percentage-based
subsample, or a response scoped to some window (e.g. recent activity)
rather than lifetime votes.

**This has not been independently verified against a live page** --
`mcp__workspace__web_fetch` returned nothing for the ratings page (the
known WAF gate), and Claude in Chrome wasn't connected in this session.
The honest position is: this project doesn't currently know whether
`TitleFilteredHistogramData`'s histogram represents (a) a genuinely
representative subsample of all votes (fine for characterising *shape*,
just with a smaller effective sample size than `numVotes` implies), or
(b) a recency-windowed subset (which could bias the shape itself, in
exactly the kind of way this project cares about -- recent controversy-
driven voting looking different from steady-state opinion). Recommend
Mark check the actual "IMDb users" ratings-breakdown widget for a known
title in his own browser (session, real page) and compare its displayed
total to `numVotes`, before trusting the M0-M3 fits as characterising the
*whole* vote history rather than some recent slice of it.

**Mark's own hypothesis, worth taking seriously**: the captured request's
`locale` variable is `"en-US"` (a country-specific locale, not just a
language tag) and the headers carry `X-Imdb-User-Country: US` explicitly
-- "TitleFilteredHistogramData", filtered to exactly that. Mark reports
not finding any captured GraphQL call in his own browser's network tab
that *doesn't* carry a country filter. This fits the evidence at least as
well as the recency-window guess above, and better explains why the ratio
scales with (rather than being independent of) total votes -- different
titles genuinely have different US-vs-rest-of-world audience splits.
`R/diagnose_locale_filter.R` (new, one-off, not part of the pipeline) is a
small experiment Mark can run himself: it re-fetches a single high-vote
title (Shawshank) under a handful of `locale` values and with/without the
country/language headers, prints the resulting totals side by side, and
saves every raw response for manual inspection. If varying these moves
the total meaningfully, the hypothesis is confirmed, and it means every
histogram fetched so far (not just the ambiguous ones) is scoped to one
country -- which would call for re-fetching the whole cache under a
corrected (or explicitly acknowledged) scope, not just topping it up.
That's a big enough decision to make once there's a confirmed result, not
before.

This matters more than the signaling bug above -- the bug is now fixed either way, but
this open question bears on whether the underlying data means what the
project has been assuming it means.

## A second real bug: read_csv() guessing different types for the same column

Found while testing the locale/country hypothesis above -- fetching the
`curated_brigaded` cohort via `fetch_missing()` failed with `dplyr::bind_rows()`
unable to combine `year_bin <character>` with `year_bin <double>`.

`year_bin` is always a string in R (`sample_stratified_by_era()`/etc.
build it as either `"pre-1950"` or a decade coerced via `as.character()`),
but `read_all_sample_titles()` (`00_files.R`) used to call `read_csv()`
with automatic type guessing, independently per file. `core_sample_titles.csv`
spans back far enough to actually contain the string `"pre-1950"`, so
`read_csv()` correctly guesses `year_bin` as character there -- but
`curated_brigaded_sample_titles.csv` is entirely modern titles (Captain
Marvel, Snow White, She-Hulk...), so every one of its `year_bin` values
looks like a plain number, and `read_csv()` guessed *that* file's column
as double. `map_dfr()` binding both files together then fails outright,
exactly as reported.

**Fix, round 1**: `read_all_sample_titles()` was changed to read every
sample CSV with an explicit `col_types` schema (`sample_titles_col_types`,
`00_files.R`) rather than trusting per-file guessing at all -- pinned for
every column, including `fetch_order`, on the assumption every sample CSV
would have it.

**That assumption was wrong, and round 1 introduced a new (harmless but
real) warning**: `fetch_order` is a column `draw_sample()` (`00_sampling.R`)
adds, which didn't exist before the sample-selection refactor. Mark still
had `bakeoff_sample_titles.csv` on disk -- a genuine, pre-refactor file
(the combined core+tv_topup draw from before 01/01a/01b/01c were split
apart) that predates `fetch_order` entirely, and it's the *only* copy of
that cohort's data (`01a_sample_core.R` hasn't been re-run since the
split, so `core_sample_titles.csv`/`tv_topup_sample_titles.csv` were never
actually written -- checked directly: `bakeoff_sample_titles.csv` (750
titles), `wave2_sample_titles.csv` (3,000), and `curated_brigaded_sample_titles.csv`
(31) have zero overlapping tconsts and sum to exactly the 3,781 titles
`rehydrate_db()` reported, so nothing was lost or duplicated -- this
really is live data, not a stale leftover to delete). Pinning
`fetch_order` in the schema made `read_csv()` warn "named parsers don't
match the column names" on that file every time.

**Fix, round 2**: `fetch_order` was removed from the pinned schema
(everything else stays pinned) and is instead read via normal type
guessing when present (safe -- every file that has it uses plain small
integers, no cross-file conflict risk) and explicitly backfilled as `NA`
when a file doesn't have it at all. Nothing downstream depends on its
value, so this is a non-issue for old rows, not a silent data-quality
problem.

**A more important bug, found while fixing this**: `draw_sample()` set
`fetch_order = sample(row_number())` -- a genuinely shuffled column value
-- but never actually reordered the *rows* to match it. The physical row
order stayed whatever `strategy()` produced: descending `numVotes` for
`sample_stratified_by_era()` (core/tv_topup), or `sample_pps()`'s own
independent internal shuffle for the representative cohort. Since
`run_full_batch()` just processes a CSV's rows top to bottom, the
"interrupted mid-batch still leaves an unbiased subsample" property this
column exists for was never actually true for core/tv_topup -- and this
is also the real, root-level explanation for why the `no_data` rate
looked like it climbed over the course of a fetch run (see the histogram
fetch failures section above): later rows in that CSV genuinely were
lower-vote titles, sorted that way, not a random subset of the full draw.
Fixed by adding `arrange(fetch_order)` immediately after the column is
assigned in `draw_sample()`, so physical row order matches the recorded
value for every strategy, uniformly, going forward. This doesn't
retroactively fix `bakeoff_sample_titles.csv` (already fetched, in
descending-vote order, permanently) but does mean any cohort drawn from
here on is genuinely safe to interrupt.

## Wave 2: votes-weighted random sample

Wave 1's decade-stratified design is deliberate: it makes sure the
functional-form bake-off sees the full range of "ordinary" rating-shape
variation, not just whatever recent franchise titles vote-count ranking
alone would surface. That's the right design for *comparing candidate
models*, but it's a poor design for the eventual goal of the project (per
Mark's original brief -- apply the winning form "to thousands of (or even
all) of the things reviewed to get mass insights") -- deliberately
oversampling quiet 1950s titles relative to their real prevalence isn't
representative of IMDb's actual population.

Wave 2 addresses that directly: a probability-proportional-to-votes random
draw (`dplyr::slice_sample(weight_by = numVotes)`) across the *entire*
eligible pool (same filters as wave 1 -- non-adult, `min_votes` floor,
verified known-brigaded titles excluded -- minus whatever wave 1 already
picked, so it's additive rather than overlapping). No decade stratification
this time; the point is to mirror IMDb's real, vote-weighted population
rather than deliberately rebalance it.

**Why fetch order matters here specifically**: wave 1's sample CSV happens
to be sorted by vote count (an artefact of how it's built, not a design
choice), so if that fetch had been interrupted partway, whatever was
fetched so far would have been biased toward the highest-vote titles.
Wave 2's output CSV is written with an explicit `fetch_order` column
already shuffled (and shuffled twice, in fact -- `slice_sample()`'s own
weighted draw plus an extra explicit `slice(sample(n()))` afterward, since
the fetch-order guarantee mattered enough not to quietly depend on an
implementation detail of one function). `run_full_batch()` fetches
whichever CSV it's given in that CSV's existing row order, so an
interrupted wave-2 run leaves an unbiased random subsample of the full
intended draw, regardless of when it stops.

**Fixed seed** (`set.seed(20260728)` in `R/01b_wave2_sample.R`): makes the
draw and its fetch order reproducible across re-runs of the script, rather
than a fresh, different 1000 titles every time it happens to get re-sourced
(e.g. after an interruption). Change the seed deliberately if a genuinely
different draw is wanted.

**Plumbing change this required** (superseded by the DuckDB migration
below, kept here for the history): `run_full_batch()` used to hardcode
writing `data/processed/histograms_raw.csv` on every call -- fine for one
wave, but a second wave calling it again would have silently overwritten
wave 1's compiled output (the per-title cache files themselves would have
been safe, but the combined analysis-ready CSV wouldn't have been). First
fix was splitting this into `run_full_batch()` (fetch + cache only) and a
`compile_histograms(sample_csvs, out_path)` that rebuilt the combined file
from the cache. That fix worked, but Mark pointed out (correctly) that it
was still clunky: every new wave meant a new CSV, and remembering to widen
the `compile_histograms()` call to include it. Replaced by the database
approach below, which removes the compile step (and the wave-CSV
bookkeeping) entirely.

## Storage layer, round 1: CSVs + per-title `.rds` cache -> shared DuckDB store

**Superseded by the next section** (files vs. warehouse) -- kept here for
the history, since it's a real intermediate step and the reasoning that
led past it matters. The short version of why it didn't survive: it moved
scraping from writing files to upserting into DuckDB directly, which
solved the original "clunky compile step" complaint but replaced it with
a *different* coupling -- scraping now had to know about the database at
all, and every fetch touched it. Mark's next request (below) was that even
this was too tight: scraping should touch only files, full stop, with a
wholly separate rebuild step for anything that wants to query it.

Mark's framing of the problem was exactly right and worth recording
verbatim-in-spirit: scraping (01/01b/02) and analysis (03-06/app.R) should
be *loosely coupled* -- scraping's job is "make sure the data for these
titles exists somewhere," analysis's job is "read whatever data exists,"
and neither should need to know about the other's internal bookkeeping
(which wave a title came from, which CSV to read, whether a compile step
has been re-run recently). The CSV-per-wave + `.rds`-per-title-cache +
manual `compile_histograms()` design got the mechanics right but not that
property: adding titles later meant a new numbered script, a new CSV, and
remembering to widen the compile call -- friction that would only grow
with more waves.

**What changed** (`R/00_db.R`, new): a single DuckDB file
(`data/imdb_polarisation.duckdb`) with two tables --
`titles` (tconst PRIMARY KEY, plus the sample metadata: titleType, year,
genres, votes, which `sample_source` added it, when) and `histograms`
(tconst + rating 1-10 + vote_count, PRIMARY KEY on tconst+rating). Upserts
throughout (`INSERT OR REPLACE`), so re-running any step is always safe.

- `01_get_title_list.R` and `01b_wave2_sample.R` upsert their sample rows
  into `titles` (still also writing a CSV, kept as a human-readable
  snapshot of that run -- but it's no longer what anything *reads*).
- `02_scrape_histograms.R`'s `fetch_histogram_cached()` now checks
  `histograms` for an existing 10-row set instead of a `.rds` file, and
  upserts there instead of `saveRDS()`. New `fetch_missing()` is the
  general "fetch whatever's pending" entry point: it asks the database
  directly for tconsts in `titles` without a full histogram yet --
  regardless of which script or wave put them there -- shuffles the order,
  and fetches. Adding "another couple of thousand titles" later is now:
  draw more rows into `titles` (excluding `db_read_titles()`, so no
  overlap with anything already drawn by *any* prior wave), call
  `fetch_missing()`. No new numbered script required, no wave to name.
- `03_fit_models.R`, `04_compare_models.R`, and `05_visualise.R`'s
  `load_bakeoff_data()` (shared by 06 and `app.R`) all read `titles` and
  `histograms` straight from the database now, rather than fixed CSV
  paths -- so they automatically reflect however many waves have been
  fetched by the time they're run, with no path to update.
- `compile_histograms()` is gone -- there's nothing to compile. The
  database *is* the compiled state at all times.

**Migration**: wave 1 and the start of wave 2 were fetched before this
existed, as CSVs + `.rds` files. `migrate_existing_titles()`
(`01_get_title_list.R`) and `migrate_existing_cache()`
(`02_scrape_histograms.R`) backfill the database from whatever's already
on disk -- both upsert-based, safe to re-run, and meant to be run once
each rather than as part of the normal pipeline.

**Why DuckDB specifically, not SQLite**: matches the earlier
recommendation for the ~200MB bulk TSVs (before this refactor, that
recommendation had been made but not acted on). Worth being honest about
a real trade-off here: this store's *write* pattern -- small, frequent,
single-row-ish upserts during scraping -- is more classically SQLite's
territory than DuckDB's (DuckDB is columnar/OLAP-oriented; SQLite is the
usual choice for exactly this kind of incremental transactional write).
At this project's scale (low thousands of rows, one writer, no
concurrent access) that distinction is a non-issue in practice, and
DuckDB's read-side benefits (native TSV reading for the bulk datasets,
dbplyr/lazy-query integration for the *analysis* side, which really is
OLAP-shaped -- joins and aggregates across the whole sample) outweigh the
purist argument for SQLite here.

**Untested**: `fetch_histogram_cached()` opens and closes a fresh DuckDB
connection on every call via `with_db()` (twice per title needing a
fetch -- once to check, once to write). This is correct but hasn't been
checked for performance or Windows file-locking behaviour at the scale of
thousands of calls in a row. If that turns out to be slow or flaky, the
fix is threading a single open connection through a whole batch run
(`run_full_batch()`/`fetch_missing()` opening one connection and passing
it down) rather than reconnecting per title -- deliberately not built
that way pre-emptively, since the simpler per-call version is correct and
it's not worth the added complexity unless it actually causes a problem.

## Storage layer, round 2: operational files vs. data warehouse (the Schroders standard)

After round 1 (above) was working, Mark asked directly: "Weren't we going
to be using duckdb?... I assume the pattern to adopt would be something
that puts info into the db from what's in the compiled files from running
01 and 02, i.e. have a pretty loose coupling between the scraping and the
analysis." That framing -- scraping produces files, a separate step loads
files into the DB -- is *not* what round 1 actually built: round 1 had
scraping upsert straight into DuckDB, no files-then-load step at all. So
even though round 1 removed the old compile-step clunkiness, it introduced
a new, tighter coupling: `fetch_histogram_cached()` had to import
`00_db.R` and touch the database on every single call.

Mark's follow-up made the intended design explicit, and it's worth quoting
because it's the actual spec this section implements:

> "I would rather we keep the coupling even looser. Scraping and fetching
> operates by getting and saving files. Separately, there's a process to
> 'rehydrate' the database from the files, which powers analysis. The
> files are like the 'operational database' and duckdb is like the data
> warehouse. This was our standard practice at Schroders, to think of the
> two steps as being thoroughly distinct."

**What changed, concretely:**

- **`R/00_files.R` (new)** is now the entire operational layer, and the
  only thing 01/01b/02 depend on. It defines what "known titles" and
  "cached histograms" mean purely in terms of files on disk:
  `read_all_sample_titles()` (every `data/processed/*sample_titles*.csv`,
  matched by naming convention, row-bound and de-duplicated on `tconst`),
  `histogram_cache_path()`/`histogram_is_cached()` (one
  `data/raw/histograms/{tconst}.rds` per attempted fetch), and
  `titles_missing_histograms_from_files()` (a pure file-vs-file diff:
  every tconst in every sample CSV that doesn't yet have a cache file).
- **`01_get_title_list.R` / `01b_wave2_sample.R`** (the latter later
  generalised into `01b_sample_representative.R` and split further --
  see "Sample selection refactor" below; the DB-coupling point made here
  still applied to it before that happened): no longer import
  `00_db.R` at all. They write a `*sample_titles*.csv` and stop -- no
  upsert, no database call anywhere in either script. The already-drawn
  exclusion check in `01b` (previously an anti-join against
  `db_read_titles()`) is now an anti-join against
  `read_all_sample_titles()` -- same logic, file-sourced instead of
  DB-sourced.
- **`02_scrape_histograms.R`**: `fetch_histogram_cached()` no longer
  touches DuckDB either. It checks `histogram_is_cached(tconst)`; if the
  `.rds` file exists (success *or* a recorded failure -- both are
  legitimate final cache states, so a prior failure isn't silently
  retried every run) it reads and returns that; otherwise it fetches,
  saves the result via `saveRDS()`, and returns it. `fetch_missing()` now
  asks `titles_missing_histograms_from_files()` for its pending list --
  purely file-vs-file, same as everything else in this script.
  `migrate_existing_cache()` (round 1's one-time DB-backfill helper) is
  deleted outright: there's no migration concept left once the files
  themselves are always the source of truth and the warehouse is always
  rebuilt fresh from them.
- **`R/00_db.R`**: now purely the warehouse. `rehydrate_db()` reads
  everything currently on disk via `00_files.R` (every sample CSV, every
  cached histogram) and does a full `DROP TABLE IF EXISTS` +
  `dbWriteTable()` for both `titles` and `histograms` -- a wholesale
  rebuild, not an incremental upsert, so the warehouse can never end up
  holding stale or orphaned rows left over from an earlier run. This
  replaces round 1's `ensure_schema()`/`upsert_df()`/`INSERT OR REPLACE`
  machinery entirely -- there's no per-row upsert logic anywhere in this
  design, because nothing ever writes to the warehouse incrementally.
  `db_read_titles()`/`db_read_histograms()` keep the same names and
  signatures as round 1, so 03/04/05 needed no code changes at all --
  they already read via those functions, which is exactly the boundary
  this design wants analysis to sit behind.
- **`rehydrate_db()` is never called automatically.** Not by scraping, not
  by 03/04/05 themselves. It's a deliberate, visible, single-line step you
  run yourself when you want analysis to see the latest fetches --
  matching Mark's framing that operational-store and data-warehouse are
  "two thoroughly distinct steps," never one system quietly doing both
  jobs on your behalf.

**Practical consequence, which is the whole point**: adding "another
couple of thousand titles" later is now: (1) write a new
`*sample_titles*.csv` (anything that excludes `read_all_sample_titles()`
when it draws), (2) call `fetch_missing()`, (3) call `rehydrate_db()` once
when you're ready to look at the results. No wave-tracking, no upsert
logic, no shared database connection during scraping at all -- and the
`.duckdb` file itself is now fully disposable: delete it, call
`rehydrate_db()`, and it's back, byte-for-byte equivalent, from the files.

**Why this is a real architectural improvement and not just relabeling**:
round 1's design was already loosely coupled in the sense Mark first asked
for (no compile step, no wave-CSV bookkeeping) -- but "loosely coupled"
still meant every scrape touched a shared, stateful resource. Round 2
means scraping has *zero* dependency on anything except the filesystem,
which is the property that actually matters for "I can run this scraper
anywhere, any time, without anything else running or configured, and
sort out what it means for analysis later, separately, on my own
schedule."

## Known-brigaded exclusion list: verification pass

**Note (see "Sample selection refactor" above): "exclude" here means
excluded from the statistically-drawn cohorts (`core`/`tv_topup`/
`representative`), not excluded from fetching entirely.
`01c_sample_curated.R` now deliberately fetches every title on this list
into its own `curated_brigaded`-tagged cohort, precisely so it can be
compared against the rest of the sample rather than only ever kept out of
it. The verification writeup below is unchanged and still describes what
is/isn't on the list and why.**

Mark wanted a hand-curated list of titles with well-documented rating
manipulation, to exclude from the core bake-off sample so it isn't seeded
with titles already known to have a contaminated vote history. He supplied
research from Gemini as a starting point. That research was **not** taken
at face value -- it had the hallmarks of unverified LLM output (bare
"Reddit"/"Fandom"/"MovieWeb" citation stubs with no real links, some claims
reading as forum folklore rather than documented fact), and Mark's own
standing preference is for verified citations and direct quotes on
empirical claims. Each claim was checked against real, independent press
coverage (and, for the one academic-paper claim, the actual paper) before
anything was treated as fact.

**What checked out** (real, independently corroborated by multiple
mainstream sources, now in `reference/known_brigaded_titles.csv` with
`confidence = verified`): Captain Marvel (2019), The Little Mermaid (2023),
Sadak 2 (2020), Star Wars: The Last Jedi (2017), Snow White (2025), The
Lord of the Rings: The Rings of Power (2022, whole series), The Acolyte
(2024, whole series), She-Hulk: Attorney at Law (2022, whole series -- a
genuinely textbook bimodal case: 44.1% of votes at 1/10 *and* 44.4% at
10/10 simultaneously), The Last of Us S1E3 "Long Long Time" (2023, ~211k
votes vs a few tens of thousands on neighbouring episodes), and Game of
Thrones S8E6 "The Iron Throne" (2019, rated 4.4 vs a 9.1 combined average
for the previous seven seasons).

**Kept but flagged `contested`, NOT auto-excluded**: the Dark Knight (2008)
/ Godfather (1972) "vote war" story. Real evidence exists (Godfather's
1-star share moved from 6.1% to 6.4% around The Dark Knight's release) but
it's small and the sourcing itself calls it "subtle" -- a different
category of evidence from the verified entries above. `01_build_universe.R`
only excludes `confidence == "verified"` rows from `candidates` by default;
these two stay in
the reference file as a flagged judgement call rather than silently
affecting the sample either way.

**Dropped entirely** (couldn't find independent corroboration, treated as
unverified rather than included on Gemini's say-so): the "Breaking Bad
Ozymandias defends its 10.0 by brigading challengers" story, Attack on
Titan episode brigading, the Turkish film *Kod Adı: K.O.Z.*, the Polish
film *Gerek* / "The Cost of Deception", and the Gintama/anime-rivalry
brigading claims. None of these are necessarily false -- they just
couldn't be substantiated in the time available, and "a claim I couldn't
verify" is a materially different thing from "a claim that's false."

**Excluded on a different basis**: United Passions (2014). The IMDb rating
(~2.1/10) and terrible reception are real, but critics agreed with the
audience here (0% on Rotten Tomatoes, a Metacritic score of 1) -- this
looks like a genuinely, uniformly bad film rather than a case of two
opposed voting populations distorting an otherwise-normal consensus. It
doesn't fit what this project's exclusion list is *for* (contamination of
an otherwise-plausible distribution), so it was left out rather than
force-fit in.

**The one claim that turned out to be fabricated**: Gemini's research
specifically attributed a finding to a named academic paper -- that a 2025
PLOS ONE Taskmaster UK study found Series 18 (featuring Rosie Jones) was
the show's lowest-rated season (~7.2 vs a ~8.0 baseline) due to ableist
brigading, and gave a specific statistic (R² ≈ 0.017) as if it came from
that analysis. Fetching the actual paper (Silver, *PLOS ONE* 2025,
doi:10.1371/journal.pone.0331064) confirmed the R² = 0.017 figure is real
-- but it's the correlation between game-mechanic scoring dynamics and
IMDb rating across the *whole show*, not anything specific to Series 18.
The paper's own abstract states its data covers "Taskmaster UK
(2015–2023)" -- Series 18 aired September–November 2024, so it structurally
cannot be part of that dataset. Searching the full fetched paper text for
"Rosie" or "Series 18" returned zero matches. Gemini appears to have welded
a real number from a real paper onto an unrelated, invented claim about
what that paper found.

The underlying harassment of Rosie Jones is real and well-documented
independently (Alex Horne, the show's creator, is on record in multiple
outlets calling abuse directed at her "really disgusting" after her Series
18 casting was announced) -- but whether that translated into a measurable
IMDb rating effect for Series 18 specifically was **not** found in any
source checked. This is now flagged in the reference file's notes as
unverified rather than included in the exclusion list, with a suggestion
to check it directly: the scraper works now, so pulling Series 18's actual
episode histograms and comparing to other series is a real test rather
than a research question.

**Mechanism**: exclusion entries are resolved to real `tconst`s inside
`01_build_universe.R` (`resolve_known_brigaded()`) by joining against the official bulk datasets
(`title.basics` for movies/series, `title.episode` for specific episodes
by season/episode number), not by hardcoding IDs that could easily be
wrong. The only IDs trusted directly (via a pre-filled `known_tconst`
column) are ones confirmed from a live source during this verification
pass: Captain Marvel (tt4154664, which also happens to be the exact title
Mark's captured GraphQL request used), Sadak 2 (tt7886848), and Game of
Thrones S8E6 (tt6027920). Any reference-file entry that fails to resolve
prints a warning and excludes nothing (rather than erroring or guessing) --
read the console output after running script 01.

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
4. Worth actually pulling Taskmaster UK Series 18's episode histograms
   (now that the scraper works) and comparing to the other 17 series --
   the underlying Rosie Jones harassment is real and well-documented, but
   whether it shows up as a measurable rating-shape effect for that series
   specifically was asserted by Gemini's research and could not be
   verified from any source checked (see the exclusion-list verification
   section above). This is a genuine empirical question this project can
   now actually answer rather than take on faith either way -- Series 18
   isn't currently on `known_brigaded_titles.csv` (its inclusion was the
   fabricated-citation claim, not a verified one), so answering this means
   adding it as its own `curated_brigaded`-style entry (or a one-off fetch)
   rather than assuming `01c_sample_curated.R` already covers it.
5. The known-brigaded reference list is a first pass, not a final one --
   several claims were dropped for lack of verification rather than
   confirmed false (see above). Worth revisiting/expanding as more cases
   surface, rather than treating the current list as complete.
6. **RESOLVED, in progress**: the browser-attach fetch mechanism is
   validated (see "Resolved: the mechanism works, but not quite the way
   first planned" below) and `02_scrape_histograms.R` now defaults to it.
   The old cache (every histogram fetched before this point) has been
   deleted -- it reflected Turkey's country filter, not global sentiment.
   The full re-fetch itself (thousands of titles, each taking several
   seconds over a real browser) hasn't been run yet -- that's the actual
   next step, needs Chrome running with the debug flag + non-default
   profile (see that section for the exact command).
7. Once the full re-fetch completes, re-run `rehydrate_db()` before
   trusting any analysis -- the warehouse still holds the old, deleted
   Turkey-only rows until that happens.
8. `fetch_histogram_browser()`'s "no_data" classification is an unvalidated
   heuristic (string-match, not an exact JSON path) -- worth spot-checking
   the first several real "no_data" results against their saved debug HTML
   once the re-fetch is under way, the same way the GraphQL engine's
   no_data shape was verified before being trusted.

## The global histogram was never what we were fetching: the Apollo persisted-query-hash saga

Mark noticed something odd by eye: sorting the fetched-so-far cache by
`hist_total / numVotes`, Turkish-language titles were capturing 70-90% of
their real vote count under this project's histogram fetch, while
international hits (Shawshank included) captured only single digits. His
question -- "is it possible that all the fetching we've done so far was
Turkish votes?" -- turned out to be exactly right, though it took a few
wrong turns to actually prove.

**First wrong turn (mine): locale/header parameters.** Tested whether the
GraphQL request's `locale` variable or `X-Imdb-User-Country`/
`X-Imdb-User-Language` headers controlled scope
(`R/diagnose_locale_filter.R`). Result: five variants (en-US, en-US with no
headers, en-GB, en, en with no headers) all returned byte-identical JSON
and identical totals for Shawshank (151,833-151,838 votes, the small
difference just natural growth between fetches). **Locale and headers have
zero effect on scope -- ruled out directly, not assumed.**

**Second wrong turn (also mine): GeoIP.** Reasoning that if it's not a
client-sent parameter, it must be server-side IP geolocation. Mark
disproved this immediately and correctly: `ipinfo.io` confirmed his actual
location as Florence, Tuscany, Italy at the time
(`$country [1] "IT"`), not Turkey. Retracted.

**The actual mechanism, found by Mark watching the real UI**: IMDb's
ratings-breakdown widget has country-filter buttons (USA, UK, etc.).
Clicking each one fires a GraphQL request with the exact same
`operationName` (`TitleFilteredHistogramData`) and the exact same
`variables` (`{"locale":"en-US","tconst":...}`) -- but a **different
persisted-query `sha256Hash`** per filter. Apollo persisted queries are
keyed by the literal query text the client would send; IMDb has evidently
registered one query per named filter rather than one parameterised query.
The filter isn't a parameter at all -- it's baked into which hash you use.

`R/diagnose_persisted_query_hash.R` compared the hash this project has used
since day one (`c71d5638...`) against newly-captured USA (`c39905b6...`)
and UK (`c500787d...`) hashes, all against Shawshank (real `numVotes` ~3.21M):

| label | hash | total_votes |
|---|---|---|
| original (in use) | c71d5638... | 151,838 |
| USA filter | c39905b6... | 679,073 |
| UK filter | c500787d... | 267,131 |

**Confirmed beyond reasonable doubt** once Mark uploaded a View Source
capture of the actual ratings page HTML: the genuine global histogram
*is* server-rendered directly into the page's `__NEXT_DATA__` payload (no
separate GraphQL call needed for it at all -- Mark's own prior, based on
watching the graph "drop in" a couple of seconds after page load, was
right that it doesn't fire a distinct client-visible request). That
payload also carries a `ratingsSummaryByCountry` breakdown for the top 5
countries:

```
"histogramValues":[...] sums to 3,214,727 (matches real numVotes almost exactly)
"ratingsSummaryByCountry":[
  {"country":"US","voteCount":679125},{"country":"GB","voteCount":267139},
  {"country":"IN","voteCount":161756},{"country":"TR","voteCount":151847},
  {"country":"DE","voteCount":96123}]
```

US = 679,125 vs the USA hash's 679,073. UK = 267,139 vs 267,131. **Turkey =
151,847 vs this project's own "original (in use)" hash's 151,838** -- three
independent confirmations, each within single-digit votes (natural growth
between fetches). The hash `02_scrape_histograms.R` has used since the
project's very first commit is Turkey's country filter. Every "ok"
histogram currently cached reflects Turkish voters specifically, not a
global or representative sample.

**Where things stand on actually fetching the real thing.** The global
histogram lives in page HTML, and `www.imdb.com` is WAF-gated (this is the
same AWS WAF Bot Control block that caused this project's original pivot
to GraphQL, months ago) -- confirmed still fully in effect twice more this
session:

- `R/diagnose_ratings_page_html.R`: reusing the GraphQL-earned cookie
  against `www.imdb.com/title/.../ratings/` returned HTTP 202 and a
  genuine WAF JS-challenge page (`challenge.js` from `token.awswaf.com`,
  `AwsWafIntegration.getToken()`, no real content) -- despite
  `window.awsWafCookieDomainList = ['imdb.com']` suggesting the cookie
  ought to be domain-wide.
- `R/diagnose_www_cookie.R`: even a cookie captured from a fresh, real
  browser load of *that exact page* (not the GraphQL one) got the same
  202 challenge page back. Plain cookie-reuse is now ruled out entirely --
  the WAF token is bound to something a plain `httr2` client can't
  reproduce (TLS/HTTP fingerprint is the standing, unproven leading
  candidate).

Next and current plan: `R/diagnose_chromote_attach.R` attaches `chromote`
to Mark's own already-running, already-authenticated Chrome via
`--remote-debugging-port` (a real, visible browser window Mark drives
day-to-day, not a fresh headless instance -- a fresh headless chromote
launch was tried right at the project's start and hit an escalating block,
almost certainly headless-fingerprinting, a different failure mode from
this). Not yet run -- needs Mark to relaunch Chrome with the debug flag
first thing in the morning.

## Resolved: the mechanism works, but not quite the way first planned (Chrome 136)

The first attempt to relaunch Chrome with `--remote-debugging-port=9222`
against Mark's normal profile silently failed -- no error, the port just
never opened, confirmed both by the R connection attempt and by visiting
`http://localhost:9222/json/version` directly in the browser. Fully
quitting every `chrome.exe` process first (in case a background instance
was silently absorbing the relaunch) made no difference either.

The actual cause, confirmed from Chrome's own developer blog rather than
guessed: a real, deliberate security change, not a bug or misconfiguration.

> "from Chrome 136 we're making changes to the behavior of
> `--remote-debugging-port` and `--remote-debugging-pipe`. These switches
> will no longer be respected if attempting to debug the default Chrome
> data directory. These switches must now be accompanied by the
> `--user-data-dir` switch to point to a non-standard directory."
> -- [Chrome for Developers blog, March 2025](https://developer.chrome.com/blog/remote-debugging-port)

Chrome added this specifically to stop attackers using remote debugging to
steal cookies from an already-logged-in profile -- precisely the mechanism
this project was hoping to (legitimately) reuse. Good security move; it
just meant the plan needed adjusting rather than working as originally
written.

**Fix**: point Chrome at a throwaway, non-default profile alongside the
debug flag, rather than the real one:

```
Start-Process "C:\Program Files\Google\Chrome\Application\chrome.exe" `
  -ArgumentList "--remote-debugging-port=9222", "--user-data-dir=C:\temp\imdb_chrome_debug"
```

This trades away session/cookie reuse (the fresh profile starts blank) for
something that still works for this specific job: the ratings page needs
no login, only a genuine browser solving WAF's JS challenge on its own --
which a real, visible (non-headless) window does regardless of which
profile it's pointed at, unlike the headless chromote instance that got
blocked at the very start of this project.

**Validated, not just assumed working**: `diagnose_chromote_attach()`
against Shawshank (tt0111161) returned the full 10-row histogram after
~2s (the WAF challenge resolving itself, same as a human page load):

```
rating vote_count
     1      43529
     2       5657
     ...
    10    1765441
Total votes in histogram: 3214944
```

Compared against the View Source capture from earlier the same day
(3,214,727 total): a 217-vote difference, concentrated in the highest
(largest) bins in roughly the proportion you'd expect from a few hours'
worth of organic new votes on a title this size (bin 10 alone accounts for
122 of the 217) -- not a parsing artefact or a different scope, just the
title picking up new votes between the two captures.

**Decision: nuke and re-fetch, not patch.** Every previously cached
histogram (3,781 `.rds` files, covering every title across every cohort)
reflected Turkey's country filter, not global sentiment -- there is no
correction that turns a Turkey-only count into a global one after the
fact. All 3,781 cache files deleted, along with the orphaned, unused
`data/processed/histograms_raw.csv` (a stale manual export of the old
data, not written or read by any current script). Left untouched: every
`*sample_titles*.csv` in `data/processed/` -- *which* titles are in scope
doesn't change, only their histogram data needs re-fetching. The DuckDB
warehouse (`data/imdb_polarisation.duckdb`) still holds the old Turkey-only
rows until `rehydrate_db()` is run again post-refetch -- don't analyse
from it in the meantime without re-running that first.

**`02_scrape_histograms.R`'s engine, replaced.** `fetch_histogram_browser()`
is now the default (via `fetch_histogram_cached(..., engine = "browser")`),
reusing one persistent `chromote` session across the whole batch rather
than reconnecting per title. The old GraphQL function is kept, not
deleted -- renamed to `fetch_histogram_graphql_turkey_only()` and still
directly callable, both as the historical record of how this went wrong
and because a Turkey-vs-global comparison for the exact titles that
motivated this investigation is now a real, easy analysis to run, not
just a footnote. `min_delay`/`max_delay` defaults dropped from 3-6s to
1-2s: a full page load already can't go faster than a human browsing
session, so the earlier conservative pacing (reasoned through for a
cheap, instant API call with no natural latency of its own) was solving a
problem the browser-based approach doesn't have.

One classification in the new engine is explicitly flagged as less
proven than the rest: `fetch_histogram_browser()`'s "no_data" check is a
string-match heuristic (`"aggregateRatingsBreakdown":{"histogram":{}` found
literally in the page source) rather than the GraphQL engine's exact
JSON-tree path, since `__NEXT_DATA__`'s full key path was never fully
mapped out. Reasonable bet (Next.js's serialisation is machine-generated
and consistent, not hand-formatted) but genuinely untested against a real
low-vote title yet -- worth spot-checking the first several "no_data"
results by eye (saved to `data/raw/debug_graphql/browser_fetch/`) before
trusting it at the scale of the full re-fetch, the same discipline this
project applied to the GraphQL engine's own no_data shape before trusting
that one.

**Architecture question Mark asked directly: is SQLite better than
one-`.rds`-file-per-title for the operational cache, now that everything's
being rebuilt anyway?** Direct answer: no, keeping one file per attempt is
still the better call here, for the same reasons this split was built
deliberately earlier in the project (see "Operational-file-layer vs
DuckDB-warehouse" above) -- individually resumable, diffable, deletable,
inspectable without SQL, and matching the explicit two-layer design
(durable plain-file operational store, disposable queryable warehouse
rebuilt from it) that this project already committed to and documented.
Collapsing that into a single SQLite file would blur exactly the
separation that was worth building. A few thousand small files is well
within what NTFS handles comfortably; this isn't a scale where a real
database earns its complexity.

What the new, much slower engine *does* warrant, and what got added
instead: a lightweight, append-only `data/raw/fetch_progress_log.csv`
(tconst/status/detail/fetched_at, one line per attempt) purely for
glancing at progress during a run that can now genuinely take hours --
never read by anything else in the pipeline, the per-title `.rds` files
remain the actual source of truth.

## Known-brigaded list: a new "vote_disparity" tier, and a real ambiguous-match bug

Mark supplied a Reddit-compiled table (r/movies) comparing each title's
overall IMDb average against the average from IMDb's own "Top 1000
voters" -- a different, complementary kind of evidence from the verified
entries above (a documented single incident) and the contested entries
(a specific, small, sourced effect): a *statistical* gap consistent with
country/demographic-concentrated voting rather than a globally-balanced
audience, not individually fact-checked title-by-title. Added as
`confidence = "vote_disparity"` in `known_brigaded_titles.csv` --
`resolve_known_brigaded()`'s default `min_confidence = "verified"` means
these are **not** auto-excluded from `candidates` any more than the
`contested` entries are; they're there to review and fetch via
`01c_sample_curated.R`, not silently folded in.

Per Mark's explicit steer ("I'm not particularly interested in getting
drawn into intense Hindu/Muslim or Turkish conflicts, but it gives a clear
list of brigaded titles"), only added the biggest, least politically
loaded titles from that list (Anand, Vikram Vedha, Drishyam, Rang De
Basanti, Swades, Gangs of Wasseypur, Chak De! India, Hera Pheri, Andaz
Apna Apna, Munna Bhai M.B.B.S., Dil Chahta Hai, Kal Ho Naa Ho, Darr) --
deliberately left out the Turkish nationalist entries and the titles tied
to specific religious/political flashpoints (Vishwaroopam's Tamil Nadu
ban, Mersal's tax-policy row, Waar, Krym) even though some are "big" by
vote count, since the list's own framing leans into exactly those
tensions and Mark asked not to wade into it.

**Real bug found and fixed while resolving these**: `resolve_one()`'s
movie-matching (title + year) genuinely collides sometimes. Checked
directly against `title.basics`: "The Little Mermaid" (2023) matches
*two* movies -- the real Halle Bailey Disney release (tt5971474, ~180k
votes) **and** an unrelated 98-minute film sharing the identical
`primaryTitle` and `startYear` (tt27834173, 248 votes). Before this fix,
an ambiguous match excluded (or included) *all* matches with only a
warning -- silently sweeping an irrelevant 248-vote lookalike into the
curated cohort alongside the real title. Fixed in
`01_build_universe.R`: on an ambiguous movie match, join against `ratings`
and take the highest-`numVotes` match (a real brigading controversy
necessarily has real audience volume behind it), while still warning
loudly with both candidates' vote counts so it's checkable by eye, not
silently resolved. `little_mermaid_2023`'s `known_tconst` is now also
pinned directly to `tt5971474`, bypassing the ambiguity entirely, matching
the file's existing convention for known-collision-prone entries.

## Movies, shows, and episodes: a third entity kind, and the bug that surfaced it

Before running the full re-fetch under the new browser engine, Mark asked
a pointed question: TV has both shows and episodes, and sometimes it's the
SHOW that gets brigaded (She-Hulk), not any particular episode -- how is
that currently handled? Worth answering with real evidence before
committing to a multi-hour fetch, not assumed.

**What was actually found, checked directly against the bulk data**:

- `candidates` (the pool every statistical cohort draws from) has only
  ever included `titleType %in% c("movie", "tvEpisode")` -- a show's own
  aggregate tconst was never a candidate for anything, structurally.
- `resolve_known_brigaded()`'s `tvSeries` branch used the show's tconst
  only to look up its episodes via `title.episode`, then returned the
  EPISODES' tconsts -- never the show's own tconst. True even for
  correctly-matched entries (Rings of Power, The Acolyte).
- **She-Hulk specifically hit a second, compounding bug**: IMDb's own bulk
  data classifies "She-Hulk: Attorney at Law" (2022) as
  `titleType == "tvMiniSeries"`, not `"tvSeries"` --
  `grep -P "\tShe-Hulk: Attorney at Law\t" title.basics.tsv` confirms
  `tt10857160  tvMiniSeries  ...`. The reference CSV's `title_type` column
  said `tvSeries`, so the resolver's `filter(titleType == "tvSeries", ...)`
  matched **zero rows** -- this entry resolved to nothing at all, not the
  show, not one single episode, with only an easy-to-miss `warning()`.
- The real numbers, direct from `title.ratings.tsv`: the show's own tconst
  `tt10857160` carries **210,694 votes at 5.2/10** -- 8-13x the volume of
  any single episode (episode 1 "A Normal Amount of Rage": 6.5/10 on
  26,080 votes; the finale: 5.5/10 on 16,246). The documented 44.1%/44.4%
  bimodal contamination is a property of that 210,694-vote number, not of
  any episode -- exactly the number this pipeline was never fetching.

**Fix -- reframed around three parallel entity kinds, not two**, per
Mark's own framing after seeing the bug: "we should think of there being 3
types of entity to score: movies, shows, and episodes in shows. This
handles all the famous cases -- Snow White (movie), She-Hulk (show),
Ozymandias (episode)." Concretely, in `01_build_universe.R`:

- `show_title_types <- c("tvSeries", "tvMiniSeries")` and
  `classify_entity_kind()` are now the ONE shared definition of "is this a
  show" -- used by `candidates`, the known-brigaded resolver, and
  `01a_sample_core.R`'s new `show_topup` cohort, rather than each site
  independently deciding (which is exactly how the tvSeries-vs-tvMiniSeries
  mismatch happened unnoticed).
- `candidates` now includes `show_title_types` alongside movie/tvEpisode,
  tagged with `entity_kind` -- a show's own rating is now a first-class
  candidate for `representative` (01b), not excluded by construction.
- `resolve_one()`'s show branch now matches `titleType %in%
  show_title_types` (fixes the tvMiniSeries mismatch for any future entry,
  regardless of which of the two raw IMDb types a given show happens to
  use) and resolves to **the show's own tconst AND every episode**, not
  episodes only.
- `known_brigaded_titles.csv`'s `title_type` column now uses `"show"`
  (not IMDb's raw `titleType`) for she_hulk_2022/rings_of_power_2022/
  acolyte_2024 -- a curator listing a new show in future never needs to
  know in advance whether IMDb calls it tvSeries or tvMiniSeries.
- `01a_sample_core.R` gained a third draw, `show_topup` (target 100,
  same stratified-by-era strategy as `tv_topup`), alongside `core` and
  `tv_topup` -- so an as-yet-unflagged show's own rating can be drawn into
  the notable-per-era sample on its own terms too, not just via the
  curated list.

**Verified against real data (no R interpreter available, so replicated
the fixed matching logic directly against the bulk TSVs)**: with
`titleType %in% c("tvSeries", "tvMiniSeries")`, all three show entries now
match exactly one row each -- She-Hulk (tt10857160, tvMiniSeries, 9
episodes), Rings of Power (tt7631058, tvSeries, 25 episodes), The Acolyte
(tt12262202, tvSeries, 8 episodes). `she_hulk_2022` now resolves to 10
tconsts total (the show + its 9 episodes), up from 0.

## The pivot away from disentangling "divided" from "brigaded" -- and toward
## four plain-language metrics (07_polarisation_metrics.R)

After ~5,000 titles fetched through the real browser engine, Mark spent
time watching histograms come in and separately built a small manual
2-/3-component Beta-Binomial blend tool to poke at Twilight and a few
others by hand. His conclusion, stated directly rather than as a tentative
hunch: **"you can't really disentangle brigading from the other things,
so the best thing to do is boil it down to something simple and look at
it."**

This isn't a retreat from rigour -- it's the same conclusion the project's
own identifiability analysis already reached (see "Origin and the pivot
away from de-brigading" above: a Beta-Binomial's concentration parameter
has a continuous limit into a two-point spike as its degrees of freedom
shrink to zero, so an unconstrained "divided audience" component and a
"brigading" component are nested in the same family, not distinguishable
from a single cumulative snapshot histogram). It's also the same
conclusion an entirely separate deep-dive conversation reached
independently, working from Mark's own proposed 3-component model (regular
audience / divided audience / brigading audience) and a critique of it:
without per-vote timing data (which this pipeline does not have and has no
path to getting -- IMDb's histogram is a cumulative snapshot, not an event
stream), the three-component split sits on an unidentified ridge in the
likelihood, and reporting point estimates off that ridge would be telling
a more precise story than the data can actually support.

**Decision: stop trying to label titles "brigaded" vs "genuinely
divided."** Fit the simpler M2 (Beta-Binomial + extra votes at 1 and 10 --
already the bake-off's winner: 76.2% of titles by AIC, 80.4% by BIC,
against M1 and M3), and re-express its four raw parameters (`a`, `b`,
`pi1`, `pi10`) as four numbers with a plain-language reading. This is
description, not classification -- exactly the framing the project
adopted from the *Taskmaster UK* paper (PMC12422456) at the outset.

The four metrics, and why each is defined the way it is:

- **Core mean** (`1 + 9*a/(a+b)`) -- where the smooth Beta-Binomial
  consensus sits on the native 1-10 scale. The "ordinary audience opinion"
  anchor, unaffected by the extra 1s/10s term.
- **Polarised mean** (`(pi1*1 + pi10*10) / (pi1+pi10)`) -- where the EXTRA
  votes (the ones M2 attributes to something other than the smooth
  consensus) sit, as their own weighted average of 1 and 10. Deliberately
  set to `NA`, not a number, when `pi1+pi10 < 1%` of votes -- below that
  threshold the "average" is a couple of noisy percentage points, and a
  precise-looking number computed from noise is worse than no number.
- **Polarisation** (`pi1 + pi10`) -- what share of ALL votes are the extra
  1s/10s. The simplest of the four, and the one that answers "how much of
  this title's ratings pattern is the boundary spike at all."
- **Core dispersion** (`1/(a+b+1)`, the Beta-Binomial's own intraclass
  correlation, conventionally called rho in the overdispersion
  literature) -- chosen over reporting `a` and `b` directly because
  neither is individually interpretable without the other, and because
  Mark specifically asked for something that "conveys how different it is
  from an infinite-beta shape." Rho does this by construction: it is
  bounded 0-1, goes to 0 exactly as `a+b -> infinity` (a Beta-Binomial's
  own limiting case, where it collapses to a plain Binomial -- "everyone
  effectively draws from one shared underlying rating"), and goes to 1 as
  `a+b -> 0` (maximal extra-binomial spread, e.g. two-point mass at the
  extremes).
- **Polarised divergence** (`polarised_mean - core_mean`) -- not one of
  Mark's original four, but the number he asked to actually plot: the sign
  and size of the gap between where the extra voters sit and where the
  consensus sits. Near zero means the extra 1s/10s just amplify the
  existing consensus (a passionate title, not a divided one); a large gap
  in either direction means the extra votes are saying something the
  consensus isn't.

**Two views**, per Mark's explicit spec, both in `07_polarisation_metrics.R`:

1. **Core mean vs polarised mean**, y=x reference line, point size = vote
   count, colour = polarisation. Mark's prior going in: these will "often"
   be correlated, "indeed often simple" -- consistent with essentially
   every title having somewhat more 1s/10s than a pure Beta-Binomial
   predicts, not just the contentious ones. The interesting titles are the
   ones that land off the line, not the correlation itself.
2. **Core dispersion vs polarised divergence** ("the deeper dive," in
   Mark's words) -- does a tight, confident consensus (low core
   dispersion) get contradicted harder by the extra voters, or is
   divergence more a property of already-loose-consensus titles? Same
   size/colour encoding as view 1.

Neither view, nor the metrics table, attempts to say *why* a title
diverges (Marmite-like film, political flashpoint, or something else) --
per Mark's own framing, this is deliberately "a map onto which we can put
these things," not a classifier.

## MN: a Normal-core variant of M2 (corrected from an initial, broken design)

Mark's second, more exploratory ask in the same message: consider a curve
*other* than Beta-Binomial that can produce distributions **narrower**
than a Binomial, since Beta-Binomial structurally cannot (its `a+b ->
infinity` limit converges exactly to a Binomial -- that's the tightest
shape it can ever express). He also flagged, unprompted, the real risk
that mattered: if a Normal-like curve is used, the choice of quantisation
and ceiling/floor handling would have "quite a consequential impact" on
the result.

**First draft (superseded) and why it was wrong.** The initial `MN` was a
bare interval-censored ("quantised") Normal over ratings 1-10 -- a
continuous Normal(mu, sigma) cut at 9 interior boundaries (1.5, 2.5, ...,
9.5), with the two end cells (1 and 10) absorbing the entire outer tail --
with NO inflation term of its own (2 free parameters vs M2's four). The
framing at the time was that this would test a real confound: a
wide-but-unimodal latent opinion hitting a hard ceiling/floor can produce
boundary mass that looks like M2's "extra votes," with no separate
contamination process required. Mark caught the flaw in this directly:
**"a Normal with nothing to handle 1s and 10s is pointless."** He's right
-- a model that structurally cannot place mass at the boundary will lose
to M2 on essentially every title with a real spike, regardless of whether
the *middle* of the distribution is Normal-shaped or not. That confounds
two separate questions -- "does this title need an inflation term at all"
(already answered per-title by the M0->M2 LRT) and "which family fits the
smooth middle better" -- into one AIC number that couldn't actually tell
them apart. It wasn't testing the confound it claimed to test.

**Corrected design.** `MN` now carries the exact same boundary-inflation
mechanism as M2 (`softmax3()`-derived `pi1`/`pi10`, added on top of the
core, structurally identical to M2's own mixing formula) -- it is, in
effect, "M2 with the Beta-Binomial core swapped for a censored Normal
core." Same `k = 4` as M2. This makes the comparison genuinely fair and
isolates one clean question: **given an identical mechanism for the
boundary spike, is the smooth middle of the histogram better explained by
a Beta-Binomial or by a censored Normal?** Still excluded from the nested
M0/M2/M3 likelihood-ratio chain (different core family, not nested with
Beta-Binomial, no valid LRT null distribution), so AIC/BIC
(`04_compare_models.R`) remains the only valid comparison, and
`data/processed/mn_vs_m2.csv` still flags every title where MN's AIC beats
M2's.

**What the flag now means, and does not mean.** Because both models
estimate their own extra-votes term, **"MN beats M2" is no longer evidence
that a title's polarisation is fake or just a ceiling effect** -- that was
the old, now-superseded reading. It means only that the smooth core shape
fits better as a censored Normal for that title; the polarisation,
polarised mean, and core dispersion figures from
`07_polarisation_metrics.R` stand on their own regardless of which core
family wins. `05_visualise.R`'s `polarisation_summary_line()` and
`07_polarisation_metrics.R`'s messaging were both updated to reflect this
-- the earlier text (in both files) claiming an MN win meant "read
polarisation cautiously" was itself a residual of the broken first design
and has been corrected.

The original confound Mark raised -- can a wide, hard-edged latent Normal
alone produce spurious-looking boundary mass -- doesn't have a clean test
in the current harness any more, precisely because both competing models
now include an explicit inflation term. Reintroducing that specific test
would require a nested pair *within* the Normal family (inflation-free
Normal vs Normal-plus-inflation, mirroring the M0->M2 LRT) rather than a
head-to-head AIC comparison against M2 -- noted here as a possible future
addition, not built, since it wasn't asked for.

## Full-corpus bake-off (~5,043 titles): a real optimiser bug in M1, and
## a matching fix applied to MN

First full-corpus run with the corrected MN: M0 0.7%/0.8%, M1 11.7%/12.1%,
M2 54.7%/55.4%, M3 1.7%/0.5%, MN 31.2%/31.1% (AIC/BIC). Mark then looked
at the per-title fitted-vs-actual overlay and caught something the summary
table alone didn't show: **M1's fitted curve for The Shawshank Redemption
(tt0111161, 3.2M votes, >50% at rating 10) was a perfectly flat line at
0.1 across every rating** -- pure Uniform, visibly wrong for a distribution
this concentrated.

Root cause: `cub_pmf(pi, xi) = pi*feeling(xi) + (1-pi)/10` reduces to
exactly 1/10 for every cell when `pi = 0`, regardless of `xi` -- so the
flat line meant the fit had collapsed to "no signal, pure noise." This is
a well-known local-optimum trap in mixture models: near a badly-matched
starting `xi`, increasing `pi`'s weight looks like it *worsens* the fit to
a first-order optimiser (the feeling shape it would be upweighting doesn't
resemble the data yet), so `pi` collapses toward 0 instead of `xi` moving
to the correct region first. `fit_M1`'s old init (`qlogis(0.5)` for both
params, i.e. "average rating 5.5", jittered by only +-0.5 SD) never had a
realistic chance of escaping this basin for any meaningfully skewed title
-- which is most successful titles, not just extreme ones.

**Fix**: `fit_M1` now starts from a data-informed `xi` (inverting CUB's
own mean formula, `xi = (10 - mean_rating)/9`, off the histogram's
empirical mean) crossed with several `pi` starting levels, keeping the old
symmetric start only as a fallback.

**Consequence, confirmed by re-running the full corpus**: M1's win share
jumped to 19.8%/20.6% -- up ~8pp, exactly the direction a broken-fit-getting-
fixed can only move (a degenerate fit can never look better than a correct
one, so the old number was a floor, not a true estimate). More
informative than the size of the jump: **the gain came almost entirely out
of M2's share** (54.7%->47.1%, 55.4%->47.4%, a ~7.6-8.0pp drop), while
**MN's share didn't move AT ALL** (31.2%/31.1%, identical to the decimal,
both before and after). That's not a coincidence -- it's exactly what
should happen if M1's fix only corrected cases where M1 was being wrongly
denied a win it should have had against M2 specifically (titles where a
flat-uncertainty-plus-feeling shape and a Beta-Binomial-plus-inflation
shape were already close competitors), with no mechanical channel for it
to touch the unrelated M2-vs-MN comparison at all. A clean, reassuring
internal-consistency signal that the fix did what it was supposed to and
nothing else.

**Same bug pattern, checked and pre-emptively fixed in MN.** Mark's own
observation from the same overlay plot: MN tends to win (rarely
decisively) on titles with a sharper, tighter modal spike, and he
speculated Normal "could do better if it were allowed to have a mean
outside of 1-10, as it could force the up-slope to be steeper for
very high-rated titles." Worth being precise here: `mu` in `fit_MN` was
**already** fully unconstrained (an identity-transformed parameter, no
clip to 1-10) -- a Normal peaked beyond 10 is exactly what produces a
steadily accelerating upslope across ratings 1-10 (all sitting in the
rising left tail) with the excess absorbed into the rating-10 cell. The
capability was already there; the open question was whether the
optimiser, starting from a single fixed central point (`mu=5.5`) with a
narrow jitter, would ever actually find that region for a sharply-peaked,
high-vote title -- the exact same shape of pathology just found in M1.
Fixed the same way, pre-emptively rather than waiting to catch it visually
title-by-title: `fit_MN` now starts from the histogram's own empirical
mean/SD (which can already sit outside 1-10 for a near-unanimous title),
plus two starts deliberately probing further outside the range, plus the
old default kept as a fallback.

**New diagnostics added, both per Mark's direct requests:**

- `fitted_core_probs()` (`03_fit_models.R`) -- the same idea as
  `fitted_probs()`, but with any boundary-inflation term stripped out:
  just the fitted core shape (Beta-Binomial or censored Normal), scaled
  by the model's own `p_none = 1 - pi1 - pi10` -- the SAME scaling the
  core gets inside the full mixture -- NOT renormalised to sum to 1 on
  its own. First draft did renormalise to 1, which shifted the whole
  curve upward relative to the full fit and the data across every
  rating, not just the boundary cells; Mark caught this directly ("the
  visual effect should be a simple divergence at the 1 + 10 points") and
  it's fixed. `04_compare_models.R` now plots this alongside the full fit
  (dashed vs solid) for the same 20 example titles, directly answering
  Mark's ask to "give visual sight of the part of the curve not including
  the 1/10 inflation" -- and operationalising his stated preference: "the
  better model is the one with less need for extra 1s/10s, at least
  systematically speaking."
- `core_mean_from_pmf()` (`03_fit_models.R`) -- a family-agnostic "core
  mean": the weighted mean rating implied by a model's own core pmf,
  computed directly (`sum(1:10 * pmf) / sum(pmf)`), not read off a raw
  parameter. For Beta-Binomial this is numerically identical to the
  closed-form mean already used in `07_polarisation_metrics.R`, so
  nothing changes there today -- but Mark flagged the general principle
  directly: "the 'core mean' ... is not the mu from the model-fit, it's
  the observed weighted mean of the scores generated by the non-inflated
  part of the distribution," specifically because MN's `mu` is the
  UNCENSORED Normal's mean, not the mean of the discretised,
  boundary-absorbing distribution `gaussian_pmf()` actually produces --
  and now that `mu` can sit outside 1-10 (see the MN init fix above), the
  two can diverge substantially. `07_polarisation_metrics.R`'s `core_mean`
  now goes through this function rather than the Beta-Binomial-specific
  formula, so it stays correct if `core_mean` is ever computed from
  whichever model wins per title rather than always M2.
- `winner_by_tier` (`04_compare_models.R`, section 4) -- cross-tabs which
  model wins on AIC by rating tier (low/medium/high, rank-based tertiles
  of the histogram's own vote-weighted mean rating) and vote-count tier
  (few/medium/many, rank-based tertiles of `n_votes`), written to
  `winner_by_tier.csv` plus a stacked-bar plot. Deliberately uses the raw,
  model-free mean rating for tiering, not any model's own `core_mean`, so
  the tiering variable doesn't build in a dependency on whichever model
  happens to win.

Both still need a full-corpus re-run (`run_all_titles()`) before they
reflect the M1/MN fixes -- not yet done as of this note.

## Parallelising the full-corpus fit

Mark's own observation: fitting is slow across the corpus, and the M1/MN
initialisation fixes just made it slower still (4x more `optim()` calls
for those two models specifically). Every title's fit is fully independent
of every other title's, so this is a textbook embarrassingly-parallel
loop. `run_all_titles()` now uses `future`/`furrr`'s `multisession` plan
rather than `parallel::mclapply()` -- mclapply forks the process and is
Unix/Mac-only, silently falling back to serial on Windows, which is Mark's
platform (`C:\dev\...` paths). `future_pmap()` is close to a drop-in
replacement for the plain `pmap()` this used to be. One real trade-off,
not hidden: per-title progress messages may arrive batched/delayed from
background workers rather than streaming live the way a single-process
loop's did -- `progressr` would fix that properly but wasn't added, since
a quick win was what got asked for, not a bigger dependency.

**Caught in passing while wiring `04_compare_models.R` to source
`05_visualise.R` for a shared colour palette**: `03_fit_models.R`'s last
line, `fits <- run_all_titles()`, was live (not actually commented out,
despite its own "Uncomment once..." comment saying it should be). Every
script that sources `03_fit_models.R` purely for its function definitions
-- `04_compare_models.R`, `05_visualise.R`, `07_polarisation_metrics.R` --
was silently triggering a full, expensive corpus refit as a side effect of
being sourced, and `04` sourcing `05` (which sources `03` again) would
have triggered it a second time in the same run. Now genuinely commented
out; run it yourself, deliberately, when you want to (re)fit.

## M4: testing the anchoring hypothesis with one extra degree of freedom

Prompted directly by Mark's own read of the core-only overlay plot across
a random sample of 20 titles: MN sometimes gets closer to a title's true
modal spike than M2 does, but "never really 'makes it,'" because MN's
core still has to fit the whole shape, which generally does look
Beta-Binomial-like. Mark's hypothesis: the residual, unexplained spike
sits at whatever plain average IMDb actually displays -- an anchoring
effect (see the literature discussion earlier in this history: Muchnik et
al. 2013; Aceves & Chambers 2024) -- not at the fixed boundary values 1
and 10 that M2's `pi1`/`pi10` already cover.

**Design, and why it stays at exactly one extra degree of freedom.** `M4`
is M2 plus a third inflation location. The obvious naive version would
add a free location parameter for that third spike -- but that's two new
degrees of freedom (location + weight), and Mark was explicit he wanted
one. The fix: the anchor location isn't fit at all -- it's the
histogram's own observed, vote-weighted mean (exactly what IMDb would
display), computed once directly from the data and held fixed throughout
optimisation, split between its two nearest integer ratings in proportion
to distance (Mark's own example: mean 7.8 puts 0.8 weight on rating 8, 0.2
on rating 7). The ONLY new free parameter is `piA`, how much vote-weight
that fixed-location spike gets. `piA` is mapped through a scaled logistic
(`0.2 * plogis(.)`), so it can never exceed Mark's stated 20%-of-votes cap
regardless of what the optimiser finds -- carved off the total FIRST, with
the remaining `1 - piA` budget split between {no inflation, extra 1s,
extra 10s} via the exact same `softmax3()` M2 already uses.

**Genuinely nested, unlike MN.** M2 is exactly M4's `piA = 0` special
case -- so `04_compare_models.R` runs a real 1-df likelihood-ratio test,
`M2 -> M4`, directly answering Mark's own framing: "whether this is
supported by the DF overhead of another degree of freedom." This is a
cleaner test than MN ever offered (MN is a different parametric family,
AIC/BIC-only, no valid LRT).

**What M4 doesn't resolve, on principle, not oversight.** A significant
M2->M4 result would show the anchor-shaped inflation term earns its
keep statistically. It would NOT, by itself, prove anchoring is the
mechanism -- a spike at the observed mean is equally consistent with
"genuine, non-anchored consensus already sits near its own mean" (true of
any roughly unimodal distribution, anchored or not) as with an actual
anchoring process. Distinguishing those needs the kind of test discussed
earlier (vote-count/age moderation, cross-platform comparison, or a true
experiment) -- M4 tests whether there's a real, DF-justified spike at that
location, not why it's there.

**Applied the same multi-start robustness fix as M1/MN, pre-emptively.**
Mixture-weight parameters are exactly the kind of thing that collapses to
a corner (`piA -> 0` or `piA -> cap`) under a single badly-placed start,
per the lesson from M1's degenerate Shawshank fit. `fit_M4` tries three
starting values for `piA` (roughly 5%, 50%, and 95% of the 20% cap)
crossed with M2's own `a`/`b`/`z1`/`z10` start, rather than waiting to
catch a bad fit visually title-by-title as happened with M1.

**Charts**: M1 added back into `04_compare_models.R`'s overlay plots per
Mark's direct request (previously excluded after the M3 pivot, before M1's
own optimiser bug was known about); M4 added alongside it, since it's the
new candidate under test. `04` now sources `05_visualise.R` for
`model_colours`, so every plot in the project uses the same colour per
model.

**Mark's own plan for reading M4's results once they exist** (not yet
built, no fresh M4 fits to test it against): the sharpest discriminating
test isn't "does M4 win on AIC/LRT" in general, but specifically titles
where the polarised votes (`pi1`/`pi10`) point in the OPPOSITE direction
from the smooth core (e.g. core says "bad," the extra 1s/10s skew the
overall picture "good," or vice versa -- large `|polarised_divergence|`
with a sign flip relative to `core_mean`'s own position on the scale).
`M4`'s anchor location is deliberately the FULL observed mean (including
the 1s/10s), so for these conflicted titles it sits somewhere pulled away
from the core's own true centre, toward wherever the boundary votes skew
it. If that pulled-away location is where the extra spike actually needs
to sit (real, LRT-significant `piA`), that's real evidence for anchoring
specifically -- the "extra middle mass" is tracking the artificially-skewed
displayed number, not the core's own honest centre. If the spike instead
sits at the core's own natural centre regardless (or M4 doesn't win on
these titles at all), that favours "some titles just have a genuinely
tighter true consensus" over anchoring. Worth building as a follow-up
analysis (stratifying the M2->M4 LRT result by `polarised_divergence`
sign/magnitude from `07_polarisation_metrics.R`) once a fresh corpus run
with M4 exists.

## Progress display for run_all_titles()

Added `progressr` (`install.packages("progressr")`), replacing the
per-title `message()` calls entirely rather than running alongside them --
plain `message()` doesn't reliably stream live from background
`multisession` workers (flagged as a known trade-off when parallelising
was added), whereas `progressr::progressor()` is specifically built to
relay progress from inside a future back to the main session in real
time. Defaults to a plain `txtprogressbar` handler (no extra dependency
beyond progressr itself); swap for `handlers("cli")` if the `cli` package
is available and a nicer bar is wanted.

## A real crash: unstable softmax, and four layers of defence

The first full-corpus run with the parallelised, progress-tracked
`run_all_titles()` crashed ~8% of the way through 5,043 titles: `missing
value where TRUE/FALSE needed`, inside `fit_with_restarts()`'s own
`fit$value < best$value` comparison.

Root cause: `softmax3()`'s original implementation (`w <- c(1, exp(z1),
exp(z10)); w <- w / sum(w)`) is textbook-unstable. BFGS's line search is
unbounded -- nothing stops it trying `z1` or `z10` past ~710, where
`exp()` overflows to `Inf`. `Inf / Inf` in R is `NaN`, not an error, so
`optim()` returned a "successful" result with `$value = NaN` rather than
throwing -- and `tryCatch()`'s error handler never engaged, because no R
error was ever raised. One bad title took the whole parallel batch down
with it, losing every title already computed (results are only written
at the very end).

Four independent layers of fix, in `03_fit_models.R`:

1. `softmax3()` rewritten to the standard numerically-stable form
   (subtract the max logit before exponentiating -- mathematically
   identical, softmax is shift-invariant, but the largest shifted logit
   is always exactly 0 so `exp()` can never overflow). Verified in Python
   across extreme cases (z up to 900) -- always sums to exactly 1, never
   NaN.
2. `neg_loglik_multinom()` now returns `Inf` explicitly if `p` ever
   contains a non-finite value, rather than letting `pmax()`/`log()`
   silently propagate a NaN (`pmax(NaN, eps)` returns `NaN` in R, not
   `eps` -- pmax/pmin propagate NaN by default).
3. `fit_with_restarts()` now checks `is.finite(fit$value)` before
   accepting a result as `best` -- the direct fix for the actual crash.
4. `fit_all_models()` wraps each title's full model bundle in its own
   `tryCatch`, so if a title somehow still fails every restart across
   every model, it's logged and skipped (written to
   `data/processed/failed_fits.txt`) rather than aborting the other
   ~5,000 titles.

## M4 respecification: from a data-reuse artefact to a genuinely fit location

The first M4 (fixed mid-peak location, 1 df, initially 20%-then-10%-
capped weight) won ~90% of titles on both AIC and BIC once actually run
across the full corpus. Mark's own reaction, correctly sceptical rather
than pleased: "I'm surprised to see how often the 'average score'
inflation is big... I'm minded to run it again with a lower constraint on
the size... though this is starting to feel arbitrary."

**Diagnosis.** Shrinking the cap wouldn't have fixed anything -- it would
only shrink the artefact, not remove it, because the actual problem isn't
the SIZE of the allowance, it's WHERE the location came from. M2's
`pi1`/`pi10` sit at fixed, theory-motivated locations (rating 1 and 10)
that are the same for every title, independent of that title's own data
-- that's what makes an M0->M2 LRT valid. The first M4's mid-peak
location was the histogram's OWN observed mean, computed from the exact
same votes the likelihood was being fit to. A 4-parameter Beta-Binomial
core can't simultaneously match the tails, the boundary behaviour, AND
the exact central concentration of a real (never perfectly
Beta-Binomial-shaped) histogram -- so a free mass placed exactly where
the data's own centre of gravity already sits will relax that tension for
almost ANY real dataset, regardless of whether any psychological
mechanism is real. Structurally closer to fitting a regression spline
knot at the sample mean of x (which reduces residual error almost every
time, including under a true null) than to an independent hypothesis
test. The closest named result in the statistics literature is
Freedman's paradox (Freedman, 1983, "A note on screening regression
equations," *The American Statistician* 37(2), 152-155): reusing the same
data to both select a model feature and test its significance inflates
apparent significance even when the true relationship is null. Not a
perfect match to this exact setup (that paper is about variable screening
via t-statistics, not fixed mixture-component placement), but the
underlying mechanism -- data reuse -- is the same one doing the damage
here.

**Confirmed, not just theorised**: `median(piA) = 0.147`, `31%` of titles
had `piA` above 0.19 -- i.e. pressed right up against the (then) 20% cap,
before it was lowered to 10%. An unconstrained appetite for the
flexibility, not a bounded, title-specific effect.

**Respecification (Mark's own design)**: the mid-peak's location is now a
genuinely FIT parameter (`mid_peak_loc`), initialised at the observed
mean (a starting guess, not a constraint) rather than fixed there. It
correctly costs 2 degrees of freedom over M2 now (location + weight),
not 1 -- `k = 6L`. `piM` (renamed from `piA`) stays capped at 10% of
votes via the same scaled-logistic transform, "for now" -- Mark's own
words; revisiting that cap is a live, separate question, not resolved by
this respecification. `mid_peak_loc` is mapped through `1 + 9*plogis(.)`
to keep it inside the valid (1, 10) range `mid_peak_pmf()`'s
nearest-integer split needs -- a numerical-validity requirement, not a
hypothesis-driven restriction; the underlying optimiser parameter is
otherwise free ("its value can be anything," per Mark). M2 is still
exactly M4's `piM = 0` special case for any location, so M2 -> M4 remains
genuinely nested -- now a 2-df likelihood-ratio test rather than 1-df.

Two remaining, deliberately NOT resolved by this fix:

- The 10% cap on `piM` is still a modelling choice, not derived from the
  data -- Mark flagged this as still feeling somewhat arbitrary, and
  intends to treat this as an open question for the write-up rather than
  pretend it's settled.
- A significant M2->M4 result under the respecified model shows the
  mid-peak term earns its 2 degrees of freedom; it does NOT by itself
  distinguish "real anchoring" from "some titles just have a genuinely
  tighter true consensus" (any unimodal distribution's mode sits near its
  own mean regardless of mechanism). Mark's own proposed discriminating
  test -- conflicting-direction titles, where the fitted mid-peak location
  should land somewhere different from the core's own centre if
  anchoring is real -- still applies to the respecified model and is
  still unbuilt, pending a fresh corpus run.

**core_mean redefinition, and the switch from M2 to M4 as the metrics
basis.** Per Mark's explicit instruction, `07_polarisation_metrics.R`
("the logic is always just removal of the polarised scores rather than
anything else") now computes `core_mean` from the Beta-Binomial core PLUS
the mid-peak component COMBINED, with only `pi1`/`pi10` (the boundary
spikes) excluded -- the mid-peak is treated as part of the honest
consensus, not contamination, since (unlike the boundary values 1/10,
fixed at the scale's hard edges for reasons independent of any title)
there's no a priori reason to call it polarisation. This required
switching the whole metrics pipeline's basis from M2 to M4 (`05
polarisation_summary_line()` updated to match) -- M2 has no mid-peak
component to fold in, so the new core_mean logic only makes sense against
M4. `core_dispersion` deliberately still describes the Beta-Binomial
family's OWN rho, not the combined core-plus-mid-peak mixture -- a
judgement call (there's no equally clean closed form for the combined
shape's own dispersion), flagged in the code but not something Mark
explicitly specified either way.

All of this needs a fresh `run_all_titles()` before any current numbers,
CSVs, or plots reflect it -- the ~90%-win-rate run predates the
respecification entirely.

## M5: power-tempering, a 1-df alternative to M4's free location

After the respecified M4 (free `mid_peak_loc`, 2 df) came back winning
AIC on 96.4% of ~12,043 titles -- UP from the flawed fixed-location
draft's ~90%, not down -- Mark raised a sharper objection than "is this
too good to be true": even with the data-reuse problem fixed, a free
LOCATION plus a free WEIGHT is a generically powerful patch for ANY
Beta-Binomial-vs-reality misfit, for reasons that have nothing to do
with anchoring or any specific mechanism. No real rating histogram
follows a Beta-Binomial exactly, so a point mass that can sit anywhere,
weighted however much the data wants (up to the 10% cap), will tend to
improve fit almost everywhere -- that's a property of the mixture
component's generic flexibility, not evidence of a real, sparse
psychological effect. Visual support for this from the 30-title
core-only overlay: M2 and M4 mostly agree, but a few titles (Mark's own
examples -- My Mom Jayne, Senna) show a STARK disagreement, and Senna's
in particular implies zero inflation at 10, inconsistent with every other
signal seen for that kind of title -- exactly the pattern you'd expect if
a genuinely free-roaming component is sometimes solving the wrong
problem.

Mark's question: is there a way to add flexibility to M2's core that
ISN'T a location-relocation cheat -- specifically, a power/exponent or
logistic transform applied to the Beta-Binomial's own output values?

**M5, as built**: `p_gamma(k) ∝ [BB(k; a, b)]^gamma`, renormalised over
the 10 cells, with the SAME `softmax3()` boundary-inflation mechanism as
M2 layered on top exactly as before. `gamma = 1` recovers M2's core
exactly (for ANY a, b), so M2 -> M5 is a genuinely nested, valid 1-df
likelihood-ratio test -- the same status as M2 -> M4's 2-df test, just
cheaper.

**Why this isn't the same kind of cheat as M4's mid-peak**: tempering has
NO location parameter. `gamma` can only sharpen (>1) or flatten (<1) the
peak the Beta-Binomial's own `(a, b)` already produce -- it cannot move
mass anywhere else on the scale. It structurally cannot patch an off-mode
misfit the way a free-floating point mass can. That's the whole point of
building it alongside M4 rather than instead of it: if M5 closes most of
M2's gap with M4 across the corpus while still leaving My Mom Jayne and
Senna behind (the titles where M2 and M4 visibly disagreed), that's
direct evidence those specific titles have a genuine off-mode feature
distinct from "peak needs to be sharper" -- exactly the kind of
discriminating signal a purely aggregate win-rate table can't give.

**Mark's own prior going in, confirmed by a synthetic check before this
was wired into the real corpus**: `gamma < 1` (flattening) should be
close to redundant with what `(a, b)` can already do alone -- lower
`alpha + beta` already gives a more dispersed Beta-Binomial. `gamma > 1`
(sharpening beyond anything `(a, b)` alone can reach -- Beta-Binomial's
own `alpha + beta -> infinity` limit is already its tightest possible
shape, a plain Binomial) is where the real work should happen. A quick
synthetic-data check (Python, `scipy.optimize`, not the R pipeline
itself) on a simulated sharply-peaked 10-cell histogram confirmed exactly
this: the optimiser converged to `gamma ≈ 1.9` (sharpening, not
flattening), producing a 1-df LRT statistic over 1,500 -- a real,
decisive improvement over M2 for a title whose true shape genuinely needs
more peakedness than any `(a, b)` pair can supply on its own.

**A real numerical hazard, same family as the softmax3 crash**: the naive
implementation (`core <- f^gamma; core / sum(core)`) underflows to an
all-zero vector (`0/0 = NaN`) once gamma pushes every `f^gamma` entry
below double precision's smallest representable value -- reachable if
BFGS's line search drives `log(gamma)` far enough to overflow `exp()`.
Caught by stress-testing the same synthetic setup at extreme gamma values
in Python before writing the R version -- confirmed the naive form
produces exactly this NaN at gamma = Inf (and would rely entirely on
`neg_loglik_multinom()`'s downstream `!is.finite(p)` guard to avoid
crashing, rather than being clean at the source). Fixed the same way
`softmax3()` was: a new shared helper, `temper_pmf()`, works in log-space
and subtracts the max shifted log-weight before exponentiating, so the
largest entry is always exactly `exp(0) = 1` and nothing can overflow;
verified numerically stable across gamma from `1e-300` to `1e+300` in the
same Python stress test, with only literal `gamma = Inf` still able to
produce a NaN (caught downstream exactly as before, several layers deep).

**Deliberately not changed**: `07_polarisation_metrics.R`'s basis stays
on M4, not M5 -- this is a comparison/diagnostic model, not (yet) a
replacement. Whether M5 should replace, supplement, or just inform M4's
place in the write-up is still open, pending the actual corpus run and a
direct look at whether M5 closes the gap on the specific titles that
motivated building it.

**Multi-start dropped for M5, per Mark's request, once the corpus run
turned out noticeably slower than expected.** `fit_M5()` originally
copied M1/MN/M4's multi-start pattern (4 qualitatively different gamma
starting points -- 0.5, 1, 2, 4 -- each with fit_with_restarts()'s own 3
jittered restarts, 12 optim() calls/title total), on the theory that
gamma might have the same one-sided local-optimum trap M1's xi and MN's
mu turned out to have. The synthetic pre-check run before wiring M5 into
the real pipeline (see above) already showed BFGS converging to the same
gamma from all four starts on a test histogram -- i.e. no evidence of
that pathology for this parameter -- so the 4-candidate scheme was
mostly buying safety margin the data didn't seem to need. Dropped to a
single start at gamma = 1 (M2's own value), cutting M5 from 12 to 3
optim() calls/title -- same cost as M0/M2/M3 -- and per-title cost across
the whole corpus from ~54 to ~45 optim() calls. Flagged in fit_M5()'s own
doc comment as reversible: if a future run shows this single-start
version converging to a visibly worse loglik than the old 4-candidate
version would have on some subset of titles, that's the actual evidence
needed to reinstate multi-start -- not decided from a prior hunch either
way, the same standard this project has held every other init-scheme
decision to.
