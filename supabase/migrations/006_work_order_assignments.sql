begin;

create sequence if not exists public.work_order_number_seq;
revoke all on sequence public.work_order_number_seq
from public, anon, authenticated;

create table if not exists public.work_orders (
  id text primary key,
  report_id text not null unique references public.reports(id),
  reporter_id uuid not null references public.app_users(id),
  technician_id text not null references public.technicians(id),
  priority text not null check (
    priority in ('low', 'medium', 'high')
  ),
  estimated_minutes integer not null check (
    estimated_minutes between 15 and 480
    and estimated_minutes % 15 = 0
  ),
  blocks jsonb not null check (
    jsonb_typeof(blocks) = 'array'
    and jsonb_array_length(blocks) > 0
  ),
  assigned_at timestamptz not null default now(),
  assigned_by text not null,
  assigned_by_id uuid not null references public.app_users(id),
  status text not null default 'assigned' check (
    status in (
      'assigned',
      'inProgress',
      'onHold',
      'pendingVerification',
      'returnedForRework',
      'resolved'
    )
  ),
  submissions jsonb not null default '[]'
    check (jsonb_typeof(submissions) = 'array'),
  inspections jsonb not null default '[]'
    check (jsonb_typeof(inspections) = 'array'),
  schedule_changes jsonb not null default '[]'
    check (jsonb_typeof(schedule_changes) = 'array'),
  progress_updates jsonb not null default '[]'
    check (jsonb_typeof(progress_updates) = 'array'),
  version integer not null default 1 check (version > 0),
  updated_at timestamptz not null default now()
);

create index if not exists work_orders_technician_idx
on public.work_orders (technician_id, assigned_at desc);

create index if not exists work_orders_reporter_idx
on public.work_orders (reporter_id);

create or replace function app_private.bump_work_order_version()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  new.version := old.version + 1;
  new.updated_at := pg_catalog.clock_timestamp();
  return new;
end;
$$;

revoke all on function app_private.bump_work_order_version()
from public, anon, authenticated;

drop trigger if exists work_orders_bump_version
on public.work_orders;

create trigger work_orders_bump_version
before update on public.work_orders
for each row
execute function app_private.bump_work_order_version();

alter table public.reports
add column if not exists assigned_technician_id text
references public.technicians(id);

create table if not exists app_private.repair_slots (
  work_order_id text not null
    references public.work_orders(id) on delete cascade,
  technician_id text not null
    references public.technicians(id),
  equipment_key text,
  slot_start timestamptz not null check (
    mod(extract(epoch from slot_start), 900) = 0
  ),
  primary key (technician_id, slot_start),
  unique (equipment_key, slot_start)
);

create index if not exists repair_slots_order_idx
on app_private.repair_slots(work_order_id);

create table if not exists app_private.assignment_receipts (
  actor_id uuid not null references public.app_users(id),
  request_id uuid not null,
  plan jsonb not null,
  work_order_ids text[] not null,
  created_at timestamptz not null default now(),
  primary key (actor_id, request_id)
);

alter table public.work_orders enable row level security;
alter table app_private.repair_slots enable row level security;
alter table app_private.assignment_receipts enable row level security;

revoke all on
  public.work_orders,
  app_private.repair_slots,
  app_private.assignment_receipts
from public, anon, authenticated;

grant select on public.work_orders to authenticated;

create or replace function app_private.current_technician_id()
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select u.technician_id
  from public.app_users u
  where u.id = (select auth.uid())
    and u.role = 'technician';
$$;

revoke all on function app_private.current_technician_id()
from public, anon, authenticated;

grant execute on function app_private.current_technician_id()
to authenticated;

drop policy if exists work_orders_read on public.work_orders;

create policy work_orders_read
on public.work_orders
for select
to authenticated
using (
  reporter_id = (select auth.uid())
  or (select app_private.current_app_role()) = 'management'
  or technician_id = (select app_private.current_technician_id())
);

drop policy if exists reports_read on public.reports;

create policy reports_read
on public.reports
for select
to authenticated
using (
  reporter_id = (select auth.uid())
  or (select app_private.current_app_role()) = 'management'
  or assigned_technician_id =
    (select app_private.current_technician_id())
);

