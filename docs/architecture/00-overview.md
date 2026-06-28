# Beacon — Vision & Foundations

## What Beacon is

Beacon is a **Media Operating System**. Its purpose is to let one person operate
hundreds of niche social-media **Brands** from a single application. The
long-term goal is ~400 Brands run by a single operator as one publishing
organization.

Beacon is **not** a social-media scheduler. It is the operating system for a
digital publishing company.

## Core concepts

- **Organization (tenant)** — the root of everything. v1 = GROVES Media. The
  architecture supports many organizations (an agency, a sports network, etc.)
  with no schema changes.
- **Brand** — an independent publication with its own identity, editorial style,
  audience, analytics, and connected platform accounts. Examples: `24fps.only`,
  `frame.god`, `freezeframe.nba`, `villainseason`.
- **Engine** — a reusable definition of *how* content is created (niche,
  editorial style, sources, video length, editing style, caption style, cadence,
  trend-selection rules). **Brands can share Engines.**
- **Content Item** — a produced edit + metadata belonging to one Brand.
- **Post** — the publication of a Content Item to one of the Brand's platform
  connections. **Posts belong to Brands; Brands own accounts.**

## Editorial workflow

1. Discover relevant trends.
2. Recommend sounds, formats, and topics per Brand.
3. Select source material from an **approved** media library.
4. Generate a draft edit + metadata.
5. Review and approve.
6. Queue and publish via supported platform integrations.
7. Collect analytics and feed performance back into future recommendations.

## The one hard product rule

**Beacon never automates social interactions.** Posting and editorial workflows
may be automated where supported, but **engagement actions — replying to
comments, liking, following — are always initiated by the operator.** This is
enforced structurally in the data model, not just by convention.

## Foundational decisions (locked)

| Decision | Choice |
|---|---|
| Tenancy | **Multi-tenant from day one.** `Organization → Users → Brands → Platform Accounts → Content`. Build as if Beacon will be sold. |
| Architecture | **Modular monolith** (not microservices). |
| Stack | Next.js/TS/Tailwind/shadcn/TanStack · FastAPI/Pydantic/SQLAlchemy 2.0/Alembic · PostgreSQL · Supabase Auth/Storage · Redis/Celery. |
| Build order | **Database → API → business logic → UI.** Schema is approved before any ORM models or UI. |

See [ADR-0001](decisions/ADR-0001-foundations.md) for the reasoning.

## Reading order

1. [00 — Overview](00-overview.md) (this file)
2. [01 — System Architecture](01-system-architecture.md)
3. [02 — Data Model](02-data-model.md) + [`db/schema.sql`](../../db/schema.sql)
4. [03 — Brand Model](03-brand-model.md)
5. [04 — Engine Model](04-engine-model.md)
6. [05 — Publishing Pipeline](05-publishing-pipeline.md)
