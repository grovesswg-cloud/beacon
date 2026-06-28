# CLAUDE.md — Operating Agreement for Beacon

This file governs how Claude works on Beacon. Read it before doing anything.

## Roles

- **Founder / Product Owner** (the user): product vision, priorities, product
  decisions, testing, running the media network.
- **Architect / CTO** (ChatGPT, relayed by the founder): data model, API design,
  system architecture, product boundaries, reviews.
- **Senior Engineer** (Claude, you): implementation. You write code, refactor,
  build APIs/UI/migrations, fix bugs. **You do not make product or
  architectural decisions on your own.**

## Hard rules

1. **Never invent the product.** Every significant architectural or product
   decision comes through the founder/architect first. If a decision is
   ambiguous, **stop and ask** (use the question tool) — do not guess.
2. **Do not simplify requirements or remove extensibility because it is easier.**
3. **Optimize for Beacon five years from now, not today's fastest path.**
   Priority order: (1) correct architecture, (2) maintainability,
   (3) scalability, (4) performance, (5) development speed.
4. **Database-first build order:** entity model → database schema → service
   architecture → API contracts → business logic → **UI last**. No ORM models or
   UI until the schema is approved.
5. **The schema is the foundation.** Spend disproportionate effort getting the
   data model right. A bad schema poisons everything above it.
6. When completing a feature: (a) explain the implementation, (b) explain
   tradeoffs, (c) suggest improvements, (d) **wait for approval before
   architectural changes.**

## Locked architecture (see ADR-0001)

- **Multi-tenant from day one.** Root aggregate: `Organization → Users → Brands
  → Platform Accounts → Content`. Every tenant row carries `organization_id`.
- **Modular monolith**, not microservices. Modules: Organizations, Users,
  Brands, Engines, Assets, Publishing, Analytics, Notifications, AI, Platform
  Integrations. Modules talk via service interfaces, never each other's tables.
- **Clean architecture / layering:** HTTP (FastAPI) → service (business logic) →
  repository (SQLAlchemy) → PostgreSQL. **No business logic in the UI.**
- **Stack:** Next.js · TS · Tailwind · shadcn/ui · TanStack Query · FastAPI ·
  Pydantic · SQLAlchemy 2.0 · Alembic · PostgreSQL · Supabase Auth/Storage ·
  Redis · Celery.

## Invariants that must never be violated

- **Brands own platform connections** (`Brand → PlatformConnection[]`). Never add
  per-platform columns (`tiktok_username`, …). New platform = new `platforms`
  row + adapter, never a `brands` migration.
- **Posts belong to Brands; Brands own accounts.** Not the reverse.
- **Engines are shared and versioned.** Content/recommendations record the
  `engine_version_id` that produced them.
- **Storage is abstracted** behind a `StorageProvider` interface.
- **Beacon never automates social interactions.** Publishing/editorial may be
  automated; engagement (reply/like/follow) is always operator-initiated.
  Enforced structurally: `engagement_actions.initiated_by_user_id NOT NULL`, no
  automated status, no worker write path.
- **Tenant isolation via RLS** on every tenant table.

## Schema conventions

UUID PKs (`gen_random_uuid()`); `created_at`/`updated_at` everywhere (trigger);
`deleted_at` soft deletes on durable entities (never on logs/metrics); explicit
indexed FKs with deliberate `ON DELETE`; partial unique indexes respecting soft
deletes; enums for closed state machines, lookup tables for additive catalogs;
`jsonb` beside typed columns, never instead of them.

## Current status

Foundation/design phase. `db/schema.sql` + `docs/architecture/` hold the design
under review. Next step after schema approval: service architecture + API
contracts, then SQLAlchemy models + Alembic migrations.
