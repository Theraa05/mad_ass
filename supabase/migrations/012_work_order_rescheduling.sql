begin;

create table if not exists app_private.reschedule_receipts (
  actor_id uuid not null references public.app_users(id),
  request_id uuid not null,
  plan jsonb not null,
  reason text not null,
  result jsonb not null,
  created_at timestamptz not null default now(),
  primary key (actor_id, request_id)
);

alter table app_private.reschedule_receipts enable row level security;

revoke all on app_private.reschedule_receipts
from public, anon, authenticated;

create or replace function public.preview_work_order_reschedule(
  p_work_order_id text,
  p_start timestamptz
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set timezone = 'UTC'
as $$
declare
  job public.work_orders%rowtype;
  report public.reports%rowtype;

  today date :=
    (clock_timestamp() at time zone 'Asia/Kuala_Lumpur')::date;

  local_start timestamp :=
    p_start at time zone 'Asia/Kuala_Lumpur';

  chosen timestamptz[];
  previous_slots timestamptz[];
  compact_blocks jsonb;
begin
  if auth.uid() is null
      or app_private.current_app_role() is distinct from 'management' then
    raise exception 'Coordinator access is required.'
      using errcode = '42501';
  end if;

  if p_work_order_id is null
      or length(btrim(p_work_order_id)) not between 1 and 100
      or p_start is null
      or not isfinite(p_start)
      or p_start <= clock_timestamp()
      or local_start::date > today + 365
      or mod(extract(epoch from p_start), 900) <> 0
      or extract(isodow from local_start) not between 1 and 5
      or not (
        local_start::time >= time '09:00'
        and local_start::time < time '13:00'
        or local_start::time >= time '14:00'
        and local_start::time < time '17:00'
      ) then
    raise exception
      'Choose a future weekday start within 365 days, in 15-minute steps: 09:00-13:00 or 14:00-17:00 Malaysia time.'
      using errcode = '22023';
  end if;

  select w.*
  into job
  from public.work_orders w
  where w.id = p_work_order_id;

  if not found then
    raise exception 'Work order not found.'
      using errcode = 'PT404';
  end if;

  if job.status <> 'assigned' then
    raise exception
      'Only jobs that have not started can be rescheduled.'
      using errcode = 'PT409';
  end if;

  select r.*
  into report
  from public.reports r
  where r.id = job.report_id;

  if not found
      or report.work_order_id is distinct from job.id
      or report.reporter_id is distinct from job.reporter_id
      or report.assigned_technician_id is distinct from job.technician_id
      or report.status <> 'assigned' then
    raise exception
      'The linked report changed. Refresh before rescheduling.'
      using errcode = 'PT409';
  end if;

  select array_agg(free.slot order by free.slot)
  into chosen
  from (
    select slots.slot
    from generate_series(
      p_start,
      least(
        p_start + interval '90 days',
        (today + 366)::timestamp at time zone 'Asia/Kuala_Lumpur'
      ) - interval '15 minutes',
      interval '15 minutes'
    ) slots(slot)
    where extract(
      isodow from slots.slot at time zone 'Asia/Kuala_Lumpur'
    ) between 1 and 5
      and (
        (slots.slot at time zone 'Asia/Kuala_Lumpur')::time >= time '09:00'
        and (slots.slot at time zone 'Asia/Kuala_Lumpur')::time < time '13:00'
        or
        (slots.slot at time zone 'Asia/Kuala_Lumpur')::time >= time '14:00'
        and (slots.slot at time zone 'Asia/Kuala_Lumpur')::time < time '17:00'
      )
      and not exists (
        select 1
        from app_private.repair_slots busy
        join public.work_orders w
          on w.id = busy.work_order_id
        where busy.slot_start = slots.slot
          and w.status <> 'resolved'
          and w.id <> job.id
          and (
            busy.technician_id = job.technician_id
            or busy.equipment_key =
              nullif(lower(btrim(report.equipment_id)), '')
          )
      )
    order by slots.slot
    limit job.estimated_minutes / 15
  ) free;

  if coalesce(cardinality(chosen), 0) <> job.estimated_minutes / 15
      or chosen[1] is distinct from p_start then
    raise exception
      'The technician or equipment is busy at that start, or there is insufficient capacity. Choose another time.'
      using errcode = 'PT409';
  end if;

  select array_agg(s.slot order by s.slot)
  into previous_slots
  from jsonb_array_elements(job.blocks) b
  cross join lateral generate_series(
    (b->>'start')::timestamptz,
    (b->>'end')::timestamptz - interval '15 minutes',
    interval '15 minutes'
  ) s(slot);

  if chosen = previous_slots then
    raise exception
      'Choose a different time from the current schedule.'
      using errcode = '22023';
  end if;

  select jsonb_agg(
    jsonb_build_object(
      'start', parts.first_slot,
      'end', parts.last_slot + interval '15 minutes'
    )
    order by parts.first_slot
  )
  into compact_blocks
  from (
    select
      min(slot) first_slot,
      max(slot) last_slot
    from (
      select
        slot,
        slot - row_number() over (
          order by slot
        ) * interval '15 minutes' island
      from unnest(chosen) slot
    ) grouped
    group by island
  ) parts;

  return jsonb_build_object(
    'work_order_id', job.id,
    'work_order_version', job.version,
    'report_id', report.id,
    'report_version', report.version,
    'technician_id', job.technician_id,
    'estimated_minutes', job.estimated_minutes,
    'requested_start', p_start,
    'previous_blocks', job.blocks,
    'blocks', compact_blocks,
    'time_zone', 'Asia/Kuala_Lumpur'
  );
end;
$$;

create or replace function public.confirm_work_order_reschedule(
  p_request_id uuid,
  p_plan jsonb,
  p_reason text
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

  receipt app_private.reschedule_receipts%rowtype;
  job public.work_orders%rowtype;
  report public.reports%rowtype;

  fresh jsonb;
  block jsonb;
  result jsonb;
  text_reason text := btrim(p_reason);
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
      or p_plan->>'work_order_id' is null
      or length(p_plan->>'work_order_id') not between 1 and 100
      or text_reason is null
      or length(text_reason) not between 1 and 500 then
    raise exception
      'A valid preview and a rescheduling reason of 1-500 characters are required.'
      using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('myrepair:assignment-confirm', 0)
  );

  select r.*
  into receipt
  from app_private.reschedule_receipts r
  where r.actor_id = caller_id
    and r.request_id = p_request_id;

  if found then
    if receipt.plan is distinct from p_plan
        or receipt.reason is distinct from text_reason then
      raise exception
        'This reference belongs to another rescheduling request.'
        using errcode = '22023';
    end if;

    return receipt.result;
  end if;

  select w.*
  into job
  from public.work_orders w
  where w.id = p_plan->>'work_order_id'
  for update;

  if not found then
    raise exception 'Work order not found.'
      using errcode = 'PT404';
  end if;

  select r.*
  into report
  from public.reports r
  where r.id = job.report_id
  for update;

  if not found then
    raise exception 'Linked report not found.'
      using errcode = 'PT409';
  end if;

  fresh := public.preview_work_order_reschedule(
    job.id,
    (p_plan->>'requested_start')::timestamptz
  );

  if fresh is distinct from p_plan then
    raise exception
      'The job or bookings changed. Preview the new time again.'
      using errcode = 'PT409';
  end if;

  delete from app_private.repair_slots s
  using public.work_orders w
  where s.work_order_id = w.id
    and (
      w.id = job.id
      or w.status = 'resolved'
    );

  for block in
    select value
    from jsonb_array_elements(fresh->'blocks')
  loop
    insert into app_private.repair_slots (
      work_order_id,
      technician_id,
      equipment_key,
      slot_start
    )
    select
      job.id,
      job.technician_id,
      nullif(lower(btrim(report.equipment_id)), ''),
      slot
    from generate_series(
      (block->>'start')::timestamptz,
      (block->>'end')::timestamptz - interval '15 minutes',
      interval '15 minutes'
    ) slot;
  end loop;

  update public.work_orders w
  set
    blocks = fresh->'blocks',
    schedule_changes =
      w.schedule_changes || jsonb_build_array(
        jsonb_build_object(
          'requestId', p_request_id,
          'previousBlocks', w.blocks,
          'newBlocks', fresh->'blocks',
          'reason', text_reason,
          'changedBy', actor_email,
          'changedAt', clock_timestamp()
        )
      )
  where w.id = job.id
  returning w.* into job;

  update public.reports r
  set updated_at = clock_timestamp()
  where r.id = report.id
  returning r.* into report;

  result := jsonb_build_object(
    'request_id', p_request_id,
    'work_order', to_jsonb(job),
    'report', to_jsonb(report)
  );

  insert into app_private.reschedule_receipts (
    actor_id,
    request_id,
    plan,
    reason,
    result
  )
  values (
    caller_id,
    p_request_id,
    p_plan,
    text_reason,
    result
  );

  return result;
end;
$$;

revoke all on function
  public.preview_work_order_reschedule(text, timestamptz),
  public.confirm_work_order_reschedule(uuid, jsonb, text)
from public, anon, authenticated;

grant execute on function
  public.preview_work_order_reschedule(text, timestamptz),
  public.confirm_work_order_reschedule(uuid, jsonb, text)
to authenticated;

notify pgrst, 'reload schema';

commit;