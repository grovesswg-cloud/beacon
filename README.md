# Beacon

**A Media Operating System** — one application from which a single operator runs
hundreds of niche social-media **Brands**. Beacon is not a social-media
scheduler; it is the operating system for a digital publishing company.

> **Status: foundation / design phase.** Per the build order
> (database → API → business logic → UI), this repository currently contains the
> approved-design artifacts only. No application code is written until the schema
> is reviewed and approved.

## Start here

| Document | What it covers |
|---|---|
| [docs/architecture/00-overview.md](docs/architecture/00-overview.md) | Vision, core concepts, locked decisions |
| [docs/architecture/01-system-architecture.md](docs/architecture/01-system-architecture.md) | Modular monolith, stack, modules, jobs, security |
| [docs/architecture/02-data-model.md](docs/architecture/02-data-model.md) | ERD, conventions, scaling, RLS |
| [db/schema.sql](db/schema.sql) | **The canonical PostgreSQL schema (system of record)** |
| [docs/architecture/03-brand-model.md](docs/architecture/03-brand-model.md) | The Brand entity |
| [docs/architecture/04-engine-model.md](docs/architecture/04-engine-model.md) | The Engine entity |
| [docs/architecture/05-publishing-pipeline.md](docs/architecture/05-publishing-pipeline.md) | The editorial pipeline + the engagement rule |
| [docs/architecture/decisions/ADR-0001-foundations.md](docs/architecture/decisions/ADR-0001-foundations.md) | Why the foundation is the way it is |

## The rules that define Beacon

- **Multi-tenant from day one** — `Organization → Users → Brands → Platform Accounts → Content`.
- **Brands own accounts; Posts belong to Brands** — never the reverse.
- **Engines are shared and versioned** — Brands reference Engines; performance attributes to a specific Engine version.
- **Beacon never automates social interactions** — publishing may be automated; engagement (reply/like/follow) is always operator-initiated, enforced in the schema.
- **Build for Beacon five years from now**, not just today.

## Stack (locked)

Next.js · TypeScript · Tailwind · shadcn/ui · TanStack Query · FastAPI ·
Pydantic · SQLAlchemy 2.0 · Alembic · PostgreSQL · Supabase Auth/Storage ·
Redis · Celery. Frontend on Vercel; backend on Docker/Railway.

## Validating the schema

The schema is plain PostgreSQL and loads on a stock PostgreSQL 16 instance (the
`auth.uid()` helper is provided by Supabase in production; stub it locally):

```sql
create schema if not exists auth;
create or replace function auth.uid() returns uuid language sql stable as 'select null::uuid';
\i db/schema.sql
```
