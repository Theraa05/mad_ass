begin;

create table if not exists public.report_contributions (
  report_id text primary key references public.reports(id),
  reporter_id uuid not null references public.app_users(id),
  work_order_id text not null references public.work_orders(id),
  points integer not null default 10 check (points = 10),
  category text not null,
  location text not null,
  earned_at timestamptz not null
);

create index if not exists report_contributions_reporter_idx
on public.report_contributions(reporter_id, earned_at desc);

alter table public.report_contributions enable row level security;

revoke all on public.report_contributions
from public, anon, authenticated;

grant select on public.report_contributions to authenticated;

drop policy if exists contributions_read_own
on public.report_contributions;

create policy contributions_read_own
on public.report_contributions
for select to authenticated
using (
  reporter_id = (select auth.uid())
  and (select app_private.current_app_role()) = 'reporter'
);

create or replace function app_private.award_report_contribution(
  p_report_id text
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.report_contributions(
    report_id,
    reporter_id,
    work_order_id,
    points,
    category,
    location,
    earned_at
  )
  select
    r.id,
    r.reporter_id,
    w.id,
    10,
    r.category,
    r.building || ' Room ' || r.room,
    (approval.item->>'inspectedAt')::timestamptz
  from public.reports r
  join public.app_users u
    on u.id = r.reporter_id
    and u.role = 'reporter'
  join public.work_orders w
    on w.id = r.work_order_id
    and w.report_id = r.id
    and w.reporter_id = r.reporter_id
    and w.preventive_task is null
  cross join lateral (
    select x.item
    from jsonb_array_elements(w.inspections) x(item)
    where x.item->>'decision' = 'approved'
      and x.item->>'correctEquipmentChecked' = 'true'
      and x.item->>'workingTestPassed' = 'true'
      and x.item->>'photoReviewed' = 'true'
      and x.item->>'inspectedAt' is not null
      and exists (
        select 1
        from jsonb_array_elements(w.submissions) s(item)
        where s.item->>'number' = x.item->>'submissionNumber'
          and s.item->>'equipmentTested' = 'true'
      )
    order by (x.item->>'inspectedAt')::timestamptz
    limit 1
  ) approval
  where r.id = p_report_id
  on conflict (report_id) do nothing;
$$;

create or replace function app_private.award_contribution_on_resolution()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status = 'resolved' then
    perform app_private.award_report_contribution(new.id);
  end if;

  return new;
end;
$$;

revoke all on function
  app_private.award_report_contribution(text),
  app_private.award_contribution_on_resolution()
from public, anon, authenticated;

drop trigger if exists reports_award_contribution
on public.reports;

create trigger reports_award_contribution
after update of status on public.reports
for each row
execute function app_private.award_contribution_on_resolution();

-- Credit existing approvals once, using the inspection date.
do $$
declare
  report_id text;
begin
  for report_id in
    select r.id
    from public.reports r
    where r.work_order_id is not null
  loop
    perform app_private.award_report_contribution(report_id);
  end loop;
end;
$$;

create or replace function public.my_report_contributions()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller_id uuid := auth.uid();
  result jsonb;
begin
  if caller_id is null
      or app_private.current_app_role() is distinct from 'reporter' then
    raise exception
      'Sign in as a reporter to view contributions.'
      using errcode = '42501';
  end if;

  select jsonb_build_object(
    'user_id', caller_id,
    'points', coalesce(sum(c.points), 0),
    'verified_reports', count(*),
    'awards', coalesce(
      jsonb_agg(
        to_jsonb(c)
        order by c.earned_at desc, c.report_id
      ),
      '[]'::jsonb
    )
  )
  into result
  from public.report_contributions c
  where c.reporter_id = caller_id;

  return result;
end;
$$;

revoke all on function public.my_report_contributions()
from public, anon, authenticated;

grant execute on function public.my_report_contributions()
to authenticated;

notify pgrst, 'reload schema';

commit;