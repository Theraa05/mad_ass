rollback;
begin;

create table if not exists public.report_drafts (
  owner_id uuid primary key
    references public.app_users(id) on delete cascade,
  draft_id uuid not null,
  content jsonb not null,
  photo_name text,
  photo_base64 text,
  version integer not null default 1,
  last_save_id uuid not null,
  last_save_hash text not null,
  updated_at timestamptz not null default now(),
  expires_at timestamptz not null
    default (now() + interval '7 days')
);

alter table public.report_drafts enable row level security;

revoke all on public.report_drafts
from public, anon, authenticated;

create index if not exists report_drafts_expiry
on public.report_drafts(expires_at);

create table if not exists app_private.submitted_report_drafts (
  owner_id uuid not null
    references public.app_users(id) on delete cascade,
  draft_id uuid not null,
  report_id text not null references public.reports(id),
  primary key (owner_id, draft_id)
);

alter table app_private.submitted_report_drafts
enable row level security;

revoke all on app_private.submitted_report_drafts
from public, anon, authenticated;

create or replace function public.load_my_report_draft()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  result jsonb;
begin
  if app_private.current_app_role()
      is distinct from 'reporter' then
    raise exception 'Reporter access is required.'
      using errcode = '42501';
  end if;

  select to_jsonb(d)
      - 'owner_id'
      - 'last_save_id'
      - 'last_save_hash'
  into result
  from public.report_drafts d
  where d.owner_id = auth.uid()
    and d.expires_at > clock_timestamp();

  return result;
end;
$$;

