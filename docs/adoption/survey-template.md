# Quarterly developer survey (template)

Anonymous, 5 minutes, sent to every developer on the 12 teams once a quarter, plus a monthly office hour. Report **by team and as a whole,
never by person**; a team with fewer than 4 responses is folded into "all teams". Response rate is reported next to every score.

## Pulse (the 3 questions promised in `docs/CASE.md`; score 1-5, 5 is best)

| # | Question | Maps to metric / case promise |
|---|---|---|
| P1 | "I can get a new service or a bucket, queue or database into a non-production account without asking the platform team." | Self-service share, ticket-free share, "no ticket" golden path |
| P2 | "When I do need the platform team, I get an answer the same day." | Time to first review, same-day review SLO |
| P3 | "I would recommend this platform to a new colleague." | Satisfaction (NPS-style: 5 promoter, 4 passive, 1-3 detractor) |

## Follow-ups (short answers; asked only when the pulse score is 3 or lower)

| # | Question | Maps to |
|---|---|---|
| F1 | "Which request in the last quarter took longest? Roughly how long from asking to using it?" | PR lead time vs the 5-day baseline; ticket category list for the module roadmap |
| F2 | "What did you do outside the platform (console, Slack request, own script) and why?" | Counter-metric: the bottleneck moved, or a missing module |
| F3 | "Did a deploy or an infrastructure change fail or need a rollback? How long to recover?" | Change failure rate, time to restore, drift incidents |
| F4 | "Which one thing should the platform team stop, start or fix next?" | Roadmap input |

## Scoring

- Mean and share of 4-5 per question, per team and overall; NPS = % promoters minus % detractors on P3.
- Read next to the GitHub metrics, never instead of them: a high P1 with a flat self-service share means people feel faster than they are (or
  the label and roster feeding the metric are wrong); a low P1 with a high share means the paved road is used but resented.
- Flags: a mean below 3.0, a drop of 0.5 or more since last quarter, or a response rate below 50%.

## How results feed the roadmap

1. The platform team groups F1 and F2 answers into request categories; the top 3 categories by count become the next quarter's module or
   golden-path candidates (the same list the ticket volume gives).
2. A flagged question gets one owner and one change in the next 90-day plan, or a written reason why not. Results and decisions are shared back with all teams.
3. If P2 is flagged, review the same-day platform review SLO before adding features.
4. The 90-day review compares: lead time (median and p90), self-service share, drift incidents, survey scores. It needs two quarters before any
   trend is claimed; with 12 teams one quarter is a snapshot.
