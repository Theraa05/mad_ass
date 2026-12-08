begin;

create table if not exists app_private.technician_action_receipts (
  actor_id uuid not null references public.app_users(id),
  request_id uuid not null,
  work_order_id text not null references public.work_orders(id),
  action text not null check (
    action in ('start', 'progress', 'hold', 'resume', 'overrun')
  ),
  note text not null,
  expected_version integer not null check (expected_version > 0),
  created_at timestamptz not null default now(),
  primary key (actor_id, request_id)
);

alter table app_private.technician_action_receipts
enable row level security;

revoke all on app_private.technician_action_receipts
from public, anon, authenticated;

create or replace function public.update_technician_progress(
  p_work_order_id text,
  p_action text,
  p_note text,
  p_expected_version integer,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
set timezone = 'UTC'
as $$
declare
  caller_id uuid := auth.uid();
  actor public.app_users%rowtype;
  job public.work_orders%rowtype;
  report public.reports%rowtype;
  receipt app_private.technician_action_receipts%rowtype;

  clean_id text := btrim(coalesce(p_work_order_id, ''));
  clean_action text := lower(btrim(coalesce(p_action, '')));
  clean_note text := btrim(coalesce(p_note, ''));

  new_status text;
  event_title text;
  event_detail text;
  event_at timestamptz;
begin
  select u.*
  into actor
  from public.app_users u
  where u.id = caller_id
    and u.role = 'technician';

  if not found then
    raise exception 'Technician access is required.'
      using errcode = '42501';
  end if;

  if length(clean_id) not between 1 and 100
      or clean_action not in (
        'start', 'progress', 'hold', 'resume', 'overrun'
      )
      or p_request_id is null
      or p_expected_version is null
      or p_expected_version < 1
      or (clean_action = 'start' and clean_note <> '')
      or (
        clean_action <> 'start'
        and length(clean_note) not between 1 and 1000
      ) then
    raise exception
      'Choose a valid action and enter a note of 1-1000 characters.'
      using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      'myrepair:technician-action:'
        || caller_id::text || ':' || p_request_id::text,
      0
    )
  );

  select w.*
  into job
  from public.work_orders w
  where w.id = clean_id
    and w.technician_id = actor.technician_id
  for update;

  if not found then
    raise exception
      'Only the assigned technician can update this job.'
      using errcode = '42501';
  end if;

  select r.*
  into report
  from public.reports r
  where r.id = job.report_id
    and r.work_order_id = job.id
    and r.assigned_technician_id = job.technician_id
  for update;

  if not found then
    raise exception
      'The job is no longer linked to the correct report.'
      using errcode = 'PT409';
  end if;

  select a.*
  into receipt
  from app_private.technician_action_receipts a
  where a.actor_id = caller_id
    and a.request_id = p_request_id;

  if found then
    if row(
      receipt.work_order_id,
      receipt.action,
      receipt.note,
      receipt.expected_version
    ) is distinct from row(
      clean_id,
      clean_action,
      clean_note,
      p_expected_version
    ) then
      raise exception
        'This update reference belongs to different details.'
        using errcode = '22023';
    end if;

    return jsonb_build_object(
      'request_id', p_request_id,
      'work_order', to_jsonb(job),
      'report', to_jsonb(report)
    );
  end if;

  if job.version <> p_expected_version then
    raise exception
      'The job changed. Refresh and check its latest status before retrying.'
      using errcode = 'PT409';
  end if;

  new_status := job.status;

  if clean_action = 'start' then
    if not (
      (job.status = 'assigned' and report.status = 'assigned')
      or (
        job.status = 'returnedForRework'
        and report.status = 'returnedForRework'
      )
    ) then
      raise exception
        'This job cannot be started in its current status.'
        using errcode = 'PT409';
    end if;

    new_status := 'inProgress';

    event_title := case
      when job.status = 'returnedForRework'
        then 'Repair restarted'
      else 'Work started'
    end;

    event_detail := actor.display_name || case
      when job.status = 'returnedForRework'
        then ' continued the repair after rework was requested.'
      else ' started the repair.'
    end;

  elsif clean_action = 'resume' then
    if job.status <> 'onHold'
        or report.status <> 'inProgress' then
      raise exception
        'Only a job on hold can be resumed.'
        using errcode = 'PT409';
    end if;

    new_status := 'inProgress';
    event_title := 'Work resumed';
    event_detail := clean_note;

  else
    if job.status <> 'inProgress'
        or report.status <> 'inProgress' then
      raise exception
        'Start or resume work before saving this update.'
        using errcode = 'PT409';
    end if;

    if clean_action = 'hold' then
      new_status := 'onHold';
      event_title := 'Work put on hold';

    elsif clean_action = 'overrun' then
      event_title := 'Repair overrun reported';

    else
      event_title :=
        actor.display_name || ' updated repair progress';
    end if;

    event_detail := clean_note;
  end if;

  event_at := pg_catalog.clock_timestamp();

  update public.work_orders w
  set status = new_status,
      progress_updates = w.progress_updates
        || jsonb_build_array(
          jsonb_build_object(
            'title', event_title,
            'detail', event_detail,
            'at', event_at,
            'action', clean_action,
            'author_email', actor.email
          )
        )
  where w.id = job.id
  returning w.* into job;

  update public.reports r
  set status = 'inProgress'
  where r.id = report.id
  returning r.* into report;

  insert into app_private.technician_action_receipts (
    actor_id,
    request_id,
    work_order_id,
    action,
    note,
    expected_version
  )
  values (
    caller_id,
    p_request_id,
    clean_id,
    clean_action,
    clean_note,
    p_expected_version
  );

  return jsonb_build_object(
    'request_id', p_request_id,
    'work_order', to_jsonb(job),
    'report', to_jsonb(report)
  );
end;
$$;

revoke all on function public.update_technician_progress(
  text, text, text, integer, uuid
)
from public, anon, authenticated;

grant execute on function public.update_technician_progress(
  text, text, text, integer, uuid
)
to authenticated;

notify pgrst, 'reload schema';

commit;

select 'Technician progress actions ready' as result;