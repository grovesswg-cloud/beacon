-- =============================================================================
-- Beacon — Media Operating System
-- Canonical PostgreSQL Schema (system of record)
-- =============================================================================
--
-- This file is the authoritative relational design for Beacon. It is written
-- by hand and reviewed BEFORE any ORM models or migrations are generated.
-- Once approved, Alembic migrations will be authored to match this design.
--
-- Design rules (applied uniformly across the schema):
--   * Multi-tenant from day one. `organizations` is the root aggregate.
--     Every tenant-owned row carries `organization_id` (no exceptions).
--   * UUID primary keys (gen_random_uuid()).
--   * Audit fields on every mutable table: created_at, updated_at.
--   * Soft deletes (deleted_at) on durable business entities; NEVER on
--     immutable event/log/metric tables.
--   * Foreign keys are explicit and indexed. ON DELETE behavior is chosen
--     deliberately per relationship.
--   * Lookups that grow by adding rows (platforms) are tables, not enums,
--     so a new platform never requires a migration. Enums are reserved for
--     closed, code-coupled state machines.
--   * Row-Level Security enforces tenant isolation (see final section).
--
-- Conventions:
--   timestamptz everywhere (UTC). Money/metrics are bigints unless fractional.
--   "config" / platform-specific payloads live in jsonb columns alongside the
--   typed columns that the application reasons about directly.
-- =============================================================================

create extension if not exists pgcrypto;   -- gen_random_uuid()
create extension if not exists citext;      -- case-insensitive emails/handles

-- Application helper schema (functions, RLS helpers).
create schema if not exists app;

-- -----------------------------------------------------------------------------
-- Shared trigger: maintain updated_at
-- -----------------------------------------------------------------------------
create or replace function app.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- =============================================================================
-- ENUMERATED TYPES (closed state machines only)
-- =============================================================================

create type organization_role as enum (
  'owner', 'admin', 'editor', 'producer', 'analyst', 'viewer'
);

create type brand_status as enum (
  'draft', 'active', 'paused', 'archived'
);

create type platform_connection_status as enum (
  'identity_only',  -- handle/username known, not yet authorized
  'pending',        -- OAuth started, not completed
  'connected',      -- authorized, tokens valid
  'expired',        -- tokens expired, refresh required
  'revoked',        -- access revoked by user/platform
  'error'           -- last operation failed
);

create type engine_status as enum ('draft', 'active', 'archived');

create type asset_type as enum (
  'video', 'image', 'audio', 'font', 'overlay', 'document'
);

create type asset_status as enum (
  'uploaded', 'processing', 'ready', 'failed', 'quarantined'
);

-- The publishing pipeline state machine (see docs/architecture/05-publishing-pipeline.md)
create type content_status as enum (
  'idea',               -- topic/trend selected, nothing produced yet
  'sourcing',           -- gathering approved source material
  'drafting',           -- edit + metadata being generated
  'draft_ready',        -- generated, awaiting human review
  'in_review',          -- a reviewer is actively reviewing
  'changes_requested',  -- reviewer asked for revisions
  'approved',           -- approved for publishing
  'scheduled',          -- queued to a time slot
  'publishing',         -- actively being pushed to platforms
  'published',          -- live on at least one target
  'failed',             -- generation or publishing failed terminally
  'archived'
);

create type post_status as enum (
  'pending', 'scheduled', 'publishing', 'published', 'failed', 'deleted'
);

create type pipeline_run_status as enum (
  'queued', 'running', 'succeeded', 'failed', 'cancelled'
);

create type pipeline_stage as enum (
  'discover', 'recommend', 'source', 'draft', 'review', 'schedule',
  'publish', 'analyze'
);

create type trend_kind as enum (
  'sound', 'format', 'topic', 'hashtag', 'challenge'
);

create type recommendation_kind as enum (
  'sound', 'format', 'topic', 'hashtag', 'trend'
);

create type recommendation_status as enum (
  'suggested', 'accepted', 'dismissed', 'expired'
);

