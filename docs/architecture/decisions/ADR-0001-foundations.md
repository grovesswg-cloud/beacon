# ADR-0001 — Foundational Architecture Decisions

- **Status:** Accepted
- **Date:** 2026-06-28
- **Deciders:** Founder (product owner), Architect (system architect)
- **Implementer:** Claude (senior engineer)

## Context

Beacon is being built as a long-term platform — the operating system for a
digital publishing company expected to run ~400 Brands for a single operator,
and to evolve over years. Before any UI is written, the foundation must be set:
schema, architecture, and the core models. Getting these wrong is expensive to
unwind once real data exists.

## Decisions

### 1. Multi-tenant from day one

The root aggregate is **Organization (tenant)**:
`Organization → Users → Brands → Platform Accounts → Content`. Every tenant-owned
entity carries `organization_id`. v1 ships one org (GROVES Media) and one user,
but the model supports many orgs (own network, agency, sports network, teams,
role-based permissions) with **no schema changes**.

*Rejected:* a single-user (`User → Brands`) model. Painful to retrofit; cheap to
get right now.

### 2. Modular monolith (not microservices)

One deployable backend with strict internal module boundaries
(Organizations, Users, Brands, Engines, Assets, Publishing, Analytics,
Notifications, AI, Platform Integrations). Modules talk through service
interfaces, never each other's tables, so any module can later be extracted into
a service. Microservice boundaries without microservice operations cost.

### 3. Stack

Next.js/TS/Tailwind/shadcn/TanStack (frontend) · FastAPI/Pydantic/SQLAlchemy
2.0/Alembic (backend) · PostgreSQL · Supabase Auth + Storage · Redis + Celery.
Frontend on Vercel; backend on Docker → Railway, portable elsewhere.

### 4. Database-first build order

**Database → API → business logic → UI.** No ORM models, migrations, or UI until
the schema is approved. Disproportionate effort goes into the data model.

### 5. Extensibility principles baked into the schema

- **Brands own `platform_connections[]`**, never per-platform columns. New
  platform = new `platforms` row + adapter, not a migration.
- **Posts belong to Brands; Brands own accounts** — enforced via `NOT NULL`,
  denormalized `brand_id`.
- **Engines are versioned** so performance attributes to a specific config.
- **Storage is abstracted** (`provider/bucket/key`) so Supabase → S3/R2 needs no
  business-logic change.
- **Engagement is manual-only** — enforced structurally
  (`engagement_actions.initiated_by_user_id NOT NULL`, no automated state, no
  worker write path).
- **Tenant isolation via Row-Level Security** on every tenant table.

## Consequences

- Slightly more upfront modeling effort (tenancy columns, RLS, versioning) in
  exchange for avoiding expensive migrations later.
- The dashboard remains cheap to change because business logic lives in the
  service layer, not the UI.
- Analytics tables are designed for partitioning from the start (high volume).

## Guardrail

Significant architectural decisions come through the founder/architect first.
The implementer does not invent product, simplify requirements, or remove
extensibility for convenience. Open questions are surfaced (see the end of
[02-data-model](../02-data-model.md)) rather than silently resolved.
