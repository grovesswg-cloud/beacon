# Beacon — Brand Model

A **Brand** is an independent publication. It is the unit Beacon is organized
around — not a social account. A Brand has its own identity, editorial style
(via its Engine), audience, analytics, and a set of connected platform accounts
that it **owns**.

Tables: `brands`, `platform_connections`, `publishing_schedules`.

## What a Brand stores

| Vision field | Where it lives |
|---|---|
| Name | `brands.name` |
| Logo | `brands.logo_asset_id` → `assets` (an uploaded asset, not a loose URL) |
| Bio | `brands.bio` |
| Platform usernames | `platform_connections.username` (one per connection) |
| Connected accounts | `platform_connections` (the brand owns these) |
| Email | `brands.contact_email` |
| Identity information | `brands.identity` (jsonb: voice/persona, colors, links) |
| Engine | `brands.engine_id` → `engines` (shared) |
| Posting schedule | `publishing_schedules` |
| Analytics | `brand_metrics_daily`, plus per-post/per-account metrics |
| Assets | `assets` (brand-scoped or org-shared) |

`brands` also carries `slug` (internal handle, unique per org), `timezone`,
`status` (`draft`/`active`/`paused`/`archived`), and the standard audit + soft
delete fields.

## The ownership invariant

> **Posts belong to Brands. Brands own accounts.** Never the reverse.

A platform account is reached only *through* a Brand:

```
Brand ──owns──> Platform Connection ──target of──> Post ──belongs to──> Brand
```

This is why `platform_connections.brand_id` is `NOT NULL`, and why
`posts.brand_id` is `NOT NULL` and denormalized alongside `content_item_id` and
`platform_connection_id`. The relationship is a first-class, queryable fact, not
an inference from joins. Reorganizing accounts under a different brand is a
deliberate operation, not an accident.

## Brand → Platform Connections (extensible by design)

A Brand does **not** have `tiktok_username` / `instagram_username` columns.
It has a collection of `platform_connections`, each pointing at a row in the
global `platforms` catalog. Adding a fifth or tenth platform is a new
`platforms` row and a new adapter in code — **never a schema migration on
`brands`.**

A connection has a lifecycle (`platform_connection_status`):

```
identity_only → pending → connected → (expired ⇄ connected) → revoked / error
```

`identity_only` matters: a Brand can declare a handle on a platform (reserve the
identity) before any OAuth account is authorized. OAuth tokens are referenced via
`token_ref` (a pointer into the secrets store), never stored in plaintext here.

## Engines are shared, not owned

`brands.engine_id` is a reference to an Engine that may be shared by many Brands
(`frame.god` and another anime-edits brand can run the same Engine). The Engine
is owned by the Organization, not the Brand. Changing a Brand's Engine is a
single FK update; the Engine's configuration is versioned so content stays
attributable to the exact version that produced it.

## Posting schedule

`publishing_schedules` holds per-Brand cadence (optionally per platform
connection) as structured `rules` (an RRULE-like representation) plus a timezone.
The schedule drives the queue; it does not itself publish.

## Analytics & assets

Analytics are relationships, not Brand columns: `brand_metrics_daily` rolls up
per-day numbers for fast dashboards, backed by `post_metrics` and
`account_metrics`. Assets live in the media library (`assets`) and may be
brand-scoped (`assets.brand_id`) or shared org-wide (`brand_id` null).

## Example (v1 vs. future) — no schema change between them

```
Organization: GROVES Media          Organization: ESPN
└── User: Spencer (owner)            └── Users: Admin, Editor, Producer
    └── Brands                           └── Brands
        ├── 24fps.only                       ├── NBA
        ├── frame.god                        ├── NFL
        └── freezeframe.nba                   └── MLB
```