-- Engagement is ALWAYS manually initiated by a user. There is intentionally no
-- 'scheduled' or 'automated' state here, and engagement_actions.initiated_by_user_id
-- is NOT NULL. See the publishing-pipeline doc: Beacon never automates interactions.
create type engagement_action_type as enum (
  'comment_reply', 'like', 'unlike', 'follow', 'unfollow'
);

create type engagement_action_status as enum (
  'pending', 'performed', 'failed'
);

create type comment_status as enum (
  'unread', 'read', 'replied', 'hidden', 'ignored'
);

create type notification_status as enum ('unread', 'read', 'archived');

-- =============================================================================
-- TENANCY ROOT
-- =============================================================================

-- The root aggregate. Everything belongs (directly or transitively) to an org.
create table organizations (
  id            uuid primary key default gen_random_uuid(),
  name          text not null,
  slug          citext not null,
  billing_email citext,
  settings      jsonb not null default '{}'::jsonb,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);
create unique index uq_organizations_slug
  on organizations (slug) where deleted_at is null;
create trigger trg_organizations_updated_at
  before update on organizations
  for each row execute function app.set_updated_at();

-- Users mirror Supabase Auth identities. `id` equals the Supabase auth uid.
-- We do not hard-FK to auth.users here so this schema remains runnable outside
-- Supabase; in the deployed environment a trigger/webhook keeps them in sync.
create table users (
  id            uuid primary key,             -- == Supabase auth.users.id
  email         citext not null,
  full_name     text,
  avatar_url    text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  deleted_at    timestamptz
);
create unique index uq_users_email on users (email) where deleted_at is null;
create trigger trg_users_updated_at
  before update on users
  for each row execute function app.set_updated_at();

-- Membership is the tenant boundary: a user participates in an org with a role.
-- Modeled as a join so a single user can belong to multiple orgs (future-proof).
create table organization_members (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  user_id          uuid not null references users (id) on delete cascade,
  role             organization_role not null default 'viewer',
  invited_by       uuid references users (id) on delete set null,
  joined_at        timestamptz not null default now(),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  deleted_at       timestamptz
);
create unique index uq_org_member
  on organization_members (organization_id, user_id) where deleted_at is null;
create index ix_org_members_user on organization_members (user_id);
create index ix_org_members_org on organization_members (organization_id);
create trigger trg_org_members_updated_at
  before update on organization_members
  for each row execute function app.set_updated_at();

