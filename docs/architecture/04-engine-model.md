# Beacon — Engine Model

An **Engine** defines *how* content is created. It is the reusable strategy
behind a Brand's output. **Brands can share Engines** — a single Engine can power
many Brands in the same niche.

Tables: `engines`, `engine_versions`, `content_sources`, `engine_content_sources`.

## What an Engine defines

The vision lists an Engine as: niche, editorial style, content sources, video
length, editing style, caption style, publishing cadence, trend-selection rules.

These split into two kinds of fields:

| Kind | Examples | Where |
|---|---|---|
| **Typed, reasoned about by the pipeline** | niche, status, min/max video seconds | columns on `engines` / `engine_versions` |
| **Rich, evolving style configuration** | editorial style, editing style, caption style, cadence template, trend-selection rules | `jsonb` blocks on `engine_versions` |

Putting evolving style config in `jsonb` (beside typed columns, never instead of
them) means the Engine's expressiveness can grow for years without a migration
every time a new styling knob is added — while the columns the pipeline branches
on stay typed and indexable.

## Versioning: why Engines are immutable per version

An `engine` is a stable identity (name, slug, niche, current version pointer).
Its configuration lives in `engine_versions` — an **immutable snapshot**. Editing
an Engine creates a **new version**; it never mutates an existing one.

```
engines (identity)
   │ current_version_id ──┐
   └── engine_versions ───┴── v1, v2, v3 …  (immutable)
```

This matters for the feedback loop in the editorial workflow (step 7: analytics
improve future recommendations):

- Every `content_item` records the `engine_version_id` that generated it.
- Every `recommendation` records the `engine_version_id` it came from.
- Therefore performance data attributes cleanly to a **specific configuration**.
  "v3 of the anime Engine outperforms v2" becomes a real, answerable question.

Without versioning, tweaking an Engine would silently invalidate the meaning of
all historical performance data — a classic example of optimizing for today and
paying for it later.

## Content sources

An Engine draws source material from one or more `content_sources` (an approved
asset collection, a feed, an external API, a creator's footage bucket). Sources
are Organization-scoped and linked to Engines many-to-many via
`engine_content_sources`, so a source can feed several Engines and an Engine can
draw from several sources. Source material is always pulled from the **approved**
library — the pipeline never sources unapproved media.

## Shared across Brands

Because Engines are owned by the Organization (not a Brand) and referenced by
`brands.engine_id`, the same Engine can power many Brands:

```
Engine: "Anime Edits" (v3)
   ├── Brand: frame.god
   └── Brand: anime.core
```

Changing a Brand's Engine is a single FK update. Improving the shared Engine
(publishing a new version) improves every Brand that uses it — and the
version pointer makes the rollout explicit and reversible.

## Lifecycle

`engine_status`: `draft → active → archived`. A Brand should reference an
`active` Engine; archived Engines are retained for historical attribution but not
assigned to new Brands.
