begin;

create schema if not exists extensions;
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron with schema pg_catalog;
grant usage on schema cron to postgres;
grant all privileges on all tables in schema cron to postgres;

create table if not exists public.resolution_email_jobs (
  id bigint generated always as identity primary key,
  report_id text not null references public.reports(id),
  work_order_id text not null references public.work_orders(id),
  submission_number integer not null check (submission_number > 0),
  recipient text not null,
  subject text not null,
  body text not null,
  status text not null default 'pending'
    check (status in ('pending', 'sending', 'sent', 'failed', 'unknown')),
  attempts integer not null default 0,
  claim_token uuid,
  claimed_at timestamptz,
  sent_at timestamptz,
  provider_message_id text,
  last_error text,
  created_at timestamptz not null default now(),
  unique (work_order_id, submission_number)
);

alter table public.resolution_email_jobs enable row level security;

revoke all on public.resolution_email_jobs
  from public, anon, authenticated;

revoke all on sequence public.resolution_email_jobs_id_seq
  from public, anon, authenticated;

create index if not exists resolution_email_jobs_pending
  on public.resolution_email_jobs(id)
  where status = 'pending';

create table if not exists app_private.email_worker_settings (
  id boolean primary key default true check (id),
  enabled boolean not null default false,
  worker_url text not null,
  worker_secret text not null
);

alter table app_private.email_worker_settings enable row level security;

revoke all on app_private.email_worker_settings
  from public, anon, authenticated;

insert into app_private.email_worker_settings (
  id,
  worker_url,
  worker_secret
)
values (
  true,
  'https://lzmqebehfihmnurvilty.supabase.co/functions/v1/send-resolution-email',
  gen_random_uuid()::text || gen_random_uuid()::text
)
on conflict (id) do nothing;

create or replace function app_private.queue_resolution_email(
  p_report_id text
)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.reports%rowtype;
  w public.work_orders%rowtype;
  s jsonb;
  i jsonb;
  address text;
  job_id bigint;
begin
  select x.* into r
  from public.reports x
  where x.id = p_report_id;

  if not found or r.status <> 'resolved' then
    return null;
  end if;

  select x.* into w
  from public.work_orders x
  where x.id = r.work_order_id
    and x.report_id = r.id
    and x.reporter_id = r.reporter_id
    and x.status = 'resolved';

  if not found then
    return null;
  end if;

  s := w.submissions->-1;
  i := w.inspections->-1;

  if s is null or i is null
      or coalesce(s->>'number', '') !~ '^[1-9][0-9]{0,8}$'
      or i->>'submissionNumber' is distinct from s->>'number'
      or i->>'decision' is distinct from 'approved'
      or s->>'equipmentTested' is distinct from 'true'
      or i->>'correctEquipmentChecked' is distinct from 'true'
      or i->>'workingTestPassed' is distinct from 'true'
      or i->>'photoReviewed' is distinct from 'true' then
    return null;
  end if;

  select u.email into address
  from public.app_users u
  where u.id = r.reporter_id
    and u.role = 'reporter';

  if address is null then
    return null;
  end if;

  insert into public.resolution_email_jobs (
    report_id,
    work_order_id,
    submission_number,
    recipient,
    subject,
    body
  )
  values (
    r.id,
    w.id,
    (s->>'number')::integer,
    address,
    'MYREPAIR: ' || r.id || ' repair approved',
    format(
      E'Hello,\n\nYour reported issue has been repaired and approved by the coordinator.\n\nReport: %s\nWork order: %s\nCategory: %s\nEquipment: %s\nLocation: %s, Room %s\n\nRepair note: %s\nCoordinator inspection: %s\n\nPlease sign in to MYREPAIR to view the details and send repair feedback.\n\nMYREPAIR',
      r.id,
      w.id,
      r.category,
      r.equipment_id,
      r.building,
      r.room,
      coalesce(s->>'repairNote', ''),
      coalesce(i->>'note', '')
    )
  )
  on conflict (work_order_id, submission_number) do nothing
  returning id into job_id;

  return job_id;
end;
$$;

revoke all on function app_private.queue_resolution_email(text)
  from public, anon, authenticated;

create or replace function app_private.queue_approved_repair_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform app_private.queue_resolution_email(new.id);
  return new;
