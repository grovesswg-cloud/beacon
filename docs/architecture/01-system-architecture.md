# Beacon — System Architecture

## What Beacon is

Beacon is a **Media Operating System**: one application from which a single
operator runs hundreds of niche social-media **Brands**. It is *not* a social
scheduler. It is the operating system for a digital publishing company.

The product is organized around **Brands** (independent publications), each
powered by an **Engine** (a reusable definition of *how* content is made).
Brands own their platform accounts; content flows through an editorial pipeline
from trend discovery to publishing and back into analytics.

## Architectural style: modular monolith

Beacon is a **modular monolith** — one deployable backend, internally divided
into clear modules with explicit boundaries. **Not** microservices. Modules
communicate through well-defined service interfaces, not by reaching into each
other's tables, so any module can later be extracted into its own service
without a rewrite. This buys microservice-grade boundaries without
microservice-grade operational cost — the right tradeoff for a solo operator who
still expects the platform to last years.

### Modules

| Module | Responsibility |
|---|---|
| **Organizations** | Tenants, settings, the root aggregate. |
| **Users** | Identities (Supabase Auth), org membership, roles & permissions. |
| **Brands** | Publications, identity, platform connections, schedules. |
| **Engines** | Reusable content-creation definitions, versioning, content sources. |
| **Assets** | The approved media library + storage abstraction. |
| **Publishing** | Content items, posts, the editorial pipeline, the queue. |
| **Analytics** | Metric collection, time-series storage, rollups. |
| **Notifications** | Operator notifications across the system. |
| **AI** | Trend discovery, recommendations, draft + metadata generation. |
| **Platform Integrations** | Per-platform adapters (publish, fetch metrics, fetch comments, perform manual engagement). |

Each backend module owns: its tables, its service layer (business logic), its
Pydantic schemas, and its API router. Cross-module access goes through the other
module's **service interface**, never its tables directly.

## Layering (Clean Architecture)

```
HTTP (FastAPI routers)        ← thin: validation, auth, serialization
        │
Service layer (business logic) ← all domain rules live here
        │
Repository / data access       ← SQLAlchemy 2.0; the only layer touching tables
        │
PostgreSQL                     ← system of record
```

Business logic is independent of FastAPI and of SQLAlchemy specifics. The UI
(Next.js) holds **no** business logic — it calls the API. This separation is a
hard rule: the dashboard can be redesigned in a week; the rules must not be
trapped inside it.

## Technology stack

| Concern | Choice |
|---|---|
| Frontend | Next.js (App Router), TypeScript, React, Tailwind CSS, shadcn/ui, TanStack Query |
| Backend | FastAPI, Pydantic, SQLAlchemy 2.0, Alembic |
| Database | PostgreSQL |
| Auth | Supabase Auth (JWT; `auth.uid()` drives RLS) |
| Storage | Supabase Storage initially, **behind a `StorageProvider` abstraction** |
| Jobs/Queue | Redis + Celery |
| Frontend deploy | Vercel |
| Backend deploy | Docker → Railway initially; portable to Fly.io / Render / VPS / K8s |

## System context

```mermaid
flowchart TB
  Operator["Operator (browser)"] -->|HTTPS| Web["Next.js on Vercel"]
  Web -->|REST + JWT| API["FastAPI (modular monolith) on Railway"]
  API --> DB[("PostgreSQL")]
  API --> Redis[("Redis")]
  Redis --> Workers["Celery workers + beat"]
  Workers --> DB
  API --> Storage["Storage (Supabase → S3/R2)"]
  Workers --> Storage
  Web -->|auth| Supabase["Supabase Auth"]
  API -->|verify JWT| Supabase
  Workers -->|publish / fetch metrics / fetch comments| Platforms["Platform APIs (TikTok, IG, YouTube, …)"]
  API -->|manual engagement, user-initiated| Platforms
```

## Background work (Redis + Celery)

Workers handle everything asynchronous and long-running:

- **Content generation** — drafting edits + metadata (AI module).
- **Publishing** — pushing approved posts to platforms at their scheduled time.
- **Analytics collection** — periodic metric snapshots, rollups.
- **Trend scanning** — discovering trends/sounds per platform.
- **Notifications** — fan-out of operator notifications.

`pipeline_runs` / `pipeline_run_steps` persist the editorial workflow so runs are
observable and content is attributable to the run (and engine version) that
produced it. Workers connect with the service role and **bypass RLS** — they
operate across the tenant they are processing on behalf of, with the
`organization_id` supplied explicitly by the job payload.

> **Engagement is never a background job.** No Celery task creates
> `engagement_actions`. Likes, follows, and comment replies are performed only in
> response to an authenticated operator request. See
> [05-publishing-pipeline](05-publishing-pipeline.md).

## Storage abstraction

Assets store `(storage_provider, storage_bucket, storage_key)` rather than a
hard-coded Supabase URL. The Assets module exposes a `StorageProvider` interface
(`put`, `get`, `signed_url`, `delete`). Supabase Storage is the first
implementation; S3 / Cloudflare R2 can be added as additional implementations
with **no change to business logic**. This mirrors the platform-connection
principle: depend on capabilities, not on a specific vendor.

## Multi-tenancy & security

- **Authentication**: Supabase Auth issues JWTs; the API verifies them and
  resolves `auth.uid()`.
- **Authorization**: org membership + `organization_role` (owner / admin /
  editor / producer / analyst / viewer). Enforced in the service layer.
- **Isolation**: PostgreSQL Row-Level Security on every tenant table
  (`tenant_isolation` policy via `app.is_org_member`). Defense in depth: even an
  application bug cannot leak across tenants on user-scoped connections.
- **Secrets**: OAuth tokens are referenced (`platform_connections.token_ref`),
  not stored in plaintext in business tables.
- **Audit**: `audit_log` records sensitive actions (approvals, publishes,
  connection changes, engagement).

## Build sequence (and where we are)

Per the development philosophy: **database → API → business logic → UI.**

1. ✅ **Entity model + database schema** — this PR (`db/schema.sql` + these docs).
2. ⬜ Service architecture + API contracts — next, after schema approval.
3. ⬜ SQLAlchemy 2.0 models + Alembic migrations matching the approved schema.
4. ⬜ Business logic per module.
5. ⬜ UI (Next.js dashboard) — last.

No ORM models, migrations, or UI are written until the schema is approved.