create or replace function public.preview_work_order_assignments(
  p_technician_id text,
  p_report_ids text[],
  p_from_date date
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set timezone = 'UTC'
as $$
declare
  tech public.technicians%rowtype;
  report public.reports%rowtype;
  selected_count integer;
  anchor timestamptz;
  horizon timestamptz;
  occupied timestamptz[] := array[]::timestamptz[];
  chosen timestamptz[];
  compact_blocks jsonb;
  assignments jsonb := '[]';
  today date := (
    pg_catalog.clock_timestamp()
    at time zone 'Asia/Kuala_Lumpur'
  )::date;
begin
  if auth.uid() is null or not exists (
    select 1
    from public.app_users u
    where u.id = auth.uid()
      and u.role = 'management'
  ) then
    raise exception 'Coordinator access is required.'
      using errcode = '42501';
  end if;

  selected_count := coalesce(cardinality(p_report_ids), 0);

  if selected_count not between 1 and 20
      or array_position(p_report_ids, null) is not null
      or (
        select count(distinct value)
        from unnest(p_report_ids) value
      ) <> selected_count
      or p_from_date is null
      or p_from_date < today
      or p_from_date > today + 30 then
    raise exception
      'Select 1-20 different reports and a date within the next 30 days.'
      using errcode = '22023';
  end if;

  select t.*
  into tech
  from public.technicians t
  where t.id = p_technician_id;

  if not found then
    raise exception 'Technician not found.'
      using errcode = 'PT404';
  end if;

  if (
    select count(*)
    from public.reports r
    where r.id = any(p_report_ids)
  ) <> selected_count then
    raise exception 'A selected report no longer exists.'
      using errcode = 'PT409';
  end if;

  anchor := greatest(
    p_from_date::timestamp at time zone 'Asia/Kuala_Lumpur',
    to_timestamp(
      ceil(
        extract(epoch from pg_catalog.clock_timestamp()) / 900
      ) * 900
    )
  );

  horizon := (p_from_date + 90)::timestamp
    at time zone 'Asia/Kuala_Lumpur';

  for report in
    select r.*
    from public.reports r
    where r.id = any(p_report_ids)
    order by
      case r.coordinator_priority
        when 'high' then 0
        when 'medium' then 1
        else 2
      end,
      r.created_at,
      r.id
  loop
    if report.status <> 'underReview'
        or report.work_order_id is not null
        or report.reviewed_at is null
        or report.coordinator_priority is null
        or report.estimated_minutes is null then
      raise exception
        '%: save the review and finish clarification before assigning.',
        report.id
        using errcode = 'PT409';
    end if;

    if not exists (
      select 1
      from unnest(tech.specialties) specialty
      where lower(btrim(specialty)) =
        lower(btrim(report.category))
    ) then
      raise exception '% does not handle %.',
        tech.name, report.category
        using errcode = '22023';
    end if;

    select array_agg(free.slot order by free.slot)
    into chosen
    from (
      select slots.slot
      from generate_series(
        anchor,
        horizon - interval '15 minutes',
        interval '15 minutes'
      ) slots(slot)
      where extract(
        isodow from slots.slot at time zone 'Asia/Kuala_Lumpur'
      ) between 1 and 5
        and (
          (
            (slots.slot at time zone 'Asia/Kuala_Lumpur')::time
              >= time '09:00'
            and
            (slots.slot at time zone 'Asia/Kuala_Lumpur')::time
              < time '13:00'
          )
          or (
            (slots.slot at time zone 'Asia/Kuala_Lumpur')::time
              >= time '14:00'
            and
            (slots.slot at time zone 'Asia/Kuala_Lumpur')::time
              < time '17:00'
          )
        )
        and not (slots.slot = any(occupied))
        and not exists (
          select 1
          from app_private.repair_slots busy
          join public.work_orders w
            on w.id = busy.work_order_id
          where busy.slot_start = slots.slot
            and w.status <> 'resolved'
            and (
              busy.technician_id = tech.id
              or busy.equipment_key =
                nullif(lower(btrim(report.equipment_id)), '')
            )
        )
      order by slots.slot
      limit report.estimated_minutes / 15
    ) free;

    if coalesce(cardinality(chosen), 0)
        <> report.estimated_minutes / 15 then
      raise exception
        'No capacity within 90 days. Choose another technician or date.'
        using errcode = 'PT409';
    end if;

    select jsonb_agg(
      jsonb_build_object(
        'start', grouped.first_slot,
        'end', grouped.last_slot + interval '15 minutes'
      )
      order by grouped.first_slot
    )
    into compact_blocks
    from (
      select
        min(parts.slot) first_slot,
        max(parts.slot) last_slot
      from (
        select
          slot,
          slot - row_number() over (order by slot)
            * interval '15 minutes' island
        from unnest(chosen) slot
      ) parts
      group by parts.island
    ) grouped;

    occupied := occupied || chosen;

    assignments := assignments || jsonb_build_array(
      jsonb_build_object(
        'report_id', report.id,
        'report_version', report.version,
        'priority', report.coordinator_priority,
        'estimated_minutes', report.estimated_minutes,
        'submitted_at', report.created_at,
        'blocks', compact_blocks
      )
    );
  end loop;

  return jsonb_build_object(
    'technician_id', tech.id,
    'from_date', p_from_date,
    'time_zone', 'Asia/Kuala_Lumpur',
    'assignments', assignments
  );
end;
$$;

create or replace function public.confirm_work_order_assignments(
  p_request_id uuid,
  p_plan jsonb
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set timezone = 'UTC'
as $$
declare
  caller_id uuid := auth.uid();
  actor_email text;
  receipt app_private.assignment_receipts%rowtype;
  fresh jsonb;
  item jsonb;
  block jsonb;
  ids text[];
  created_ids text[] := array[]::text[];
  order_id text;
  number_value bigint;
  report public.reports%rowtype;
  technician_id text;
  orders jsonb;
  reports jsonb;
begin
  select u.email
  into actor_email
  from public.app_users u
  where u.id = caller_id
    and u.role = 'management';

  if not found then
    raise exception 'Coordinator access is required.'
      using errcode = '42501';
  end if;

  if p_request_id is null
      or jsonb_typeof(p_plan) is distinct from 'object'
      or jsonb_typeof(p_plan->'assignments')
        is distinct from 'array'
      or jsonb_array_length(p_plan->'assignments')
        not between 1 and 20 then
    raise exception
      'A valid assignment preview and reference are required.'
      using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      'myrepair:assignment-confirm',
      0
    )
  );

  select a.*
  into receipt
  from app_private.assignment_receipts a
  where a.actor_id = caller_id
    and a.request_id = p_request_id;

  if found then
    if receipt.plan is distinct from p_plan then
      raise exception
        'This confirmation reference belongs to a different preview.'
        using errcode = '22023';
    end if;

    created_ids := receipt.work_order_ids;
  else
    select array_agg(
      value->>'report_id'
      order by value->>'report_id'
    )
    into ids
    from jsonb_array_elements(p_plan->'assignments');

    perform r.id
    from public.reports r
    where r.id = any(ids)
    order by r.id
    for update;

    delete from app_private.repair_slots s
    using public.work_orders w
    where s.work_order_id = w.id
      and w.status = 'resolved';

    fresh := public.preview_work_order_assignments(
      p_plan->>'technician_id',
      ids,
      (p_plan->>'from_date')::date
    );

    if fresh is distinct from p_plan then
      raise exception
        'The reports or schedule changed. Refresh the preview before confirming.'
        using errcode = 'PT409';
    end if;

    technician_id := fresh->>'technician_id';

    for item in
      select value
      from jsonb_array_elements(fresh->'assignments')
    loop
      select r.*
      into report
      from public.reports r
      where r.id = item->>'report_id';

      number_value := nextval(
        'public.work_order_number_seq'::regclass
      );

      order_id := 'WO-' || case
        when number_value < 1000
          then lpad(number_value::text, 3, '0')
        else number_value::text
      end;

      insert into public.work_orders (
        id,
        report_id,
        reporter_id,
        technician_id,
        priority,
        estimated_minutes,
        blocks,
        assigned_by,
        assigned_by_id
      )
      values (
        order_id,
        report.id,
        report.reporter_id,
        technician_id,
        item->>'priority',
        (item->>'estimated_minutes')::integer,
        item->'blocks',
        actor_email,
        caller_id
      );

      for block in
        select value
        from jsonb_array_elements(item->'blocks')
      loop
        insert into app_private.repair_slots (
          work_order_id,
          technician_id,
          equipment_key,
          slot_start
        )
        select
          order_id,
          technician_id,
          nullif(lower(btrim(report.equipment_id)), ''),
          slot
        from generate_series(
          (block->>'start')::timestamptz,
          (block->>'end')::timestamptz - interval '15 minutes',
          interval '15 minutes'
        ) slot;
      end loop;

      update public.reports r
      set work_order_id = order_id,
          status = 'assigned',
          assigned_technician_id = technician_id
      where r.id = report.id;

      created_ids := array_append(created_ids, order_id);
    end loop;

    insert into app_private.assignment_receipts (
      actor_id,
      request_id,
      plan,
      work_order_ids
    )
    values (
      caller_id,
      p_request_id,
      p_plan,
      created_ids
    );
  end if;

  select jsonb_agg(
    to_jsonb(w)
    order by array_position(created_ids, w.id)
  )
  into orders
  from public.work_orders w
  where w.id = any(created_ids);

  select jsonb_agg(to_jsonb(r) order by r.id)
  into reports
  from public.reports r
  where r.work_order_id = any(created_ids);

  return jsonb_build_object(
    'request_id', p_request_id,
    'work_orders', orders,
    'reports', reports
  );
end;
$$;

revoke all on function
  public.preview_work_order_assignments(text, text[], date),
  public.confirm_work_order_assignments(uuid, jsonb)
from public, anon, authenticated;

grant execute on function
  public.preview_work_order_assignments(text, text[], date),
  public.confirm_work_order_assignments(uuid, jsonb)
to authenticated;

do $$
begin
  if exists (
    select 1
    from pg_publication
    where pubname = 'supabase_realtime'
  ) and not exists (
    select 1
    from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'work_orders'
  ) then
    alter publication supabase_realtime
    add table public.work_orders;
  end if;
end;
$$;

notify pgrst, 'reload schema';

commit;

select
  tablename,
  rowsecurity as rls_enabled
from pg_tables
where schemaname = 'public'
  and tablename = 'work_orders';