create or replace function public.save_my_report_draft(
  p_draft_id uuid,
  p_save_id uuid,
  p_expected_version integer,
  p_content jsonb,
  p_photo_action text default 'keep',
  p_photo_name text default null,
  p_photo_base64 text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := auth.uid();
  d public.report_drafts%rowtype;
  fingerprint text;
  bytes bytea;
  pending uuid;
  submitted text;
  field text;
begin
  if uid is null
      or app_private.current_app_role()
        is distinct from 'reporter' then
    raise exception 'Reporter access is required.'
      using errcode = '42501';
  end if;

  if p_draft_id is null
      or p_save_id is null
      or p_expected_version is null
      or p_expected_version < 0
      or jsonb_typeof(p_content) is distinct from 'object'
      or octet_length(p_content::text) > 16384
      or p_photo_action is null
      or p_photo_action not in ('keep', 'replace', 'remove') then
    raise exception 'Invalid report draft.'
      using errcode = '22023';
  end if;

  foreach field in array array[
    'category',
    'equipment_id',
    'building',
    'room',
    'description',
    'impact',
    'urgency'
  ]
  loop
    if jsonb_typeof(p_content -> field)
          is distinct from 'string'
        or length(p_content ->> field) > (
          case
            when field in ('description', 'impact') then 2000
            else 100
          end
        ) then
      raise exception 'Check the draft text fields.'
        using errcode = '22023';
    end if;
  end loop;

  if p_content ->> 'urgency' not in ('low', 'medium', 'high') then
    raise exception 'Invalid draft urgency.'
      using errcode = '22023';
  end if;

  begin
    pending := nullif(
      p_content ->> 'pending_request_id', ''
    )::uuid;
  exception when invalid_text_representation then
    raise exception 'Invalid submission reference.'
      using errcode = '22023';
  end;

  if p_photo_action <> 'replace'
      and (
        p_photo_name is not null
        or p_photo_base64 is not null
      ) then
    raise exception 'Unexpected photo data.'
      using errcode = '22023';
  end if;

  if p_photo_action = 'replace' then
    if p_photo_name is null
        or length(p_photo_name) not between 1 and 255
        or p_photo_base64 is null
        or length(p_photo_base64) > 6990510 then
      raise exception 'Choose a JPEG or PNG photo up to 5 MB.'
        using errcode = '22023';
    end if;

    begin
      bytes := decode(p_photo_base64, 'base64');
    exception when others then
      raise exception 'Invalid draft photo.'
        using errcode = '22023';
    end;

    if octet_length(bytes) not between 1 and 5242880
        or not (
          substring(bytes from 1 for 8)
            = decode('89504e470d0a1a0a', 'hex')
          or substring(bytes from 1 for 3)
            = decode('ffd8ff', 'hex')
        ) then
      raise exception 'Choose a JPEG or PNG photo up to 5 MB.'
        using errcode = '22023';
    end if;
  end if;

  fingerprint := encode(
    sha256(
      convert_to(
        jsonb_build_object(
          'content', p_content,
          'action', p_photo_action,
          'name', p_photo_name,
          'photo', p_photo_base64
        )::text,
        'UTF8'
      )
    ),
    'hex'
  );

  perform pg_advisory_xact_lock(
    hashtextextended('myrepair:draft:' || uid::text, 0)
  );

  select report_id into submitted
  from app_private.submitted_report_drafts
  where owner_id = uid
    and draft_id = p_draft_id;

  if found then
    return jsonb_build_object(
      'submitted_report_id', submitted
    );
  end if;

  if pending is not null then
    select id into submitted
    from public.reports
    where reporter_id = uid
      and client_request_id = pending;

    if found then
      insert into app_private.submitted_report_drafts
        (owner_id, draft_id, report_id)
      values (uid, p_draft_id, submitted)
      on conflict do nothing;

      delete from public.report_drafts
      where owner_id = uid
        and draft_id = p_draft_id;

      return jsonb_build_object(
        'submitted_report_id', submitted
      );
    end if;
  end if;

  delete from public.report_drafts
  where owner_id = uid
    and expires_at <= clock_timestamp();

  select * into d
  from public.report_drafts
  where owner_id = uid
  for update;

  if found then
    if d.draft_id = p_draft_id
        and d.last_save_id = p_save_id then
      if d.last_save_hash <> fingerprint then
        raise exception
          'This save reference belongs to different details.'
          using errcode = '22023';
      end if;

      return to_jsonb(d)
        - 'content'
        - 'photo_base64'
        - 'photo_name'
        - 'last_save_hash'
        - 'owner_id';
    end if;

    if d.draft_id <> p_draft_id
        or d.version <> p_expected_version then
      raise exception
        'This draft changed on another device. Reopen the report form to load it.'
        using errcode = 'PT409';
    end if;

    if d.content = p_content
        and (
          p_photo_action = 'keep'
          or (
            p_photo_action = 'remove'
            and d.photo_base64 is null
          )
          or (
            p_photo_action = 'replace'
            and d.photo_name = p_photo_name
            and d.photo_base64 = replace(
              encode(bytes, 'base64'), chr(10), ''
            )
          )
        ) then
      update public.report_drafts
      set last_save_id = p_save_id,
          last_save_hash = fingerprint
      where owner_id = uid
      returning * into d;

      return to_jsonb(d)
        - 'content'
        - 'photo_base64'
        - 'photo_name'
        - 'last_save_hash'
        - 'owner_id';
    end if;

    update public.report_drafts
    set content = p_content,
        version = version + 1,
        photo_name = case p_photo_action
          when 'replace' then p_photo_name
          when 'remove' then null
          else photo_name
        end,
        photo_base64 = case p_photo_action
          when 'replace' then replace(
            encode(bytes, 'base64'), chr(10), ''
          )
          when 'remove' then null
          else photo_base64
        end,
        last_save_id = p_save_id,
        last_save_hash = fingerprint,
        updated_at = clock_timestamp(),
        expires_at = clock_timestamp() + interval '7 days'
    where owner_id = uid
    returning * into d;
  else
    insert into public.report_drafts (
      owner_id,
      draft_id,
      content,
      photo_name,
      photo_base64,
      last_save_id,
      last_save_hash
    )
    values (
      uid,
      p_draft_id,
      p_content,
      case
        when p_photo_action = 'replace' then p_photo_name
      end,
      case
        when p_photo_action = 'replace' then replace(
          encode(bytes, 'base64'), chr(10), ''
        )
      end,
      p_save_id,
      fingerprint
    )
    returning * into d;
  end if;

  return to_jsonb(d)
    - 'content'
    - 'photo_base64'
    - 'photo_name'
    - 'last_save_hash'
    - 'owner_id';
end;
$$;

create or replace function app_private.finish_submitted_report_draft()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(
    hashtextextended(
      'myrepair:draft:' || new.reporter_id::text,
      0
    )
  );

  insert into app_private.submitted_report_drafts (
    owner_id, draft_id, report_id
  )
  select d.owner_id, d.draft_id, new.id
  from public.report_drafts d
  where d.owner_id = new.reporter_id
    and d.content ->> 'pending_request_id'
      = new.client_request_id::text
  on conflict do nothing;

  delete from public.report_drafts d
  where d.owner_id = new.reporter_id
    and d.content ->> 'pending_request_id'
      = new.client_request_id::text;

  return new;
end;
$$;

drop trigger if exists finish_submitted_report_draft
on public.reports;

create trigger finish_submitted_report_draft
after insert on public.reports
for each row
execute function app_private.finish_submitted_report_draft();

revoke all on function
  public.load_my_report_draft(),
  public.save_my_report_draft(
    uuid, uuid, integer, jsonb, text, text, text
  ),
  app_private.finish_submitted_report_draft()
from public, anon, authenticated;

grant execute on function
  public.load_my_report_draft(),
  public.save_my_report_draft(
    uuid, uuid, integer, jsonb, text, text, text
  )
to authenticated;

select cron.schedule(
  'myrepair-expired-report-drafts',
  '0 * * * *',
  $$delete from public.report_drafts
    where expires_at <= clock_timestamp();$$
);

notify pgrst, 'reload schema';

commit;

select '017 report drafts ready' as result;