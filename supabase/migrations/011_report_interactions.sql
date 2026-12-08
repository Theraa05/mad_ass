begin;

create table if not exists app_private.report_interaction_receipts (
  actor_id uuid not null references public.app_users(id),
  request_id uuid not null,
  report_id text not null references public.reports(id),
  payload jsonb not null,
  created_at timestamptz not null default now(),
  primary key (actor_id, request_id)
);

alter table app_private.report_interaction_receipts
enable row level security;

revoke all on app_private.report_interaction_receipts
from public, anon, authenticated;

drop policy if exists report_photos_read on storage.objects;

create policy report_photos_read
on storage.objects
for select to authenticated
using (
  bucket_id = 'report-photos'
  and (
    (
      owner_id = (select auth.uid())::text
      and split_part(name, '/', 1) = (select auth.uid())::text
    )
    or exists (
      select 1
      from public.reports r
      where r.initial_photo_path = storage.objects.name
        or exists (
          select 1
          from jsonb_array_elements(r.clarification_messages) x
          where x->>'photoPath' = storage.objects.name
        )
        or exists (
          select 1
          from jsonb_array_elements(r.repair_feedback) x
          where x->>'photoPath' = storage.objects.name
        )
    )
  )
);

create or replace function public.apply_report_interaction(
  p_report_id text,
  p_action text,
  p_text text,
  p_request_photo boolean,
  p_outcome text,
  p_photo_path text,
  p_work_order_id text,
  p_submission_number integer,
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
  report public.reports%rowtype;
  job public.work_orders%rowtype;
  receipt app_private.report_interaction_receipts%rowtype;

  clean_id text := btrim(coalesce(p_report_id, ''));
  action_name text := btrim(coalesce(p_action, ''));
  body text := btrim(coalesce(p_text, ''));
  outcome_name text := nullif(btrim(coalesce(p_outcome, '')), '');
  photo_path text := nullif(btrim(coalesce(p_photo_path, '')), '');
  order_id text := nullif(btrim(coalesce(p_work_order_id, '')), '');

  payload jsonb;
  messages jsonb;
  feedback jsonb;
  target jsonb;
  last_submission jsonb;
  now_at timestamptz;
begin
  select u.*
  into actor
  from public.app_users u
  where u.id = caller_id;

  if not found
      or (
        action_name in ('question', 'reviewFeedback')
        and actor.role <> 'management'
      )
      or (
        action_name in ('reply', 'feedback')
        and actor.role <> 'reporter'
      ) then
    raise exception 'This account cannot perform that action.'
      using errcode = '42501';
  end if;

  if length(clean_id) not between 1 and 100
      or action_name not in (
        'question', 'reply', 'feedback', 'reviewFeedback'
      )
      or p_request_photo is null
      or p_request_id is null
      or p_expected_version is null
      or p_expected_version < 1
      or length(body) > 1000
      or (
        action_name = 'question'
        and length(body) not between 1 and 500
      )
      or (action_name = 'reply' and body = '')
      or (action_name <> 'question' and p_request_photo)
      or (
        action_name <> 'feedback'
        and outcome_name is not null
      )
      or (
        action_name in ('question', 'reviewFeedback')
        and photo_path is not null
      )
      or (
        action_name in ('question', 'reply')
        and (
          order_id is not null
          or p_submission_number is not null
        )
      )
      or (
        action_name in ('feedback', 'reviewFeedback')
        and (
          order_id is null
          or p_submission_number is null
          or p_submission_number < 1
        )
      )
      or (
        action_name = 'reviewFeedback'
        and body <> ''
      ) then
    raise exception 'Check the message, report and repair details.'
      using errcode = '22023';
  end if;

  if action_name = 'feedback' and (
    outcome_name is null
    or outcome_name not in ('works', 'stillNotWorking')
    or (outcome_name = 'stillNotWorking' and body = '')
  ) then
    raise exception
      'Choose an outcome and explain what is still not working.'
      using errcode = '22023';
  end if;

  select r.*
  into report
  from public.reports r
  where r.id = clean_id
    and (
      actor.role = 'management'
      or r.reporter_id = caller_id
    );

  if not found then
    raise exception 'This report is unavailable to this account.'
      using errcode = '42501';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(
      'myrepair:report-action:' ||
      caller_id::text || ':' ||
      p_request_id::text,
      0
    )
  );

  if action_name in ('feedback', 'reviewFeedback') then
    select w.*
    into job
    from public.work_orders w
    where w.id = order_id
      and w.report_id = clean_id
    for update;

    if not found then
      raise exception
        'The repair is no longer linked to this report.'
        using errcode = 'PT409';
    end if;
  end if;

  select r.*
  into report
  from public.reports r
  where r.id = clean_id
  for update;

  if actor.role = 'reporter'
      and report.reporter_id <> caller_id then
    raise exception 'This report is unavailable to this account.'
      using errcode = '42501';
  end if;

  payload := jsonb_build_object(
    'action', action_name,
    'text', body,
    'requestPhoto', p_request_photo,
    'outcome', outcome_name,
    'photoPath', photo_path,
    'workOrderId', order_id,
    'submissionNumber', p_submission_number,
    'expectedVersion', p_expected_version
  );

  select a.*
  into receipt
  from app_private.report_interaction_receipts a
  where a.actor_id = caller_id
    and a.request_id = p_request_id;

  if found then
    if receipt.report_id <> clean_id
        or receipt.payload <> payload then
      raise exception
        'This update reference belongs to different details.'
        using errcode = '22023';
    end if;

    return jsonb_build_object(
      'request_id', p_request_id,
      'report', to_jsonb(report)
    );
  end if;

  if action_name = 'reviewFeedback' then
    select x
    into target
    from jsonb_array_elements(report.repair_feedback) x
    where x->>'workOrderId' = order_id
      and x->>'submissionNumber' = p_submission_number::text
      and x->>'outcome' = 'stillNotWorking';

    if target is null then
      raise exception 'No feedback is awaiting review.'
        using errcode = 'PT409';
    end if;

    if target->>'reviewedAt' is not null then
      insert into app_private.report_interaction_receipts (
        actor_id, request_id, report_id, payload
      )
      values (
        caller_id, p_request_id, clean_id, payload
      );

      return jsonb_build_object(
        'request_id', p_request_id,
        'report', to_jsonb(report)
      );
    end if;
  end if;

  if report.version <> p_expected_version then
    raise exception 'The report changed. Refresh it and try again.'
      using errcode = 'PT409';
  end if;

  if photo_path is not null then
    if photo_path not in (
      caller_id::text || '/' || p_request_id::text || '.jpg',
      caller_id::text || '/' || p_request_id::text || '.png'
    )
    or not exists (
      select 1
      from storage.objects o
      where o.bucket_id = 'report-photos'
        and o.name = photo_path
        and o.owner_id = caller_id::text
        and o.metadata->>'mimetype' = case
          when right(photo_path, 4) = '.png'
            then 'image/png'
          else 'image/jpeg'
        end
        and case
          when o.metadata->>'size' ~ '^[0-9]+$'
            then (o.metadata->>'size')::numeric
          else 0
        end between 1 and 5242880
    ) then
      raise exception 'Upload a valid JPG or PNG photo, up to 5 MB.'
        using errcode = '22023';
    end if;
  end if;

  now_at := pg_catalog.clock_timestamp();
  messages := report.clarification_messages;
  feedback := report.repair_feedback;

  if action_name = 'question' then
    if report.work_order_id is not null
        or report.status not in (
          'submitted', 'underReview', 'needsInfo'
        ) then
      raise exception
        'Request information before assigning this report.'
        using errcode = 'PT409';
    end if;

    if jsonb_array_length(messages) = 0
        and report.status = 'needsInfo'
        and nullif(btrim(report.manager_note), '') is not null then
      messages := messages || jsonb_build_array(
        jsonb_build_object(
          'text', report.manager_note,
          'fromCoordinator', true,
          'photoRequested', false,
          'photo', null,
          'sentAt', null,
          'authorEmail', null
        )
      );
    end if;

    messages := messages || jsonb_build_array(
      jsonb_build_object(
        'requestId', p_request_id,
        'text', body,
        'fromCoordinator', true,
        'photoRequested', p_request_photo,
        'photo', null,
        'photoPath', null,
        'sentAt', now_at,
        'authorEmail', actor.email
      )
    );

    update public.reports r
    set status = 'needsInfo',
        clarification_messages = messages,
        manager_note = body || case
          when p_request_photo
            then E'\nPlease attach a clear equipment photo.'
          else ''
        end
    where r.id = clean_id
    returning r.* into report;

  elsif action_name = 'reply' then
    target := messages->(jsonb_array_length(messages) - 1);

    if report.status <> 'needsInfo'
        or target is null
        or target->>'fromCoordinator' is distinct from 'true' then
      raise exception 'No clarification is awaiting a reply.'
        using errcode = 'PT409';
    end if;

    if target->>'photoRequested' = 'true'
        and photo_path is null then
      raise exception 'Attach the requested photo before replying.'
        using errcode = '22023';
    end if;

    messages := messages || jsonb_build_array(
      jsonb_build_object(
        'requestId', p_request_id,
        'text', body,
        'fromCoordinator', false,
        'photoRequested', false,
        'photo', null,
        'photoPath', photo_path,
        'sentAt', now_at,
        'authorEmail', actor.email
      )
    );

    update public.reports r
    set status = 'underReview',
        clarification_messages = messages
    where r.id = clean_id
    returning r.* into report;

  elsif action_name = 'feedback' then
    last_submission :=
      job.submissions->(jsonb_array_length(job.submissions) - 1);

    if report.work_order_id is distinct from job.id
        or report.status <> 'resolved'
        or job.status <> 'resolved'
        or last_submission is null
        or last_submission->>'number'
          is distinct from p_submission_number::text
        or not exists (
          select 1
          from jsonb_array_elements(job.inspections) x
          where x->>'submissionNumber' = p_submission_number::text
            and x->>'decision' = 'approved'
        )
        or exists (
          select 1
          from jsonb_array_elements(feedback) x
          where x->>'workOrderId' = order_id
            and x->>'submissionNumber' = p_submission_number::text
        ) then
      raise exception
        'Feedback requires an approved repair and can be submitted once.'
        using errcode = 'PT409';
    end if;

    feedback := feedback || jsonb_build_array(
      jsonb_build_object(
        'requestId', p_request_id,
        'workOrderId', order_id,
        'submissionNumber', p_submission_number,
        'outcome', outcome_name,
        'comment', body,
        'photo', null,
        'photoPath', photo_path,
        'submittedBy', actor.email,
        'submittedAt', now_at,
        'reviewedBy', null,
        'reviewedAt', null
      )
    );

    update public.reports r
    set repair_feedback = feedback
    where r.id = clean_id
    returning r.* into report;

  else
    select jsonb_agg(
      case
        when x->>'workOrderId' = order_id
          and x->>'submissionNumber' = p_submission_number::text
        then x || jsonb_build_object(
          'reviewedBy', actor.email,
          'reviewedAt', now_at
        )
        else x
      end
      order by n
    )
    into feedback
    from jsonb_array_elements(feedback)
      with ordinality as t(x, n);

    update public.reports r
    set repair_feedback = feedback
    where r.id = clean_id
    returning r.* into report;
  end if;

  insert into app_private.report_interaction_receipts (
    actor_id, request_id, report_id, payload
  )
  values (
    caller_id, p_request_id, clean_id, payload
  );

  return jsonb_build_object(
    'request_id', p_request_id,
    'report', to_jsonb(report)
  );
end;
$$;

revoke all on function public.apply_report_interaction(
  text, text, text, boolean, text,
  text, text, integer, integer, uuid
) from public, anon, authenticated;

grant execute on function public.apply_report_interaction(
  text, text, text, boolean, text,
  text, text, integer, integer, uuid
) to authenticated;

notify pgrst, 'reload schema';

commit;

select 'Clarification and feedback ready' as result;