-- =============================================================================
-- PLATFORM CATALOG (global, not tenant-scoped)
-- =============================================================================
-- A new social platform is a new ROW, never a schema change. Platform-specific
-- behavior lives in code keyed by `code`; this table is the catalog of record.
create table platforms (
  id            uuid primary key default gen_random_uuid(),
  code          text not null unique,         -- 'tiktok','instagram','youtube','x',...
  display_name  text not null,
  is_active     boolean not null default true,
  capabilities  jsonb not null default '{}'::jsonb,  -- supports_video, max_caption_len, etc.
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create trigger trg_platforms_updated_at
  before update on platforms
  for each row execute function app.set_updated_at();

-- =============================================================================
-- ENGINES (reusable content-creation definitions; shared across a brand)
-- =============================================================================
-- An Engine defines HOW content is made. Brands reference an Engine; many brands
-- may share one Engine. Engine configuration is versioned so that generated
-- content can be attributed to the exact config that produced it, and so
-- performance data can feed back into specific engine versions.
create table engines (
  id                       uuid primary key default gen_random_uuid(),
  organization_id          uuid not null references organizations (id) on delete cascade,
  name                     text not null,
  slug                     citext not null,
  niche                    text,
  description              text,
  status                   engine_status not null default 'draft',
  current_version_id       uuid,             -- FK added after engine_versions exists
  created_by               uuid references users (id) on delete set null,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  deleted_at               timestamptz
);
create unique index uq_engines_org_slug
  on engines (organization_id, slug) where deleted_at is null;
create index ix_engines_org on engines (organization_id);
create trigger trg_engines_updated_at
  before update on engines
  for each row execute function app.set_updated_at();

-- Immutable snapshot of an Engine's configuration. Editing an Engine creates a
-- new version. The structured columns capture what the pipeline reasons about
-- directly; the jsonb blocks hold the richer, evolving style configuration.
create table engine_versions (
  id                       uuid primary key default gen_random_uuid(),
  organization_id          uuid not null references organizations (id) on delete cascade,
  engine_id                uuid not null references engines (id) on delete cascade,
  version                  integer not null,
  -- Core typed knobs
  min_video_seconds        integer,
  max_video_seconds        integer,
  -- Rich, evolving configuration
  editorial_style          jsonb not null default '{}'::jsonb,
  editing_style            jsonb not null default '{}'::jsonb,
  caption_style            jsonb not null default '{}'::jsonb,
  cadence                  jsonb not null default '{}'::jsonb,  -- posting rhythm template
  trend_selection_rules    jsonb not null default '{}'::jsonb,
  notes                    text,
  created_by               uuid references users (id) on delete set null,
  created_at               timestamptz not null default now()
  -- intentionally immutable: no updated_at / deleted_at
);
create unique index uq_engine_versions_engine_version
  on engine_versions (engine_id, version);
create index ix_engine_versions_org on engine_versions (organization_id);

alter table engines
  add constraint fk_engines_current_version
  foreign key (current_version_id) references engine_versions (id) on delete set null;

-- Content sources feed an Engine (e.g. an approved collection, an RSS/feed, a
-- creator's footage bucket). Sources are org-scoped and linked to engines M:N.
create table content_sources (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  name             text not null,
  kind             text not null,            -- 'asset_collection','feed','external_api', ...
  config           jsonb not null default '{}'::jsonb,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  deleted_at       timestamptz
);
create index ix_content_sources_org on content_sources (organization_id);
create trigger trg_content_sources_updated_at
  before update on content_sources
  for each row execute function app.set_updated_at();

create table engine_content_sources (
  engine_id         uuid not null references engines (id) on delete cascade,
  content_source_id uuid not null references content_sources (id) on delete cascade,
  organization_id   uuid not null references organizations (id) on delete cascade,
  created_at        timestamptz not null default now(),
  primary key (engine_id, content_source_id)
);
create index ix_engine_content_sources_source on engine_content_sources (content_source_id);

-- =============================================================================
-- BRANDS (the publication entity — owns platform connections & content)
-- =============================================================================
create table brands (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  engine_id        uuid references engines (id) on delete set null,
  name             text not null,
  slug             citext not null,          -- internal handle within the org
  bio              text,
  -- Identity
  logo_asset_id    uuid,                       -- FK added after assets exists
  contact_email    citext,
  identity         jsonb not null default '{}'::jsonb,  -- voice/persona, colors, links
  timezone         text not null default 'UTC',
  status           brand_status not null default 'draft',
  created_by       uuid references users (id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  deleted_at       timestamptz
);
create unique index uq_brands_org_slug
  on brands (organization_id, slug) where deleted_at is null;
create index ix_brands_org on brands (organization_id);
create index ix_brands_org_status on brands (organization_id, status) where deleted_at is null;
create index ix_brands_engine on brands (engine_id);
create trigger trg_brands_updated_at
  before update on brands
  for each row execute function app.set_updated_at();

-- A Brand's connection to a platform account. The Brand OWNS the connection
-- (Brands own accounts, not the reverse). A connection may exist as
-- 'identity_only' (handle reserved/known) before OAuth authorization.
-- OAuth secrets are referenced, not stored in plaintext here (see token_ref).
create table platform_connections (
  id                   uuid primary key default gen_random_uuid(),
  organization_id      uuid not null references organizations (id) on delete cascade,
  brand_id             uuid not null references brands (id) on delete cascade,
  platform_id          uuid not null references platforms (id) on delete restrict,
  username             text not null,        -- @handle on the platform
  external_account_id  text,                 -- platform's own id for the account
  status               platform_connection_status not null default 'identity_only',
  scopes               text[] not null default '{}',
  token_ref            text,                 -- pointer into the secrets store
  token_expires_at     timestamptz,
  connected_by         uuid references users (id) on delete set null,
  connected_at         timestamptz,
  last_synced_at       timestamptz,
  metadata             jsonb not null default '{}'::jsonb,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  deleted_at           timestamptz
);
create unique index uq_platform_conn_brand_platform_username
  on platform_connections (brand_id, platform_id, lower(username))
  where deleted_at is null;
create index ix_platform_conn_org on platform_connections (organization_id);
create index ix_platform_conn_brand on platform_connections (brand_id);
create index ix_platform_conn_status on platform_connections (organization_id, status)
  where deleted_at is null;
create trigger trg_platform_conn_updated_at
  before update on platform_connections
  for each row execute function app.set_updated_at();

-- Per-brand publishing cadence. Generates scheduled slots / informs the queue.
create table publishing_schedules (
  id                     uuid primary key default gen_random_uuid(),
  organization_id        uuid not null references organizations (id) on delete cascade,
  brand_id               uuid not null references brands (id) on delete cascade,
  platform_connection_id uuid references platform_connections (id) on delete cascade,
  name                   text,
  timezone               text not null default 'UTC',
  rules                  jsonb not null default '{}'::jsonb,  -- RRULE-like cadence
  is_active              boolean not null default true,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),
  deleted_at             timestamptz
);
create index ix_pub_schedules_brand on publishing_schedules (brand_id);
create index ix_pub_schedules_org on publishing_schedules (organization_id);
create trigger trg_pub_schedules_updated_at
  before update on publishing_schedules
  for each row execute function app.set_updated_at();

-- =============================================================================
-- ASSETS (the approved media library)
-- =============================================================================
-- Storage location is expressed abstractly (provider/bucket/key) so the storage
-- backend (Supabase Storage today; S3/R2 later) can change without touching
-- business logic. Assets carry an approval/rights state because content must be
-- sourced from APPROVED material.
create table asset_collections (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  brand_id         uuid references brands (id) on delete set null,  -- null = org-wide
  name             text not null,
  description      text,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  deleted_at       timestamptz
);
create index ix_asset_collections_org on asset_collections (organization_id);
create index ix_asset_collections_brand on asset_collections (brand_id);
create trigger trg_asset_collections_updated_at
  before update on asset_collections
  for each row execute function app.set_updated_at();

create table assets (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  brand_id         uuid references brands (id) on delete set null,  -- null = shared in org
  type             asset_type not null,
  status           asset_status not null default 'uploaded',
  -- Storage abstraction
  storage_provider text not null,            -- 'supabase','s3','r2',...
  storage_bucket   text not null,
  storage_key      text not null,
  -- Technical metadata
  mime_type        text,
  size_bytes       bigint,
  checksum_sha256  text,
  duration_ms      integer,                  -- for video/audio
  width            integer,
  height           integer,
  -- Source / rights / approval
  source           text,                     -- where it came from
  attribution      text,
  is_approved      boolean not null default false,
  approved_by      uuid references users (id) on delete set null,
  approved_at      timestamptz,
  metadata         jsonb not null default '{}'::jsonb,
  created_by       uuid references users (id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  deleted_at       timestamptz
);
create unique index uq_assets_storage
  on assets (storage_provider, storage_bucket, storage_key) where deleted_at is null;
create index ix_assets_org on assets (organization_id);
create index ix_assets_brand on assets (brand_id);
create index ix_assets_org_type_status on assets (organization_id, type, status)
  where deleted_at is null;
create trigger trg_assets_updated_at
  before update on assets
  for each row execute function app.set_updated_at();

-- Now that assets exist, wire the deferred FKs.
alter table brands
  add constraint fk_brands_logo_asset
  foreign key (logo_asset_id) references assets (id) on delete set null;

create table asset_collection_items (
  collection_id    uuid not null references asset_collections (id) on delete cascade,
  asset_id         uuid not null references assets (id) on delete cascade,
  organization_id  uuid not null references organizations (id) on delete cascade,
  position         integer,
  created_at       timestamptz not null default now(),
  primary key (collection_id, asset_id)
);
create index ix_asset_collection_items_asset on asset_collection_items (asset_id);

-- =============================================================================
-- TRENDS, SOUNDS & RECOMMENDATIONS (discovery + recommendation stages)
-- =============================================================================
-- Sounds are a platform-global catalog (a TikTok sound is the same sound for
-- everyone), so they are not tenant-scoped. Recommendations that reference a
-- sound ARE tenant-scoped.
create table sounds (
  id                 uuid primary key default gen_random_uuid(),
  platform_id        uuid not null references platforms (id) on delete restrict,
  external_sound_id  text not null,
  title              text,
  author             text,
  duration_ms        integer,
  metrics            jsonb not null default '{}'::jsonb,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create unique index uq_sounds_platform_external
  on sounds (platform_id, external_sound_id);
create trigger trg_sounds_updated_at
  before update on sounds
  for each row execute function app.set_updated_at();

-- Trends discovered for an org (per platform). Time-decay handled via expires_at.
create table trends (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  platform_id      uuid references platforms (id) on delete set null,
  kind             trend_kind not null,
  external_ref     text,
  title            text not null,
  sound_id         uuid references sounds (id) on delete set null,
  metrics          jsonb not null default '{}'::jsonb,  -- volume, velocity, ...
  discovered_at    timestamptz not null default now(),
  expires_at       timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index ix_trends_org_kind on trends (organization_id, kind);
create index ix_trends_org_discovered on trends (organization_id, discovered_at desc);
create trigger trg_trends_updated_at
  before update on trends
  for each row execute function app.set_updated_at();

-- A recommendation targets a specific brand and is attributable to the engine
-- version that produced it, so performance can later refine the engine.
create table recommendations (
  id                  uuid primary key default gen_random_uuid(),
  organization_id     uuid not null references organizations (id) on delete cascade,
  brand_id            uuid not null references brands (id) on delete cascade,
  engine_version_id   uuid references engine_versions (id) on delete set null,
  kind                recommendation_kind not null,
  status              recommendation_status not null default 'suggested',
  trend_id            uuid references trends (id) on delete set null,
  sound_id            uuid references sounds (id) on delete set null,
  score               numeric(6,4),
  rationale           text,
  payload             jsonb not null default '{}'::jsonb,
  expires_at          timestamptz,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  deleted_at          timestamptz
);
create index ix_recommendations_brand_status
  on recommendations (brand_id, status) where deleted_at is null;
create index ix_recommendations_org on recommendations (organization_id);
create trigger trg_recommendations_updated_at
  before update on recommendations
  for each row execute function app.set_updated_at();

-- =============================================================================
-- PIPELINE RUNS (observable editorial workflow executions)
-- =============================================================================
create table pipeline_runs (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  brand_id         uuid not null references brands (id) on delete cascade,
  engine_version_id uuid references engine_versions (id) on delete set null,
  status           pipeline_run_status not null default 'queued',
  triggered_by     uuid references users (id) on delete set null,  -- null = scheduled/system
  trigger_kind     text not null default 'manual',  -- 'manual','scheduled'
  input            jsonb not null default '{}'::jsonb,
  output           jsonb not null default '{}'::jsonb,
  error            text,
  started_at       timestamptz,
  finished_at      timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index ix_pipeline_runs_brand on pipeline_runs (brand_id, created_at desc);
create index ix_pipeline_runs_org_status on pipeline_runs (organization_id, status);
create trigger trg_pipeline_runs_updated_at
  before update on pipeline_runs
  for each row execute function app.set_updated_at();

create table pipeline_run_steps (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  pipeline_run_id  uuid not null references pipeline_runs (id) on delete cascade,
  stage            pipeline_stage not null,
  status           pipeline_run_status not null default 'queued',
  input            jsonb not null default '{}'::jsonb,
  output           jsonb not null default '{}'::jsonb,
  error            text,
  started_at       timestamptz,
  finished_at      timestamptz,
  created_at       timestamptz not null default now()
);
create index ix_pipeline_steps_run on pipeline_run_steps (pipeline_run_id);

-- =============================================================================
-- CONTENT & POSTS (the core publishing objects)
-- =============================================================================
-- A content_item is a produced edit + metadata. It belongs to ONE brand (and
-- thus one org). It records the engine version that generated it. Its `status`
-- is the publishing-pipeline state machine.
create table content_items (
  id                 uuid primary key default gen_random_uuid(),
  organization_id    uuid not null references organizations (id) on delete cascade,
  brand_id           uuid not null references brands (id) on delete cascade,
  engine_version_id  uuid references engine_versions (id) on delete set null,
  pipeline_run_id    uuid references pipeline_runs (id) on delete set null,
  title              text,
  status             content_status not null default 'idea',
  -- Generated draft + metadata
  rendered_asset_id  uuid references assets (id) on delete set null,  -- the output edit
  caption            text,
  metadata           jsonb not null default '{}'::jsonb,  -- hashtags, hook, topic, etc.
  -- Review
  created_by         uuid references users (id) on delete set null,   -- null = AI/system
  reviewed_by        uuid references users (id) on delete set null,
  reviewed_at        timestamptz,
  approved_by        uuid references users (id) on delete set null,
  approved_at        timestamptz,
  review_notes       text,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  deleted_at         timestamptz
);
create index ix_content_items_brand_status
  on content_items (brand_id, status) where deleted_at is null;
create index ix_content_items_org_status on content_items (organization_id, status)
  where deleted_at is null;
create index ix_content_items_pipeline_run on content_items (pipeline_run_id);
create trigger trg_content_items_updated_at
  before update on content_items
  for each row execute function app.set_updated_at();

-- Which approved source assets fed a content item.
create table content_item_assets (
  content_item_id  uuid not null references content_items (id) on delete cascade,
  asset_id         uuid not null references assets (id) on delete restrict,
  organization_id  uuid not null references organizations (id) on delete cascade,
  role             text,                     -- 'source','overlay','audio',...
  position         integer,
  created_at       timestamptz not null default now(),
  primary key (content_item_id, asset_id)
);
create index ix_content_item_assets_asset on content_item_assets (asset_id);

-- A post is the publication of a content_item to ONE of the brand's platform
-- connections. brand_id is denormalized to make the invariant first-class and
-- queries fast: a Post belongs to a Brand and targets that brand's account.
create table posts (
  id                      uuid primary key default gen_random_uuid(),
  organization_id         uuid not null references organizations (id) on delete cascade,
  brand_id                uuid not null references brands (id) on delete cascade,
  content_item_id         uuid not null references content_items (id) on delete cascade,
  platform_connection_id  uuid not null references platform_connections (id) on delete restrict,
  status                  post_status not null default 'pending',
  -- Platform-specific overrides (else inherit from content_item)
  caption_override        text,
  metadata                jsonb not null default '{}'::jsonb,
  scheduled_at            timestamptz,
  published_at            timestamptz,
  external_post_id        text,
  permalink               text,
  error                   text,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now()
);
-- One post per content_item per connection (relax later if reposts are needed).
create unique index uq_posts_content_connection
  on posts (content_item_id, platform_connection_id)
  where status <> 'deleted';
create index ix_posts_brand_status on posts (brand_id, status);
create index ix_posts_org_scheduled on posts (organization_id, scheduled_at)
  where status = 'scheduled';
create index ix_posts_connection on posts (platform_connection_id);
create trigger trg_posts_updated_at
  before update on posts
  for each row execute function app.set_updated_at();

-- =============================================================================
-- ANALYTICS (time-series snapshots + rollups)
-- =============================================================================
-- These are the highest-volume tables (400 brands x millions of posts x periodic
-- snapshots). They are append-only and intended for native range partitioning by
-- captured_at (see docs/architecture/02-data-model.md "Scaling the analytics tier").
-- No soft delete, no updated_at: snapshots are immutable facts.
create table post_metrics (
  id               uuid not null default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  post_id          uuid not null references posts (id) on delete cascade,
  captured_at      timestamptz not null default now(),
  views            bigint,
  likes            bigint,
  comments         bigint,
  shares           bigint,
  saves            bigint,
  watch_time_ms    bigint,
  reach            bigint,
  raw              jsonb not null default '{}'::jsonb,  -- platform-specific extras
  primary key (id, captured_at)
);
create index ix_post_metrics_post_time on post_metrics (post_id, captured_at desc);
create index ix_post_metrics_org_time on post_metrics (organization_id, captured_at desc);

-- Per-connection account snapshots (followers etc.).
create table account_metrics (
  id                      uuid not null default gen_random_uuid(),
  organization_id         uuid not null references organizations (id) on delete cascade,
  platform_connection_id  uuid not null references platform_connections (id) on delete cascade,
  captured_at             timestamptz not null default now(),
  followers               bigint,
  following               bigint,
  total_posts             bigint,
  raw                     jsonb not null default '{}'::jsonb,
  primary key (id, captured_at)
);
create index ix_account_metrics_conn_time
  on account_metrics (platform_connection_id, captured_at desc);

-- Pre-aggregated daily rollups per brand for fast dashboards.
create table brand_metrics_daily (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  brand_id         uuid not null references brands (id) on delete cascade,
  metric_date      date not null,
  followers        bigint,
  views            bigint,
  likes            bigint,
  comments         bigint,
  shares           bigint,
  posts_published  integer,
  raw              jsonb not null default '{}'::jsonb,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create unique index uq_brand_metrics_daily on brand_metrics_daily (brand_id, metric_date);
create index ix_brand_metrics_daily_org on brand_metrics_daily (organization_id, metric_date desc);
create trigger trg_brand_metrics_daily_updated_at
  before update on brand_metrics_daily
  for each row execute function app.set_updated_at();

-- =============================================================================
-- ENGAGEMENT (INBOUND COMMENTS + MANUAL-ONLY ACTIONS)
-- =============================================================================
-- Beacon surfaces inbound comments so the operator can engage, but it NEVER
-- automates engagement. Every engagement_action is initiated by an authenticated
-- user (initiated_by_user_id NOT NULL). No background job may write this table.
create table comments (
  id                  uuid primary key default gen_random_uuid(),
  organization_id     uuid not null references organizations (id) on delete cascade,
  brand_id            uuid not null references brands (id) on delete cascade,
  post_id             uuid references posts (id) on delete cascade,
  external_comment_id text,
  author_handle       text,
  author_external_id  text,
  body                text,
  status              comment_status not null default 'unread',
  posted_at           timestamptz,
  captured_at         timestamptz not null default now(),
  raw                 jsonb not null default '{}'::jsonb,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now()
);
create index ix_comments_brand_status on comments (brand_id, status);
create index ix_comments_post on comments (post_id);
create trigger trg_comments_updated_at
  before update on comments
  for each row execute function app.set_updated_at();

create table engagement_actions (
  id                     uuid primary key default gen_random_uuid(),
  organization_id        uuid not null references organizations (id) on delete cascade,
  brand_id               uuid not null references brands (id) on delete cascade,
  platform_connection_id uuid references platform_connections (id) on delete set null,
  type                   engagement_action_type not null,
  status                 engagement_action_status not null default 'pending',
  -- Manual-only guarantee: a human must initiate every engagement action.
  initiated_by_user_id   uuid not null references users (id) on delete restrict,
  comment_id             uuid references comments (id) on delete set null,
  target_external_id     text,               -- post/account/comment id on platform
  body                   text,               -- reply text (for comment_reply)
  external_ref           text,               -- platform's id for the performed action
  error                  text,
  performed_at           timestamptz,
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now()
);
create index ix_engagement_actions_brand on engagement_actions (brand_id, created_at desc);
create index ix_engagement_actions_org on engagement_actions (organization_id);
create trigger trg_engagement_actions_updated_at
  before update on engagement_actions
  for each row execute function app.set_updated_at();

-- =============================================================================
-- NOTIFICATIONS & AUDIT
-- =============================================================================
create table notifications (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  user_id          uuid references users (id) on delete cascade,  -- null = org-wide
  type             text not null,            -- 'draft_ready','publish_failed',...
  title            text not null,
  body             text,
  status           notification_status not null default 'unread',
  entity_type      text,
  entity_id        uuid,
  data             jsonb not null default '{}'::jsonb,
  read_at          timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index ix_notifications_user_status on notifications (user_id, status);
create index ix_notifications_org on notifications (organization_id, created_at desc);
create trigger trg_notifications_updated_at
  before update on notifications
  for each row execute function app.set_updated_at();

-- Append-only audit trail for sensitive actions (approvals, publishes,
-- connection changes, engagement). Immutable.
create table audit_log (
  id               uuid primary key default gen_random_uuid(),
  organization_id  uuid not null references organizations (id) on delete cascade,
  actor_user_id    uuid references users (id) on delete set null,  -- null = system
  action           text not null,            -- 'content.approved','post.published',...
  entity_type      text not null,
  entity_id        uuid,
  before           jsonb,
  after            jsonb,
  context          jsonb not null default '{}'::jsonb,  -- ip, request id, etc.
  created_at       timestamptz not null default now()
);
create index ix_audit_log_org_time on audit_log (organization_id, created_at desc);
create index ix_audit_log_entity on audit_log (entity_type, entity_id);

-- =============================================================================
-- ROW-LEVEL SECURITY (tenant isolation)
-- =============================================================================
-- Tenant isolation is enforced in the database, not just the application. The
-- helper below resolves whether the current authenticated user (auth.uid() in
-- Supabase) is a member of a given organization. Every tenant-scoped table
-- enables RLS and applies the same membership policy. Service-role connections
-- (background workers) bypass RLS by design.
--
-- The DO block applies the standard policy uniformly so isolation can never be
-- forgotten on a table. New tenant tables are added to the array below.

create or replace function app.is_org_member(org uuid)
returns boolean
language sql
stable
as $$
  select exists (
    select 1 from organization_members m
    where m.organization_id = org
      and m.user_id = auth.uid()
      and m.deleted_at is null
  );
$$;

do $$
declare
  t text;
  tenant_tables text[] := array[
    'organizations','organization_members','engines','engine_versions',
    'content_sources','engine_content_sources','brands','platform_connections',
    'publishing_schedules','asset_collections','assets','asset_collection_items',
    'trends','recommendations','pipeline_runs','pipeline_run_steps',
    'content_items','content_item_assets','posts','post_metrics','account_metrics',
    'brand_metrics_daily','comments','engagement_actions','notifications','audit_log'
  ];
begin
  foreach t in array tenant_tables loop
    execute format('alter table %I enable row level security;', t);
    -- organizations keys on id; every other tenant table keys on organization_id.
    if t = 'organizations' then
      execute format($p$
        create policy tenant_isolation on %I
        using (app.is_org_member(id))
        with check (app.is_org_member(id));
      $p$, t);
    else
      execute format($p$
        create policy tenant_isolation on %I
        using (app.is_org_member(organization_id))
        with check (app.is_org_member(organization_id));
      $p$, t);
    end if;
  end loop;
end;
$$;

-- =============================================================================
-- End of schema.
-- =============================================================================
