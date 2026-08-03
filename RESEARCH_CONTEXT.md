# RESEARCH_CONTEXT.md

External research, prior art, and online commentary relevant to this
project's modelling choices -- kept separate from `DECISIONS.md` (which
records what WE decided and why) so this file can just be a running
bibliography: what's out there, what it says, and how it bears on the
polarisation-modelling work. Add to it as new material turns up.

---

## 1. Statistical methodology this project's modelling choices draw on

**Freedman, D. A. (1983). "A note on screening regression equations."
*The American Statistician*, 37(2), 152-155.**
The general result behind what we've been calling "Freedman's paradox"
in `DECISIONS.md`: using the same data to both select a model feature
(e.g. a knot/breakpoint location) and then test its significance
inflates apparent significance even under a true null. Directly
diagnosed the first draft of M4 (mid-peak location fixed at the
histogram's own observed mean, costing 0 extra df) as exactly this
failure mode -- fixed by respecifying the location as a genuinely FIT
parameter (2 df instead of 1).

**Friel, N. & Pettitt, A. N. (2008). "Marginal likelihood estimation via
power posteriors." *Journal of the Royal Statistical Society: Series B*,
70(3), 589-607.**
Not used here for its original purpose (marginal-likelihood estimation),
but the core mathematical device -- raising a distribution to a power
`gamma` and renormalising, i.e. "tempering" -- is exactly what M5's
`temper_pmf()` does to the Beta-Binomial core. Worth flagging honestly:
this project's *application* of tempering (sharpening a bounded 10-cell
rating pmf to capture a peak sharper than any Beta-Binomial `(a,b)` can
produce) is our own extension, not something this or any other paper
validates directly for this problem. The "power posterior"/"tempered
likelihood" family is standard in Bayesian computation and simulated
annealing (the same operation is the discrete analogue of a Gibbs/
Boltzmann inverse-temperature parameter) -- the citation is for the
device, not for this specific use of it.

**Piccolo, D. (2003). "On the moments of a mixture of uniform and shifted
binomial random variables." *Quaderni di Statistica*, 5, 85-104.**
Origin of the CUB (Combination of Uniform and Binomial) model used as
M1 -- feeling (shifted-Binomial) + uncertainty (Uniform) mixture,
included as the standard off-the-shelf comparator from the ordinal-
rating literature, not because we expected it to win.

---

## 2. Anchoring / social-influence bias in online ratings

The empirical motivation for M4's mid-peak hypothesis -- that some
raters anchor toward the ALREADY-DISPLAYED average rather than voting
"blind" -- rests on a real, published phenomenon, but neither paper
below tests IMDb specifically, and neither can be tested directly here
either (no per-vote timestamp / no-prior-visibility data in IMDb's
public histograms). Treat as "plausible mechanism, unconfirmed for this
dataset" -- which is exactly the caveat already logged in `DECISIONS.md`
for M4/M5.

**Muchnik, L., Aral, S., & Taylor, S. J. (2013). "Social influence bias:
A randomized experiment." *Science*, 341(6146), 647-651.**
Large-scale RCT on a social news aggregator: randomly up-voting a
comment on arrival created a measurable, persistent positive-herding
effect on its subsequent rating relative to control -- people really do
adjust their own vote toward a visible prior signal, at least in one
direction (positive). No symmetric negative-herding effect was found in
that experiment, which is itself a relevant asymmetry to keep in mind if
this project ever tries to characterise DIRECTION of anchoring, not just
its existence.

**Aceves, R. & Chambers, C. (2024). "Rating scale consistency and
anchoring effects." *Computers in Human Behavior*.**
Combines field data with a controlled experiment on rating-scale
anchoring specifically. Relevant to the general plausibility of the
mid-peak hypothesis; doesn't establish a specific, IMDb-shaped
prediction we could hold M4/M5 to.

---

## 3. IMDb vote-integrity, vote-stuffing, and the official rating algorithm

**Follows, S. (2026). "How one-star and ten-star votes break IMDb's user
score." *stephenfollows.com*, 26 Feb 2026.**
<https://stephenfollows.com/p/how-one-star-and-ten-star-votes-break-imdb>

