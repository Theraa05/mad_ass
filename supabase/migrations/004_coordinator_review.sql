begin;

alter table public.reports
  add column if not exists version integer not null default 1
    check (version > 0),
  add column if not exists review_request_id uuid,
  add column if not exists review_request_actor uuid;

create or replace function app_private.bump_report_version()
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

revoke all on function app_private.bump_report_version()
from public, anon, authenticated;

drop trigger if exists reports_bump_version on public.reports;

create trigger reports_bump_version
before update on public.reports
for each row
execute function app_private.bump_report_version();

create or replace function public.save_report_review(
  p_report_id text,
  p_priority text,
  p_estimated_minutes integer,
  p_expected_version integer,
  p_request_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor_id uuid := auth.uid();
  actor_email text;
  clean_id text := btrim(coalesce(p_report_id, ''));
  clean_priority text :=
    lower(btrim(coalesce(p_priority, '')));
  saved public.reports%rowtype;
begin
  if actor_id is null then
    raise exception 'Sign in before saving a review.'
      using errcode = '42501';
  end if;

  select u.email into actor_email
  from public.app_users u
  where u.id = actor_id
    and u.role = 'management';

  if not found then
    raise exception 'Coordinator access is required.'
      using errcode = '42501';
  end if;

  if length(clean_id) not between 1 and 100
      or clean_priority not in ('low', 'medium', 'high')
      or p_estimated_minutes is null
      or p_estimated_minutes not between 15 and 480
      or p_estimated_minutes % 15 <> 0
      or p_expected_version is null
      or p_expected_version < 1
      or p_request_id is null then
    raise exception
      'Choose a priority and use 15-480 minutes in 15-minute steps.'
      using errcode = '22023';
  end if;

  select r.* into saved
  from public.reports r
  where r.id = clean_id
  for update;

  if not found then
    raise exception 'Report not found.'
      using errcode = 'PT404';
  end if;

  -- A completed request can be retried without another update.
  if saved.review_request_id = p_request_id
      and saved.review_request_actor = actor_id then
    if saved.coordinator_priority
          is distinct from clean_priority
        or saved.estimated_minutes
          is distinct from p_estimated_minutes then
      raise exception
        'This review reference belongs to different review details.'
        using errcode = '22023';
    end if;

    return to_jsonb(saved);
  end if;

  if saved.version <> p_expected_version then
    raise exception
      'The report changed. Refresh it and review the latest details.'
      using errcode = 'PT409';
  end if;

  if saved.work_order_id is not null
      or saved.status not in (
        'submitted',
        'underReview',
        'needsInfo'
      ) then
    raise exception
      'This report can no longer have its initial review changed.'
      using errcode = 'PT409';
  end if;

  update public.reports
  set coordinator_priority = clean_priority,
      estimated_minutes = p_estimated_minutes,
      reviewed_by = actor_email,
      reviewed_at = pg_catalog.clock_timestamp(),
      status = case
        when status = 'submitted' then 'underReview'
        else status
      end,
      review_request_id = p_request_id,
      review_request_actor = actor_id
  where id = clean_id
  returning * into saved;

  return to_jsonb(saved);
end;
$$;

revoke all on function public.save_report_review(
  text, text, integer, integer, uuid
) from public, anon, authenticated;

grant execute on function public.save_report_review(
  text, text, integer, integer, uuid
) to authenticated;

notify pgrst, 'reload schema';

commit;

select
  id,
  status,
  version,
  coordinator_priority,
  estimated_minutes,
  reviewed_by
from public.reports
order by created_at desc
limit 10;