end;
$$;

revoke all on function app_private.queue_approved_repair_email()
  from public, anon, authenticated;

drop trigger if exists queue_approved_repair_email
  on public.reports;

create trigger queue_approved_repair_email
after update of status on public.reports
for each row
when (
  new.status = 'resolved'
  and old.status is distinct from new.status
)
execute function app_private.queue_approved_repair_email();

create or replace function public.claim_resolution_email(
  p_job_id bigint,
  p_claim_token uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  j public.resolution_email_jobs%rowtype;
begin
  if p_claim_token is null or not exists (
    select 1
    from app_private.email_worker_settings
    where enabled
  ) then
    return null;
  end if;

  update public.resolution_email_jobs
  set status = 'sending',
      claim_token = p_claim_token,
      claimed_at = clock_timestamp(),
      attempts = attempts + 1,
      last_error = null
  where id = p_job_id
    and status = 'pending'
  returning * into j;

  if not found then
    return null;
  end if;

  return to_jsonb(j);
end;
$$;

revoke all on function public.claim_resolution_email(bigint, uuid)
  from public, anon, authenticated;

grant execute on function public.claim_resolution_email(bigint, uuid)
  to service_role;

create or replace function public.finish_resolution_email(
  p_job_id bigint,
  p_claim_token uuid,
  p_status text,
  p_message_id text default null,
  p_error text default null
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  j public.resolution_email_jobs%rowtype;
  rid text;
begin
  if p_status is null
      or p_status not in ('sent', 'failed', 'unknown') then
    raise exception 'Invalid email outcome.'
      using errcode = '22023';
  end if;

  select report_id into rid
  from public.resolution_email_jobs
  where id = p_job_id;

  perform 1
  from public.reports
  where id = rid
  for update;

  select * into j
  from public.resolution_email_jobs
  where id = p_job_id
  for update;

  if not found
      or p_claim_token is null
      or j.claim_token is distinct from p_claim_token then
    return false;
  end if;

  if j.status = p_status then
    return true;
  end if;

  if j.status <> 'sending'
      and not (j.status = 'unknown' and p_status = 'sent') then
    return false;
  end if;

  update public.resolution_email_jobs
  set status = p_status,
      sent_at = case
        when p_status = 'sent' then clock_timestamp()
        else null
      end,
      provider_message_id = left(p_message_id, 500),
      last_error = case
        when p_status = 'sent' then null
        else left(p_error, 500)
      end
  where id = p_job_id;

  if p_status = 'sent' then
    update public.reports
    set notified_at = clock_timestamp()
    where id = j.report_id
      and work_order_id = j.work_order_id
      and status = 'resolved';
  end if;

  return true;
end;
$$;

revoke all on function public.finish_resolution_email(
  bigint, uuid, text, text, text
) from public, anon, authenticated;

grant execute on function public.finish_resolution_email(
  bigint, uuid, text, text, text
) to service_role;

create or replace function app_private.dispatch_resolution_emails()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  cfg app_private.email_worker_settings%rowtype;
  j record;
  total integer := 0;
begin
  select * into cfg
  from app_private.email_worker_settings
  where id and enabled;

  if not found then
    return 0;
  end if;

  update public.resolution_email_jobs
  set status = 'unknown',
      last_error =
        'Worker stopped before confirmation. Check the inbox before retrying.'
  where status = 'sending'
    and claimed_at < clock_timestamp() - interval '10 minutes';

  for j in
    select id
    from public.resolution_email_jobs
    where status = 'pending'
    order by id
    limit 5
    for update skip locked
  loop
    perform net.http_post(
      url := cfg.worker_url,
      headers := jsonb_build_object(
        'Content-Type', 'application/json',
        'x-email-worker-secret', cfg.worker_secret
      ),
      body := jsonb_build_object('job_id', j.id),
      timeout_milliseconds := 60000
    );

    total := total + 1;
  end loop;

  return total;
end;
$$;

revoke all on function app_private.dispatch_resolution_emails()
  from public, anon, authenticated;

select cron.schedule(
  'myrepair-resolution-emails',
  '* * * * *',
  'select app_private.dispatch_resolution_emails();'
);

notify pgrst, 'reload schema';

commit;

select
  '016 ready. Email sending stays disabled until you enable it.'
  as result;