begin;

alter table public.reports
  add column if not exists location_latitude double precision;

alter table public.reports
  add column if not exists location_longitude double precision;

alter table public.reports
  add column if not exists location_accuracy_m double precision;

alter table public.reports
  add column if not exists location_captured_at timestamptz;

do $$ begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.reports'::regclass
      and conname = 'reports_location_check'
  ) then
    alter table public.reports
    add constraint reports_location_check check (
      (
        location_latitude is null
        and location_longitude is null
        and location_accuracy_m is null
        and location_captured_at is null
      )
      or
      (
        location_latitude is not null
        and location_longitude is not null
        and location_accuracy_m is not null
        and location_captured_at is not null
        and location_latitude between -90 and 90
        and location_longitude between -180 and 180
        and location_accuracy_m between 0 and 1000000
        and isfinite(location_captured_at)
      )
    );
  end if;
end $$;

create or replace function public.submit_report_with_location(
  p_request_id uuid,
  p_category text,
  p_equipment_id text,
  p_building text,
  p_room text,
  p_description text,
  p_impact text,
  p_urgency text,
  p_photo_path text default null,
  p_latitude double precision default null,
  p_longitude double precision default null,
  p_accuracy_m double precision default null,
  p_location_captured_at timestamptz default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller_id uuid := auth.uid();
  saved public.reports%rowtype;
  existed boolean;
  has_location boolean;
  result jsonb;
begin
  if caller_id is null or not exists (
    select 1 from public.app_users u
    where u.id = caller_id
  ) then
    raise exception 'Sign in before submitting a report.'
      using errcode = '42501';
  end if;

  if p_request_id is null then
    raise exception 'A submission reference is required.'
      using errcode = '22023';
  end if;

  has_location :=
    p_latitude is not null
    or p_longitude is not null
    or p_accuracy_m is not null
    or p_location_captured_at is not null;

  if has_location and (
    p_latitude is null
    or p_longitude is null
    or p_accuracy_m is null
    or p_location_captured_at is null
    or p_latitude not between -90 and 90
    or p_longitude not between -180 and 180
    or p_accuracy_m not between 0 and 1000000
    or not isfinite(p_location_captured_at)
  ) then
    raise exception
      'Capture a valid location or remove it before submitting.'
      using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended(
      caller_id::text || ':' || p_request_id::text,
      0
    )
  );

  select r.*
  into saved
  from public.reports r
  where r.reporter_id = caller_id
    and r.client_request_id = p_request_id
  for update;

  existed := found;

  if existed then
    if row(
      saved.location_latitude,
      saved.location_longitude,
      saved.location_accuracy_m,
      saved.location_captured_at
    ) is distinct from row(
      p_latitude,
      p_longitude,
      p_accuracy_m,
      p_location_captured_at
    ) then
      raise exception
        'This submission reference already has different location details.'
        using errcode = '22023';
    end if;
  elsif has_location and (
    p_location_captured_at <
      clock_timestamp() - interval '24 hours'
    or p_location_captured_at >
      clock_timestamp() + interval '5 minutes'
  ) then
    raise exception
      'Capture the location again and check your device clock.'
      using errcode = '22023';
  end if;

  result := public.submit_report_with_photo(
    p_request_id,
    p_category,
    p_equipment_id,
    p_building,
    p_room,
    p_description,
    p_impact,
    p_urgency,
    p_photo_path
  );

  if not existed and has_location then
    update public.reports r
    set
      location_latitude = p_latitude,
      location_longitude = p_longitude,
      location_accuracy_m = p_accuracy_m,
      location_captured_at = p_location_captured_at
    where r.id = result->>'id'
    returning r.* into saved;

    return to_jsonb(saved);
  end if;

  return result;
end;
$$;

create or replace function public.get_saved_report_location(
  p_report_id text default null,
  p_work_order_id text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor public.app_users%rowtype;
  job public.work_orders%rowtype;
  report public.reports%rowtype;
  source_id text;
  job_id text;
begin
  select u.*
  into actor
  from public.app_users u
  where u.id = auth.uid();

  if not found then
    raise exception 'Sign in to view the saved location.'
      using errcode = '42501';
  end if;

  if (p_report_id is null) = (p_work_order_id is null)
      or length(
        btrim(coalesce(p_report_id,p_work_order_id,''))
      ) not between 1 and 100 then
    raise exception 'Choose one report or work order.'
      using errcode = '22023';
  end if;

  if p_work_order_id is not null then
    select w.*
    into job
    from public.work_orders w
    where w.id = btrim(p_work_order_id)
      and (
        actor.role = 'management'
        or w.reporter_id = actor.id
        or (
          actor.role = 'technician'
          and w.technician_id = actor.technician_id
        )
      );

    if not found then
      raise exception
        'Location not found or access is unavailable.'
        using errcode = 'PT404';
    end if;

    source_id := coalesce(
      job.report_id,
      job.source_report_id
    );

    job_id := job.id;

    select r.*
    into report
    from public.reports r
    where r.id = source_id;
  else
    select r.*
    into report
    from public.reports r
    where r.id = btrim(p_report_id)
      and (
        actor.role = 'management'
        or r.reporter_id = actor.id
        or (
          actor.role = 'technician'
          and r.assigned_technician_id = actor.technician_id
        )
      );
  end if;

  if not found then
    raise exception
      'Location not found or access is unavailable.'
      using errcode = 'PT404';
  end if;

  return jsonb_build_object(
    'report_id',report.id,
    'work_order_id',job_id,
    'location_latitude',report.location_latitude,
    'location_longitude',report.location_longitude,
    'location_accuracy_m',report.location_accuracy_m,
    'location_captured_at',report.location_captured_at
  );
end;
$$;

revoke all on function
  public.submit_report_with_location(
    uuid,text,text,text,text,text,text,text,text,
    double precision,double precision,double precision,timestamptz
  ),
  public.get_saved_report_location(text,text)
from public, anon, authenticated;

grant execute on function
  public.submit_report_with_location(
    uuid,text,text,text,text,text,text,text,text,
    double precision,double precision,double precision,timestamptz
  ),
  public.get_saved_report_location(text,text)
to authenticated;

notify pgrst, 'reload schema';

commit;