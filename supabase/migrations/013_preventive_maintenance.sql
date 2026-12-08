begin;

alter table public.work_orders alter column report_id drop not null;
alter table public.work_orders alter column reporter_id drop not null;

alter table public.work_orders
  add column if not exists source_report_id text
  references public.reports(id);

alter table public.work_orders
  add column if not exists preventive_task jsonb;

do $$ begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.work_orders'::regclass
      and conname = 'work_orders_source_check'
  ) then
    alter table public.work_orders
    add constraint work_orders_source_check check (
      (
        report_id is not null
        and reporter_id is not null
        and source_report_id is null
        and preventive_task is null
      )
      or
      (
        report_id is null
        and reporter_id is null
        and source_report_id is not null
        and preventive_task is not null
        and jsonb_typeof(preventive_task) = 'object'
      )
    );
  end if;
end $$;

create table if not exists app_private.preventive_receipts (
  actor_id uuid not null references public.app_users(id),
  request_id uuid not null,
  payload jsonb not null,
  work_order_id text not null references public.work_orders(id),
  primary key(actor_id, request_id)
);

alter table app_private.preventive_receipts enable row level security;

revoke all on app_private.preventive_receipts
from public, anon, authenticated;

create or replace function app_private.preventive_block(
  p_start timestamptz,
  p_minutes integer
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$
declare
  a timestamp := p_start at time zone 'Asia/Kuala_Lumpur';
  b timestamp := a + p_minutes * interval '1 minute';
  today date :=
    (clock_timestamp() at time zone 'Asia/Kuala_Lumpur')::date;
begin
  if p_start is null
      or not isfinite(p_start)
      or p_start <= clock_timestamp()
      or a::date > today + 365
      or p_minutes is null
      or p_minutes not between 15 and 240
      or p_minutes % 15 <> 0
      or mod(extract(epoch from p_start),900) <> 0
      or extract(isodow from a) not between 1 and 5
      or b::date <> a::date
      or not (
        a::time >= time '09:00' and b::time <= time '13:00'
        or a::time >= time '14:00' and b::time <= time '17:00'
      ) then
    raise exception
      'Choose 15-240 minutes in one free weekday block: 09:00-13:00 or 14:00-17:00 Malaysia time, within 365 days.'
      using errcode = '22023';
  end if;

  return jsonb_build_array(
    jsonb_build_object(
      'start',p_start,
      'end',p_start + p_minutes * interval '1 minute'
    )
  );
end $$;

create or replace function public.create_preventive_job(
  p_request_id uuid,
  p_source_report_id text,
  p_task text,
  p_technician_id text,
  p_start timestamptz,
  p_minutes integer
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$
declare
  actor public.app_users%rowtype;
  source public.reports%rowtype;
  job public.work_orders%rowtype;
  receipt app_private.preventive_receipts%rowtype;
  payload jsonb;
  blocks jsonb;
  n bigint;
  order_id text;
  clean_task text := btrim(coalesce(p_task,''));
begin
  select u.* into actor
  from public.app_users u
  where u.id = auth.uid() and u.role = 'management';

  if not found then
    raise exception 'Coordinator access is required.'
      using errcode = '42501';
  end if;

  if p_request_id is null
      or length(clean_task) not between 1 and 500 then
    raise exception 'Enter a maintenance task of 1-500 characters.'
      using errcode = '22023';
  end if;

  payload := jsonb_build_object(
    'action','create',
    'source',p_source_report_id,
    'task',clean_task,
    'technician',p_technician_id,
    'start',p_start,
    'minutes',p_minutes
  );

  perform pg_advisory_xact_lock(
    hashtextextended('myrepair:assignment-confirm',0)
  );

  select r.* into receipt
  from app_private.preventive_receipts r
  where r.actor_id = actor.id and r.request_id = p_request_id;

  if found then
    if receipt.payload is distinct from payload then
      raise exception 'This reference belongs to different details.'
        using errcode = '22023';
    end if;

    select w.* into job
    from public.work_orders w
    where w.id = receipt.work_order_id;
  else
    blocks := app_private.preventive_block(p_start,p_minutes);

    select r.* into source
    from public.reports r
    where r.id = p_source_report_id
    for share;

    if not found
        or btrim(source.equipment_id) = ''
        or btrim(source.building) = ''
        or btrim(source.room) = '' then
      raise exception
        'Choose existing equipment with a building and room.'
        using errcode = '22023';
    end if;

    if not exists (
      select 1
      from public.technicians t, unnest(t.specialties) s
      where t.id = p_technician_id
        and lower(btrim(s)) = lower(btrim(source.category))
        and exists (
          select 1 from public.app_users u
          where u.role = 'technician'
            and u.technician_id = t.id
        )
    ) then
      raise exception
        'Choose a registered technician who handles this equipment category.'
        using errcode = '22023';
    end if;

    delete from app_private.repair_slots s
    using public.work_orders w
    where s.work_order_id = w.id and w.status = 'resolved';

    if exists (
      select 1 from app_private.repair_slots s
      where s.slot_start >= p_start
        and s.slot_start < p_start + p_minutes * interval '1 minute'
        and (
          s.technician_id = p_technician_id
          or s.equipment_key = lower(btrim(source.equipment_id))
        )
    ) then
      raise exception
        'The technician or equipment already has a booking at this time.'
        using errcode = 'PT409';
    end if;

    n := nextval('public.work_order_number_seq'::regclass);

    order_id := 'WO-' || case
      when n < 1000 then lpad(n::text,3,'0')
      else n::text
    end;

    insert into public.work_orders(
      id,source_report_id,preventive_task,technician_id,
      priority,estimated_minutes,blocks,assigned_by,assigned_by_id
    )
    values(
      order_id,
      source.id,
      jsonb_build_object(
        'sourceReportId',source.id,
        'equipmentId',source.equipment_id,
        'category',source.category,
        'building',source.building,
        'room',source.room,
        'task',clean_task
      ),
      p_technician_id,
      'low',
      p_minutes,
      blocks,
      actor.email,
      actor.id
    )
    returning * into job;

    insert into app_private.repair_slots(
      work_order_id,technician_id,equipment_key,slot_start
    )
    select
      job.id,
      job.technician_id,
      lower(btrim(source.equipment_id)),
      slot
    from generate_series(
      p_start,
      p_start + (p_minutes - 15) * interval '1 minute',
      interval '15 minutes'
    ) slot;

    insert into app_private.preventive_receipts
    values(actor.id,p_request_id,payload,job.id);
  end if;

  return jsonb_build_object(
    'request_id',p_request_id,
    'work_order',to_jsonb(job),
    'report',null
  );
end $$;

create or replace function app_private.preventive_action(
  p_id text,
  p_action text,
  p_data jsonb,
  p_version integer,
  p_request uuid
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$
declare
  actor public.app_users%rowtype;
  job public.work_orders%rowtype;
  receipt app_private.preventive_receipts%rowtype;
  payload jsonb;
  note text := btrim(coalesce(p_data->>'note',''));
  title text;
  detail text;
  next_status text;
  submission jsonb;
  photo_path text;
  approved boolean;
  event_at timestamptz;
begin
  select u.* into actor
  from public.app_users u
  where u.id = auth.uid()
    and u.role = case
      when p_action = 'inspect' then 'management'
      else 'technician'
    end;

  if not found then
    raise exception 'The correct staff account is required.'
      using errcode = '42501';
  end if;

  if p_request is null
      or p_version is null or p_version < 1
      or jsonb_typeof(p_data) is distinct from 'object'
      or p_action is null
      or p_action not in (
        'start','progress','hold','resume',
        'overrun','complete','inspect'
      )
      or p_id is null
      or length(btrim(p_id)) not between 1 and 100 then
    raise exception 'Invalid maintenance update.'
      using errcode = '22023';
  end if;

  payload := jsonb_build_object(
    'action',p_action,
    'id',p_id,
    'data',p_data,
    'version',p_version
  );

  perform pg_advisory_xact_lock(
    hashtextextended(
      'myrepair:preventive-action:' ||
      actor.id::text || ':' || p_request::text,
      0
    )
  );

  select w.* into job
  from public.work_orders w
  where w.id = p_id and w.preventive_task is not null
  for update;

  if not found
      or (
        p_action <> 'inspect'
        and job.technician_id is distinct from actor.technician_id
      ) then
    raise exception
      'Only the assigned technician or inspecting coordinator can update this job.'
      using errcode = '42501';
  end if;

  select r.* into receipt
  from app_private.preventive_receipts r
  where r.actor_id = actor.id and r.request_id = p_request;

  if found then
    if receipt.payload is distinct from payload then
      raise exception 'This reference belongs to different details.'
        using errcode = '22023';
    end if;

    return jsonb_build_object(
      'request_id',p_request,
      'work_order',to_jsonb(job),
      'report',null
    );
  end if;

  if job.version <> p_version then
    raise exception 'The job changed. Refresh it before retrying.'
      using errcode = 'PT409';
  end if;

  event_at := clock_timestamp();
  next_status := job.status;

  if p_action = 'complete' then
    photo_path := p_data->>'photo';

    if job.status <> 'inProgress' then
      raise exception 'Start or resume work before submitting.'
        using errcode = 'PT409';
    end if;

    if length(note) not between 1 and 1000
        or p_data->>'tested' is distinct from 'true'
        or photo_path is null
        or photo_path not in (
          actor.id::text || '/' || job.id || '/' || p_request::text || '.png',
          actor.id::text || '/' || job.id || '/' || p_request::text || '.jpg'
        )
        or not exists (
          select 1 from storage.objects o
          where o.bucket_id = 'repair-completion-photos'
            and o.name = photo_path
            and o.owner_id = actor.id::text
            and o.metadata->>'mimetype' = case
              when right(photo_path,4) = '.png' then 'image/png'
              else 'image/jpeg'
            end
            and case
              when o.metadata->>'size' ~ '^[0-9]+$'
              then (o.metadata->>'size')::numeric
              else 0
            end between 1 and 5242880
        ) then
      raise exception
        'Enter a note, upload a JPG or PNG up to 5 MB and confirm testing.'
        using errcode = '22023';
    end if;

    update public.work_orders w
    set
      status = 'pendingVerification',
      submissions = w.submissions || jsonb_build_array(
        jsonb_build_object(
          'number',jsonb_array_length(w.submissions)+1,
          'requestId',p_request,
          'repairNote',note,
          'completionPhotoPath',photo_path,
          'equipmentTested',true,
          'submittedBy',actor.email,
          'submittedAt',event_at
        )
      )
    where w.id = job.id
    returning w.* into job;

  elsif p_action = 'inspect' then
    submission :=
      job.submissions->(jsonb_array_length(job.submissions)-1);

    if job.status <> 'pendingVerification'
        or submission is null
        or submission->>'number' is distinct from p_data->>'number'
        or exists (
          select 1 from jsonb_array_elements(job.inspections) x
          where x->>'submissionNumber' = p_data->>'number'
        ) then
      raise exception
        'The completion changed or was already inspected.'
        using errcode = 'PT409';
    end if;

    if length(note) not between 1 and 1000
        or p_data->>'decision' is null
        or p_data->>'decision' not in ('approved','reworkRequired')
        or jsonb_typeof(p_data->'equipment') is distinct from 'boolean'
        or jsonb_typeof(p_data->'working') is distinct from 'boolean'
        or jsonb_typeof(p_data->'photo') is distinct from 'boolean' then
      raise exception 'Enter valid inspection checks and a note.'
        using errcode = '22023';
    end if;

    approved := p_data->>'decision' = 'approved';
    photo_path := submission->>'completionPhotoPath';

    if approved and (
      p_data->>'equipment' <> 'true'
      or p_data->>'working' <> 'true'
      or p_data->>'photo' <> 'true'
      or submission->>'equipmentTested' is distinct from 'true'
      or photo_path is null
      or not exists (
        select 1 from storage.objects o
        where o.bucket_id = 'repair-completion-photos'
          and o.name = photo_path
          and o.metadata->>'mimetype' in ('image/jpeg','image/png')
          and case
            when o.metadata->>'size' ~ '^[0-9]+$'
            then (o.metadata->>'size')::numeric
            else 0
          end between 1 and 5242880
      )
    ) then
      raise exception
        'Confirm equipment, working test and completion photo before approval.'
        using errcode = '22023';
    end if;

    update public.work_orders w
    set
      status = case
        when approved then 'resolved'
        else 'returnedForRework'
      end,
      inspections = w.inspections || jsonb_build_array(
        jsonb_build_object(
          'requestId',p_request,
          'submissionNumber',(p_data->>'number')::integer,
          'decision',p_data->>'decision',
          'note',note,
          'correctEquipmentChecked',(p_data->>'equipment')::boolean,
          'workingTestPassed',(p_data->>'working')::boolean,
          'photoReviewed',(p_data->>'photo')::boolean,
          'inspectedBy',actor.email,
          'inspectedAt',event_at
        )
      )
    where w.id = job.id
    returning w.* into job;

    if approved then
      delete from app_private.repair_slots s
      where s.work_order_id = job.id;
    end if;

  else
    if (
      p_action = 'start' and note <> ''
    ) or (
      p_action <> 'start' and length(note) not between 1 and 1000
    ) then
      raise exception 'Enter a note of 1-1000 characters.'
        using errcode = '22023';
    end if;

    if p_action = 'start' then
      if job.status not in ('assigned','returnedForRework') then
        raise exception 'This job cannot be started.'
          using errcode = 'PT409';
      end if;

      next_status := 'inProgress';
      title := case
        when job.status = 'assigned' then 'Work started'
        else 'Repair restarted'
      end;
      detail := actor.display_name || ' started the maintenance task.';

    elsif p_action = 'resume' then
      if job.status <> 'onHold' then
        raise exception 'Only a job on hold can be resumed.'
          using errcode = 'PT409';
      end if;

      next_status := 'inProgress';
      title := 'Work resumed';
      detail := note;

    else
      if job.status <> 'inProgress' then
        raise exception
          'Start or resume work before saving this update.'
          using errcode = 'PT409';
      end if;

      if p_action = 'hold' then
        next_status := 'onHold';
        title := 'Work put on hold';
      elsif p_action = 'overrun' then
        title := 'Repair overrun reported';
      else
        title := actor.display_name || ' updated repair progress';
      end if;

      detail := note;
    end if;

    update public.work_orders w
    set
      status = next_status,
      progress_updates = w.progress_updates || jsonb_build_array(
        jsonb_build_object(
          'title',title,
          'detail',detail,
          'at',event_at,
          'action',p_action,
          'author_email',actor.email
        )
      )
    where w.id = job.id
    returning w.* into job;
  end if;

  insert into app_private.preventive_receipts
  values(actor.id,p_request,payload,job.id);

  return jsonb_build_object(
    'request_id',p_request,
    'work_order',to_jsonb(job),
    'report',null
  );
end $$;

create or replace function app_private.preview_preventive_reschedule(
  p_id text,
  p_start timestamptz
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$
declare
  job public.work_orders%rowtype;
  blocks jsonb;
begin
  if app_private.current_app_role() is distinct from 'management' then
    raise exception 'Coordinator access is required.'
      using errcode = '42501';
  end if;

  select w.* into job
  from public.work_orders w
  where w.id = p_id and w.preventive_task is not null;

  if not found then
    raise exception 'Work order not found.'
      using errcode = 'PT404';
  end if;

  if job.status <> 'assigned' then
    raise exception 'Only an assigned job can be rescheduled.'
      using errcode = 'PT409';
  end if;

  blocks := app_private.preventive_block(
    p_start,job.estimated_minutes
  );

  if p_start = (job.blocks->0->>'start')::timestamptz then
    raise exception 'Choose a different time.'
      using errcode = '22023';
  end if;

  if exists (
    select 1
    from app_private.repair_slots s
    join public.work_orders w on w.id = s.work_order_id
    where w.status <> 'resolved'
      and w.id <> job.id
      and s.slot_start >= p_start
      and s.slot_start <
        p_start + job.estimated_minutes * interval '1 minute'
      and (
        s.technician_id = job.technician_id
        or s.equipment_key =
          lower(btrim(job.preventive_task->>'equipmentId'))
      )
  ) then
    raise exception
      'The technician or equipment already has a booking at this time.'
      using errcode = 'PT409';
  end if;

  return jsonb_build_object(
    'work_order_id',job.id,
    'work_order_version',job.version,
    'report_id',null,
    'report_version',0,
    'preventive',true,
    'technician_id',job.technician_id,
    'estimated_minutes',job.estimated_minutes,
    'requested_start',p_start,
    'previous_blocks',job.blocks,
    'blocks',blocks,
    'time_zone','Asia/Kuala_Lumpur'
  );
end $$;

create or replace function app_private.confirm_preventive_reschedule(
  p_request uuid,
  p_plan jsonb,
  p_reason text
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$
declare
  actor public.app_users%rowtype;
  job public.work_orders%rowtype;
  receipt app_private.reschedule_receipts%rowtype;
  fresh jsonb;
  result jsonb;
  reason text := btrim(coalesce(p_reason,''));
begin
  select u.* into actor
  from public.app_users u
  where u.id = auth.uid() and u.role = 'management';

  if not found then
    raise exception 'Coordinator access is required.'
      using errcode = '42501';
  end if;

  if p_request is null
      or jsonb_typeof(p_plan) is distinct from 'object'
      or length(reason) not between 1 and 500 then
    raise exception
      'Preview the new time and enter a reason of 1-500 characters.'
      using errcode = '22023';
  end if;

  perform pg_advisory_xact_lock(
    hashtextextended('myrepair:assignment-confirm',0)
  );

  select r.* into receipt
  from app_private.reschedule_receipts r
  where r.actor_id = actor.id and r.request_id = p_request;

  if found then
    if receipt.plan is distinct from p_plan
        or receipt.reason is distinct from reason then
      raise exception 'This reference belongs to another update.'
        using errcode = '22023';
    end if;

    return receipt.result;
  end if;

  select w.* into job
  from public.work_orders w
  where w.id = p_plan->>'work_order_id'
    and w.preventive_task is not null
  for update;

  if not found then
    raise exception 'Work order not found.'
      using errcode = 'PT404';
  end if;

  fresh := app_private.preview_preventive_reschedule(
    job.id,(p_plan->>'requested_start')::timestamptz
  );

  if fresh is distinct from p_plan then
    raise exception 'The job or bookings changed. Preview again.'
      using errcode = 'PT409';
  end if;

  delete from app_private.repair_slots s
  using public.work_orders w
  where s.work_order_id = w.id
    and (w.id = job.id or w.status = 'resolved');

  insert into app_private.repair_slots(
    work_order_id,technician_id,equipment_key,slot_start
  )
  select
    job.id,
    job.technician_id,
    lower(btrim(job.preventive_task->>'equipmentId')),
    slot
  from generate_series(
    (fresh->>'requested_start')::timestamptz,
    (fresh->>'requested_start')::timestamptz
      + (job.estimated_minutes-15)*interval '1 minute',
    interval '15 minutes'
  ) slot;

  update public.work_orders w
  set
    blocks = fresh->'blocks',
    schedule_changes = w.schedule_changes || jsonb_build_array(
      jsonb_build_object(
        'requestId',p_request,
        'previousBlocks',w.blocks,
        'newBlocks',fresh->'blocks',
        'reason',reason,
        'changedBy',actor.email,
        'changedAt',clock_timestamp()
      )
    )
  where w.id = job.id
  returning w.* into job;

  result := jsonb_build_object(
    'request_id',p_request,
    'work_order',to_jsonb(job),
    'report',null
  );

  insert into app_private.reschedule_receipts(
    actor_id,request_id,plan,reason,result
  )
  values(actor.id,p_request,p_plan,reason,result);

  return result;
end $$;

-- Preserve the existing corrective-repair functions.

do $$ begin
  if to_regprocedure(
    'app_private.corrective_progress(text,text,text,integer,uuid)'
  ) is null then
    alter function public.update_technician_progress(
      text,text,text,integer,uuid
    ) set schema app_private;

    alter function app_private.update_technician_progress(
      text,text,text,integer,uuid
    ) rename to corrective_progress;
  end if;
end $$;

revoke all on function app_private.corrective_progress(
  text,text,text,integer,uuid
) from public, anon, authenticated;

create or replace function public.update_technician_progress(
  p_work_order_id text,
  p_action text,
  p_note text,
  p_expected_version integer,
  p_request_id uuid
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$ begin
  if exists (
    select 1 from public.work_orders w
    where w.id = btrim(p_work_order_id)
      and w.preventive_task is not null
  ) then
    return app_private.preventive_action(
      btrim(p_work_order_id),
      lower(btrim(p_action)),
      jsonb_build_object('note',btrim(coalesce(p_note,''))),
      p_expected_version,
      p_request_id
    );
  end if;

  return app_private.corrective_progress(
    p_work_order_id,p_action,p_note,p_expected_version,p_request_id
  );
end $$;

revoke all on function public.update_technician_progress(
  text,text,text,integer,uuid
) from public, anon, authenticated;

grant execute on function public.update_technician_progress(
  text,text,text,integer,uuid
) to authenticated;

do $$ begin
  if to_regprocedure(
    'app_private.corrective_completion(text,text,text,boolean,integer,uuid)'
  ) is null then
    alter function public.submit_repair_completion(
      text,text,text,boolean,integer,uuid
    ) set schema app_private;

    alter function app_private.submit_repair_completion(
      text,text,text,boolean,integer,uuid
    ) rename to corrective_completion;
  end if;
end $$;

revoke all on function app_private.corrective_completion(
  text,text,text,boolean,integer,uuid
) from public, anon, authenticated;

create or replace function public.submit_repair_completion(
  p_work_order_id text,
  p_repair_note text,
  p_photo_path text,
  p_equipment_tested boolean,
  p_expected_version integer,
  p_request_id uuid
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$ begin
  if exists (
    select 1 from public.work_orders w
    where w.id = btrim(p_work_order_id)
      and w.preventive_task is not null
  ) then
    return app_private.preventive_action(
      btrim(p_work_order_id),
      'complete',
      jsonb_build_object(
        'note',btrim(coalesce(p_repair_note,'')),
        'photo',p_photo_path,
        'tested',p_equipment_tested
      ),
      p_expected_version,
      p_request_id
    );
  end if;

  return app_private.corrective_completion(
    p_work_order_id,p_repair_note,p_photo_path,
    p_equipment_tested,p_expected_version,p_request_id
  );
end $$;

revoke all on function public.submit_repair_completion(
  text,text,text,boolean,integer,uuid
) from public, anon, authenticated;

grant execute on function public.submit_repair_completion(
  text,text,text,boolean,integer,uuid
) to authenticated;

do $$ begin
  if to_regprocedure(
    'app_private.corrective_inspection(text,integer,text,text,boolean,boolean,boolean,integer,uuid)'
  ) is null then
    alter function public.inspect_repair_completion(
      text,integer,text,text,boolean,boolean,boolean,integer,uuid
    ) set schema app_private;

    alter function app_private.inspect_repair_completion(
      text,integer,text,text,boolean,boolean,boolean,integer,uuid
    ) rename to corrective_inspection;
  end if;
end $$;

revoke all on function app_private.corrective_inspection(
  text,integer,text,text,boolean,boolean,boolean,integer,uuid
) from public, anon, authenticated;

create or replace function public.inspect_repair_completion(
  p_work_order_id text,
  p_submission_number integer,
  p_decision text,
  p_note text,
  p_correct_equipment_checked boolean,
  p_working_test_passed boolean,
  p_photo_reviewed boolean,
  p_expected_version integer,
  p_request_id uuid
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$ begin
  if exists (
    select 1 from public.work_orders w
    where w.id = btrim(p_work_order_id)
      and w.preventive_task is not null
  ) then
    return app_private.preventive_action(
      btrim(p_work_order_id),
      'inspect',
      jsonb_build_object(
        'number',p_submission_number,
        'decision',p_decision,
        'note',btrim(coalesce(p_note,'')),
        'equipment',p_correct_equipment_checked,
        'working',p_working_test_passed,
        'photo',p_photo_reviewed
      ),
      p_expected_version,
      p_request_id
    );
  end if;

  return app_private.corrective_inspection(
    p_work_order_id,p_submission_number,p_decision,p_note,
    p_correct_equipment_checked,p_working_test_passed,
    p_photo_reviewed,p_expected_version,p_request_id
  );
end $$;

revoke all on function public.inspect_repair_completion(
  text,integer,text,text,boolean,boolean,boolean,integer,uuid
) from public, anon, authenticated;

grant execute on function public.inspect_repair_completion(
  text,integer,text,text,boolean,boolean,boolean,integer,uuid
) to authenticated;

do $$ begin
  if to_regprocedure(
    'app_private.corrective_reschedule_preview(text,timestamptz)'
  ) is null then
    alter function public.preview_work_order_reschedule(
      text,timestamptz
    ) set schema app_private;

    alter function app_private.preview_work_order_reschedule(
      text,timestamptz
    ) rename to corrective_reschedule_preview;
  end if;
end $$;

revoke all on function app_private.corrective_reschedule_preview(
  text,timestamptz
) from public, anon, authenticated;

create or replace function public.preview_work_order_reschedule(
  p_work_order_id text,
  p_start timestamptz
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$ begin
  if exists (
    select 1 from public.work_orders w
    where w.id = btrim(p_work_order_id)
      and w.preventive_task is not null
  ) then
    return app_private.preview_preventive_reschedule(
      p_work_order_id,p_start
    );
  end if;

  return app_private.corrective_reschedule_preview(
    p_work_order_id,p_start
  );
end $$;

revoke all on function public.preview_work_order_reschedule(
  text,timestamptz
) from public, anon, authenticated;

grant execute on function public.preview_work_order_reschedule(
  text,timestamptz
) to authenticated;

do $$ begin
  if to_regprocedure(
    'app_private.corrective_reschedule_confirm(uuid,jsonb,text)'
  ) is null then
    alter function public.confirm_work_order_reschedule(
      uuid,jsonb,text
    ) set schema app_private;

    alter function app_private.confirm_work_order_reschedule(
      uuid,jsonb,text
    ) rename to corrective_reschedule_confirm;
  end if;
end $$;

revoke all on function app_private.corrective_reschedule_confirm(
  uuid,jsonb,text
) from public, anon, authenticated;

create or replace function public.confirm_work_order_reschedule(
  p_request_id uuid,
  p_plan jsonb,
  p_reason text
)
returns jsonb language plpgsql security definer
set search_path = '' set timezone = 'UTC'
as $$ begin
  if exists (
    select 1 from public.work_orders w
    where w.id = p_plan->>'work_order_id'
      and w.preventive_task is not null
  ) then
    return app_private.confirm_preventive_reschedule(
      p_request_id,p_plan,p_reason
    );
  end if;

  return app_private.corrective_reschedule_confirm(
    p_request_id,p_plan,p_reason
  );
end $$;

revoke all on function public.confirm_work_order_reschedule(
  uuid,jsonb,text
) from public, anon, authenticated;

grant execute on function public.confirm_work_order_reschedule(
  uuid,jsonb,text
) to authenticated;

revoke all on function
  app_private.preventive_block(timestamptz,integer),
  app_private.preventive_action(text,text,jsonb,integer,uuid),
  app_private.preview_preventive_reschedule(text,timestamptz),
  app_private.confirm_preventive_reschedule(uuid,jsonb,text)
from public, anon, authenticated;

revoke all on function public.create_preventive_job(
  uuid,text,text,text,timestamptz,integer
) from public, anon, authenticated;

grant execute on function public.create_preventive_job(
  uuid,text,text,text,timestamptz,integer
) to authenticated;

notify pgrst, 'reload schema';

commit;