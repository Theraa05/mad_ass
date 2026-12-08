begin;

create schema if not exists app_private;

revoke all on schema app_private
from public, anon, authenticated;

grant usage on schema app_private to authenticated;

create or replace function app_private.current_app_role()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select u.role
  from public.app_users u
  where u.id = (select auth.uid());
$$;

revoke all on function app_private.current_app_role()
from public, anon, authenticated;

grant execute on function app_private.current_app_role()
to authenticated;

create sequence if not exists public.report_number_seq;

revoke all on sequence public.report_number_seq
from public, anon, authenticated;

create table if not exists public.reports (
  id text primary key,

  reporter_id uuid not null
    references public.app_users(id),

  client_request_id uuid not null,

  category text not null,
  equipment_id text not null default '',
  building text not null,
  room text not null,
  description text not null,
  impact text not null default '',

  urgency text not null
    check (urgency in ('low', 'medium', 'high')),

  has_photo boolean not null default false,
  initial_photo_path text,

  reporter_email text not null,

  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),

  status text not null default 'submitted'
    check (
      status in (
        'submitted',
        'underReview',
        'assigned',
        'inProgress',
        'needsInfo',
        'pendingVerification',
        'returnedForRework',
        'resolved'
      )
    ),

  manager_note text,
  notified_at timestamptz,

  coordinator_priority text
    check (
      coordinator_priority in ('low', 'medium', 'high')
    ),

  estimated_minutes integer
    check (
      estimated_minutes between 15 and 480
      and estimated_minutes % 15 = 0
    ),

  reviewed_by text,
  reviewed_at timestamptz,
  work_order_id text,

  clarification_messages jsonb not null default '[]'::jsonb
    check (
      jsonb_typeof(clarification_messages) = 'array'
    ),

  repair_feedback jsonb not null default '[]'::jsonb
    check (
      jsonb_typeof(repair_feedback) = 'array'
    ),

  unique (reporter_id, client_request_id)
);

create index if not exists reports_reporter_created_idx
on public.reports (reporter_id, created_at desc);

create index if not exists reports_status_created_idx
on public.reports (status, created_at);

alter table public.reports enable row level security;

revoke all on table public.reports
from public, anon, authenticated;

grant select on table public.reports to authenticated;

drop policy if exists reports_read on public.reports;

create policy reports_read
on public.reports
for select
to authenticated
using (
  reporter_id = (select auth.uid())
  or (select app_private.current_app_role()) = 'management'
);

create or replace function public.submit_report(
  p_request_id uuid,
  p_category text,
  p_equipment_id text,
  p_building text,
  p_room text,
  p_description text,
  p_impact text,
  p_urgency text,
  p_has_photo boolean default false
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor_id uuid := auth.uid();
  actor_email text;
  number_value bigint;
  report_id text;

  saved public.reports%rowtype;

  clean_category text :=
    btrim(coalesce(p_category, ''));

  clean_equipment text :=
    btrim(coalesce(p_equipment_id, ''));

  clean_building text :=
    btrim(coalesce(p_building, ''));

  clean_room text :=
    btrim(coalesce(p_room, ''));

  clean_description text :=
    btrim(coalesce(p_description, ''));

  clean_impact text :=
    btrim(coalesce(p_impact, ''));

  clean_urgency text :=
    lower(btrim(coalesce(p_urgency, '')));

begin
  if actor_id is null then
    raise exception 'Sign in before submitting a report.'
      using errcode = '42501';
  end if;

  select u.email
  into actor_email
  from public.app_users u
  where u.id = actor_id;

  if not found then
    raise exception 'Your account has not been configured.'
      using errcode = '42501';
  end if;

  if p_request_id is null
      or length(clean_category) not between 1 and 100
      or length(clean_equipment) > 100
      or length(clean_building) not between 1 and 100
      or length(clean_room) not between 1 and 100
      or length(clean_description) not between 1 and 2000
      or length(clean_impact) > 2000
      or clean_urgency not in ('low', 'medium', 'high') then

    raise exception
      'Check the report category, location, description and urgency.'
      using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      actor_id::text || ':' || p_request_id::text,
      0
    )
  );

  select r.*
  into saved
  from public.reports r
  where r.reporter_id = actor_id
    and r.client_request_id = p_request_id;

  if found then
    if row(
      saved.category,
      saved.equipment_id,
      saved.building,
      saved.room,
      saved.description,
      saved.impact,
      saved.urgency,
      saved.has_photo
    ) is distinct from row(
      clean_category,
      clean_equipment,
      clean_building,
      clean_room,
      clean_description,
      clean_impact,
      clean_urgency,
      coalesce(p_has_photo, false)
    ) then
      raise exception
        'This submission reference already belongs to different report details.'
        using errcode = '22023';
    end if;

    return to_jsonb(saved);
  end if;

  number_value :=
    nextval('public.report_number_seq'::regclass);

  report_id := 'RPT-' || case
    when number_value < 1000
      then lpad(number_value::text, 3, '0')
    else number_value::text
  end;

  insert into public.reports (
    id,
    reporter_id,
    client_request_id,
    category,
    equipment_id,
    building,
    room,
    description,
    impact,
    urgency,
    has_photo,
    reporter_email
  )
  values (
    report_id,
    actor_id,
    p_request_id,
    clean_category,
    clean_equipment,
    clean_building,
    clean_room,
    clean_description,
    clean_impact,
    clean_urgency,
    coalesce(p_has_photo, false),
    actor_email
  )
  returning * into saved;

  return to_jsonb(saved);
end;
$$;

revoke all on function public.submit_report(
  uuid, text, text, text, text, text, text, text, boolean
)
from public, anon, authenticated;

grant execute on function public.submit_report(
  uuid, text, text, text, text, text, text, text, boolean
)
to authenticated;

do $$
begin
  if exists (
    select 1
    from pg_publication
    where pubname = 'supabase_realtime'
  )
  and not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'reports'
  ) then
    alter publication supabase_realtime
    add table public.reports;
  end if;
end;
$$;

commit;

select
  t.tablename,
  t.rowsecurity as rls_enabled,
  exists (
    select 1
    from pg_publication_tables p
    where p.pubname = 'supabase_realtime'
      and p.schemaname = t.schemaname
      and p.tablename = t.tablename
  ) as realtime_enabled
from pg_tables t
where t.schemaname = 'public'
  and t.tablename = 'reports';