The single most directly relevant piece of external context found so
far -- an 85-million-vote, 73,000-movie deep dive into exactly the
phenomenon this project models (though from a "how much is this
skewing scores" angle rather than a distributional-shape one). Key
findings, worth treating as a soft external benchmark against this
project's own numbers where they overlap:

- **Scale of the effect**: classifying each film's 1-star and 10-star
  vote shares as anomalous (z >= 2) against peers with a similar average
  score in the same country, over 10% of films show "extreme edge
  pressure" -- split into push-down (unusually heavy 1-star only),
  push-up (unusually heavy 10-star only), and "collision" (both at
  once). This is a genuinely different operationalisation from this
  project's `polarisation` metric (`pi1 + pi10` from the fitted mixture),
  but it's a useful sanity-check order of magnitude: if this project's
  own `polarisation > floor` count comes out wildly different from
  "~10% of titles," that gap is worth understanding, not ignoring.
- **Trend**: 10-star voting has risen sharply since the early 2010s;
  1-star rose slightly then receded to its long-run average. Two single
  titles -- The Shawshank Redemption (1994, 54.9% of its 3.2M votes are
  10-star) and The Dark Knight (2008, 45.6% of its 3.1M votes are
  10-star) -- are large enough to visibly distort their entire release
  year's aggregate statistics on their own. Relevant caution for any
  future year-level aggregation this project does (not directly relevant
  to the current per-title fitting, which treats every title
  independently).
- **Geography**: India, Bangladesh, and Turkey show the highest rates of
  1-/10-star extremes; Spain, Sweden, and the US the lowest (among
  countries with enough vote volume to measure).
- **Genre**: war films show the most abnormal voting of any genre --
  plausible mechanism offered is that war films are disproportionately
  about national identity/politics, which invites the same kind of
  edge-vote pressure political/identity-driven titles show elsewhere in
  this project's own sample.
- **Demographics** (pre-2015 IMDb data only -- IMDb no longer publishes
  voter age/gender): younger voters over-index on 10-star relative to a
  matched baseline; older voters (45+) over-index on 1-star. IMDb has
  since stopped publishing this breakdown entirely, so this can't be
  refreshed or checked against the current corpus.
- **IMDb's actual rating is NOT the arithmetic mean.** It's a
  proprietary weighted algorithm; in roughly 4 out of 5 films, the
  official displayed score is LOWER than the simple mean of all votes
  cast -- consistent with a near-universal mild positive skew from
  cast/crew/fan 10-star voting that IMDb's own weighting already
  partially discounts. Follows' own (unconfirmed) guess at the
  algorithm's likely inputs: the raw mean, total vote count, distribution
  shape/extreme-bucket signals, 1-star/10-star interaction terms, and
  possibly account-level trust-weighting (age, history, coordinated-burst
  detection). Directly relevant to this project's own framing: IMDb is
  ALREADY doing its own (undisclosed) version of "discount the extremes,"
  which is one more reason this project's per-title models should be read
  as characterising the RAW vote histogram, not as second-guessing or
  replicating whatever correction IMDb itself already applies.
- **Platform comparison**: a same-title check against Letterboxd found
  IMDb carries roughly twice the rate of extreme (1-/10-star) votes,
  while the two platforms' scores still correlate at ~0.80 for titles
  with 1,000+ votes on both -- suggestive that audience composition and
  platform culture, not just the films themselves, drive a meaningful
  share of edge-vote behaviour.
- **A real, documented "collision"/push-down case**: Queen Cleopatra
  (2023 Netflix miniseries, dir. Tina Gharavi) -- 93.7% of its ~88,000
  votes are 1-star, tied by the director to a coordinated, publicly
  documented campaign responding to the show's casting. IMDb's own
  reply to the director (quoted in the article) maintained the
  histogram was a faithful reflection of the votes actually cast, net of
  their bot/anti-manipulation safeguards. This is a genuinely useful
  real-world instance of the exact identifiability limit this project's
  own `DECISIONS.md` already flags: from the marginal vote counts alone,
  there is no statistical way to distinguish "a coordinated campaign"
  from "a genuinely, extremely divided audience" -- both produce the
  same kind of boundary-heavy histogram, and this project's models
  describe the SHAPE, not the cause.

One line worth keeping as the article's own summary of its argument:
"The IMDb user score is not wrong - we're just using it wrong."
(Follows, 2026)

**Tassi, P. (2026). "A Knight of the Seven Kingdoms and Breaking Bad's
IMDb Score War Is Escalating." *Forbes*, 21 Feb 2026.**
<https://www.forbes.com/sites/paultassi/2026/02/21/a-knight-of-the-seven-kingdoms-and-breaking-bads-imdb-score-war-is-escalating/>
Linked from the Follows piece above, not independently found -- but
worth keeping as its own entry since it's a live, concrete, real-time
instance of exactly the phenomenon this whole project models rather than
a retrospective analysis: fans of a new episode pushing it toward an
existing high-water-mark episode with coordinated 10-star votes, and
fans of the incumbent countering with 1-star votes to defend it. A
useful, dated example to point to if the write-up wants a fresh,
concrete illustration of "collision voting" in progress rather than only
historical/aggregate cases like Shawshank or Queen Cleopatra above.

---

## 4. How this connects back to this project's own open questions

- The identifiability limit above (can't separate brigading from genuine
  division from marginal counts) is already this project's own settled
  position, independently arrived at -- see `DECISIONS.md`'s notes on
  why `07_polarisation_metrics.R` deliberately doesn't try to label any
  title "brigaded" vs "genuinely divided." Good to know an independent,
  much larger-scale analysis landed on the same limitation from a
  completely different angle.
- Follows' ~10%-of-films "extreme edge pressure" figure is a plausible
  external anchor point to compare against this project's own
  `polarisation` distribution once a full corpus run with M4/M5 is in
  hand -- worth a direct comparison in the write-up, with the caveat
  that the two are measuring related but not identical things (anomaly
  vs. peers, vs. a fitted mixture weight).
- Nothing here resolves the still-open anchoring-vs-generic-flexibility
  question from the M4/M5 discussion -- that remains a modelling-choice
  question this project's own diagnostics (LRTs, the My Mom
  Jayne/Senna-style discriminating cases) have to answer, not something
  external literature settles for us.
