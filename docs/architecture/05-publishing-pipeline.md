# Beacon — Publishing Pipeline

The pipeline is the editorial workflow that turns trends into published content
and feeds performance back into future recommendations. It is **observable**
(every run is persisted), **resumable** (state lives in the database, not in a
worker's memory), and **gated by human approval** before anything goes live.

Tables: `pipeline_runs`, `pipeline_run_steps`, `content_items`,
`content_item_assets`, `posts`, plus `trends` / `recommendations` (inputs) and
`post_metrics` / `account_metrics` (outputs).

## Stages

```mermaid
flowchart LR
  D[Discover] --> R[Recommend] --> S[Source] --> G[Draft] --> V[Review]
  V -->|approve| Q[Schedule/Queue] --> P[Publish] --> A[Analyze]
  V -->|changes requested| G
  A -.feeds.-> R
```

| Stage | What happens | Automated? |
|---|---|---|
| **Discover** | Scan platforms for trends/sounds (`trends`, `sounds`). | ✅ background |
| **Recommend** | Score & suggest sounds/formats/topics per Brand (`recommendations`), tagged with the engine version. | ✅ background |
| **Source** | Select material from the **approved** library (`assets` via `content_item_assets`). | ✅ background |
| **Draft** | Generate the edit + metadata → `content_items` in `draft_ready`. | ✅ background |
| **Review** | Operator reviews; approve or request changes. | 🔒 **human** |
| **Schedule** | Approved content placed on the queue per `publishing_schedules`. | ✅ background |
| **Publish** | Push to each target `platform_connection` → `posts`. | ✅ background |
| **Analyze** | Collect metrics; roll up; feed `Recommend`. | ✅ background |

`pipeline_runs` records each execution (per brand, manual or scheduled);
`pipeline_run_steps` records each stage with its own status, input, output, and
error — so a run is fully auditable and a failed stage is pinpointable.

## Content lifecycle (the state machine)

`content_items.status` (`content_status` enum) is the spine of the pipeline:

```
idea → sourcing → drafting → draft_ready → in_review
   ├── in_review → changes_requested → drafting   (revision loop)
   └── in_review → approved → scheduled → publishing → published
                                                  └→ failed
(any) → archived
```

A `content_item` belongs to exactly one Brand and records the
`engine_version_id` that produced it and the `pipeline_run_id` that created it.
Its generated output is a rendered `asset` (`rendered_asset_id`) plus a draft
`caption` and `metadata` (hook, hashtags, topic, …).

## Posts: one content item, many targets

Approval produces one or more `posts` — each the publication of the content item
to **one of the brand's** platform connections:

```
content_item ──┬──> post → @brand on TikTok
               ├──> post → @brand on Instagram
               └──> post → @brand on YouTube
```

Each post carries its own `status` (`post_status`), `scheduled_at`,
`published_at`, `external_post_id`, and `permalink`, and may override the caption
per platform. `posts.brand_id` is `NOT NULL` — the post belongs to the Brand.

## The review gate is mandatory

Nothing reaches `published` without passing through `in_review → approved`. The
gate is a hard product rule, recorded structurally: `content_items` carries
`reviewed_by` / `approved_by` (+ timestamps), and the transition to `approved` is
audited in `audit_log`. Automation produces drafts; **a human approves**.

## The engagement boundary (the one inviolable rule)

> **Beacon never automates social interactions.**

Publishing and editorial work may be automated. **Engagement — replying to
comments, liking, following — is always operator-initiated.** This is enforced
in the schema, not left to discipline:

- Inbound `comments` are *fetched* (a read) so the operator has an inbox.
- `engagement_actions` is the log of **manual** actions. Its
  `initiated_by_user_id` is **`NOT NULL`** (`ON DELETE RESTRICT`), and its status
  enum has no `scheduled`/`automated` value.
- **No Celery task ever writes `engagement_actions`.** Workers run with the
  service role for publishing and analytics; engagement is created only by an
  authenticated operator request through the API. There is, by construction, no
  automated code path that produces a like, follow, or reply.

This boundary is the difference between a publishing OS and a bot farm, and the
data model is designed so it cannot be crossed by accident.

## The feedback loop

`Analyze` writes `post_metrics` / `account_metrics`, rolled up into
`brand_metrics_daily`. Because content and recommendations both carry
`engine_version_id`, performance attributes to specific Engine configurations,
which sharpens future `Recommend` output. The loop closes: better data →
better recommendations → better content.
