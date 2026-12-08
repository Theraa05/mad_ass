begin;

insert into storage.buckets (
  id, name, public, file_size_limit, allowed_mime_types
)
values (
  'repair-completion-photos',
  'repair-completion-photos',
  false,
  5242880,
  array['image/jpeg', 'image/png']
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists completion_photos_insert on storage.objects;

create policy completion_photos_insert
on storage.objects
for insert to authenticated
with check (
  bucket_id = 'repair-completion-photos'
  and owner_id = (select auth.uid())::text
  and split_part(name, '/', 1) = (select auth.uid())::text
  and exists (
    select 1
    from public.work_orders w
    where w.id = split_part(storage.objects.name, '/', 2)
      and w.technician_id = (
        select app_private.current_technician_id()
      )
      and w.status = 'inProgress'
  )
);

drop policy if exists completion_photos_read on storage.objects;

create policy completion_photos_read
on storage.objects
for select to authenticated
using (
  bucket_id = 'repair-completion-photos'
  and (
    (
      owner_id = (select auth.uid())::text
      and split_part(name, '/', 1) = (select auth.uid())::text
    )
    or exists (
      select 1
      from public.work_orders w,
        lateral jsonb_array_elements(w.submissions) s
      where s->>'completionPhotoPath' = storage.objects.name
    )
  )
);

create table if not exists app_private.repair_completion_receipts (
  actor_id uuid not null references public.app_users(id),
  request_id uuid not null,
  work_order_id text not null references public.work_orders(id),
  repair_note text not null,
  photo_path text not null,
  expected_version integer not null,
  created_at timestamptz not null default now(),
  primary key (actor_id, request_id)
);

alter table app_private.repair_completion_receipts
enable row level security;

revoke all on app_private.repair_completion_receipts
from public, anon, authenticated;

create or replace function public.submit_repair_completion(
  p_work_order_id text,
  p_repair_note text,
  p_photo_path text,
  p_equipment_tested boolean,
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
  receipt app_private.repair_completion_receipts%rowtype;

  clean_id text := btrim(coalesce(p_work_order_id, ''));
  clean_note text := btrim(coalesce(p_repair_note, ''));
  clean_path text := btrim(coalesce(p_photo_path, ''));

  path_prefix text;
  submitted_at timestamptz;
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
      or length(clean_note) not between 1 and 1000
      or p_equipment_tested is distinct from true
      or p_request_id is null
      or p_expected_version is null
      or p_expected_version < 1 then
    raise exception
      'Enter a repair note, attach a photo and confirm equipment testing.'
      using errcode = '22023';
  end if;

  path_prefix :=
    caller_id::text || '/' ||
    clean_id || '/' ||
    p_request_id::text;

  if clean_path not in (
    path_prefix || '.png',
    path_prefix || '.jpg'
  ) then
    raise exception
      'The completion photo does not belong to this submission.'
      using errcode = '22023';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      'myrepair:completion:' ||
      caller_id::text || ':' ||
      p_request_id::text,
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
      'Only the assigned technician can complete this job.'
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
      'This job is no longer linked to the correct report.'
      using errcode = 'PT409';
  end if;

  select a.*
  into receipt
  from app_private.repair_completion_receipts a
  where a.actor_id = caller_id
    and a.request_id = p_request_id;

  if found then
    if row(
      receipt.work_order_id,
      receipt.repair_note,
      receipt.photo_path,
      receipt.expected_version
    ) is distinct from row(
      clean_id,
      clean_note,
      clean_path,
      p_expected_version
    ) then
      raise exception
        'This submission reference belongs to different details.'
        using errcode = '22023';
    end if;

    return jsonb_build_object(
      'request_id', p_request_id,
      'work_order', to_jsonb(job),
      'report', to_jsonb(report)
    );
  end if;

  if job.version <> p_expected_version
      or job.status <> 'inProgress'
      or report.status <> 'inProgress' then
    raise exception
      'The job changed. Refresh it before submitting the repair.'
      using errcode = 'PT409';
  end if;

  if not exists (
    select 1
    from storage.objects o
    where o.bucket_id = 'repair-completion-photos'
      and o.name = clean_path
      and o.owner_id = caller_id::text
      and o.metadata->>'mimetype' = case
        when right(clean_path, 4) = '.png'
          then 'image/png'
        else 'image/jpeg'
      end
      and case
        when o.metadata->>'size' ~ '^[0-9]+$'
          then (o.metadata->>'size')::numeric
        else 0
      end between 1 and 5242880
  ) then
    raise exception
      'Upload a valid JPG or PNG completion photo, up to 5 MB.'
      using errcode = '22023';
  end if;

  submitted_at := pg_catalog.clock_timestamp();

  update public.work_orders w
  set status = 'pendingVerification',
      submissions = w.submissions || jsonb_build_array(
        jsonb_build_object(
          'number', jsonb_array_length(w.submissions) + 1,
          'requestId', p_request_id,
          'repairNote', clean_note,
          'completionPhotoPath', clean_path,
          'equipmentTested', true,
          'submittedBy', actor.email,
          'submittedAt', submitted_at
        )
      )
  where w.id = job.id
  returning w.* into job;

  update public.reports r
  set status = 'pendingVerification'
  where r.id = report.id
  returning r.* into report;

  insert into app_private.repair_completion_receipts (
    actor_id,
    request_id,
    work_order_id,
    repair_note,
    photo_path,
    expected_version
  )
  values (
    caller_id,
    p_request_id,
    clean_id,
    clean_note,
    clean_path,
    p_expected_version
  );

  return jsonb_build_object(
    'request_id', p_request_id,
    'work_order', to_jsonb(job),
    'report', to_jsonb(report)
  );
end;
$$;

revoke all on function public.submit_repair_completion(
  text, text, text, boolean, integer, uuid
) from public, anon, authenticated;

grant execute on function public.submit_repair_completion(
  text, text, text, boolean, integer, uuid
) to authenticated;

notify pgrst, 'reload schema';

commit;

select 'Repair completion ready' as result;