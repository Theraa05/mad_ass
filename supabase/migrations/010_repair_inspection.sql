begin;

create table if not exists app_private.repair_inspection_receipts (
  actor_id uuid not null references public.app_users(id),
  request_id uuid not null,
  work_order_id text not null references public.work_orders(id),
  submission_number integer not null,
  decision text not null,
  note text not null,
  equipment_checked boolean not null,
  working_passed boolean not null,
  photo_reviewed boolean not null,
  expected_version integer not null,
  created_at timestamptz not null default now(),
  primary key (actor_id, request_id),
  unique (work_order_id, submission_number)
);

alter table app_private.repair_inspection_receipts
enable row level security;

revoke all on app_private.repair_inspection_receipts
from public, anon, authenticated;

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
  receipt app_private.repair_inspection_receipts%rowtype;

  clean_id text := btrim(coalesce(p_work_order_id, ''));
  clean_decision text := btrim(coalesce(p_decision, ''));
  clean_note text := btrim(coalesce(p_note, ''));

  submission jsonb;
  photo_path text;
  approved boolean;
  inspected_at timestamptz;
begin
  select u.*
  into actor
  from public.app_users u
  where u.id = caller_id
    and u.role = 'management';

  if not found then
    raise exception 'Coordinator access is required.'
      using errcode = '42501';
  end if;

  if length(clean_id) not between 1 and 100
      or clean_decision not in ('approved', 'reworkRequired')
      or length(clean_note) not between 1 and 1000
      or p_submission_number is null
      or p_submission_number < 1
      or p_expected_version is null
      or p_expected_version < 1
      or p_request_id is null
      or p_correct_equipment_checked is null
      or p_working_test_passed is null
      or p_photo_reviewed is null then
    raise exception
      'Choose a valid inspection and enter a note of 1-1000 characters.'
      using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      'myrepair:inspection:' ||
      caller_id::text || ':' ||
      p_request_id::text,
      0
    )
  );

  select w.*
  into job
  from public.work_orders w
  where w.id = clean_id
  for update;

  if not found then
    raise exception 'Work order not found.'
      using errcode = 'PT404';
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
      'The work order is no longer linked to its report.'
      using errcode = 'PT409';
  end if;

  select a.*
  into receipt
  from app_private.repair_inspection_receipts a
  where a.actor_id = caller_id
    and a.request_id = p_request_id;

  if found then
    if row(
      receipt.work_order_id,
      receipt.submission_number,
      receipt.decision,
      receipt.note,
      receipt.equipment_checked,
      receipt.working_passed,
      receipt.photo_reviewed,
      receipt.expected_version
    ) is distinct from row(
      clean_id,
      p_submission_number,
      clean_decision,
      clean_note,
      p_correct_equipment_checked,
      p_working_test_passed,
      p_photo_reviewed,
      p_expected_version
    ) then
      raise exception
        'This inspection reference belongs to different details.'
        using errcode = '22023';
    end if;

    return jsonb_build_object(
      'request_id', p_request_id,
      'work_order', to_jsonb(job),
      'report', to_jsonb(report)
    );
  end if;

  submission :=
    job.submissions->(jsonb_array_length(job.submissions) - 1);

  if job.version <> p_expected_version
      or job.status <> 'pendingVerification'
      or report.status <> 'pendingVerification'
      or submission is null
      or submission->>'number'
        is distinct from p_submission_number::text
      or exists (
        select 1
        from jsonb_array_elements(job.inspections) x
        where x->>'submissionNumber' =
          p_submission_number::text
      ) then
    raise exception
      'The completion changed or was already inspected. Reopen the inspection.'
      using errcode = 'PT409';
  end if;

  approved := clean_decision = 'approved';

  if approved and (
    submission->>'equipmentTested' is distinct from 'true'
    or not p_correct_equipment_checked
    or not p_working_test_passed
    or not p_photo_reviewed
  ) then
    raise exception
      'Confirm equipment, working test and completion photo before approval.'
      using errcode = '22023';
  end if;

  photo_path := nullif(
    submission->>'completionPhotoPath',
    ''
  );

  if approved and (
    photo_path is null
    or not exists (
      select 1
      from storage.objects o
      where o.bucket_id = 'repair-completion-photos'
        and o.name = photo_path
        and o.metadata->>'mimetype'
          in ('image/jpeg', 'image/png')
        and case
          when o.metadata->>'size' ~ '^[0-9]+$'
            then (o.metadata->>'size')::numeric
          else 0
        end between 1 and 5242880
    )
  ) then
    raise exception
      'The completion photo is unavailable. Return this job for rework.'
      using errcode = '22023';
  end if;

  inspected_at := pg_catalog.clock_timestamp();

  update public.work_orders w
  set status = case
        when approved then 'resolved'
        else 'returnedForRework'
      end,
      inspections = w.inspections || jsonb_build_array(
        jsonb_build_object(
          'requestId', p_request_id,
          'submissionNumber', p_submission_number,
          'decision', clean_decision,
          'note', clean_note,
          'correctEquipmentChecked',
            p_correct_equipment_checked,
          'workingTestPassed', p_working_test_passed,
          'photoReviewed', p_photo_reviewed,
          'inspectedBy', actor.email,
          'inspectedAt', inspected_at
        )
      )
  where w.id = job.id
  returning w.* into job;

  update public.reports r
  set status = case
        when approved then 'resolved'
        else 'returnedForRework'
      end,
      manager_note = case
        when approved then
          'Repair completed: ' ||
          coalesce(submission->>'repairNote', '') ||
          E'\nCoordinator inspection: ' ||
          clean_note
        else
          'Repair requires rework: ' || clean_note
      end
  where r.id = report.id
  returning r.* into report;

  if approved then
    delete from app_private.repair_slots s
    where s.work_order_id = job.id;
  end if;

  insert into app_private.repair_inspection_receipts (
    actor_id,
    request_id,
    work_order_id,
    submission_number,
    decision,
    note,
    equipment_checked,
    working_passed,
    photo_reviewed,
    expected_version
  )
  values (
    caller_id,
    p_request_id,
    clean_id,
    p_submission_number,
    clean_decision,
    clean_note,
    p_correct_equipment_checked,
    p_working_test_passed,
    p_photo_reviewed,
    p_expected_version
  );

  return jsonb_build_object(
    'request_id', p_request_id,
    'work_order', to_jsonb(job),
    'report', to_jsonb(report)
  );
end;
$$;

revoke all on function public.inspect_repair_completion(
  text, integer, text, text,
  boolean, boolean, boolean, integer, uuid
) from public, anon, authenticated;

grant execute on function public.inspect_repair_completion(
  text, integer, text, text,
  boolean, boolean, boolean, integer, uuid
) to authenticated;

notify pgrst, 'reload schema';

commit;

select 'Repair inspection ready' as result;