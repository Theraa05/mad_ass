begin;

insert into storage.buckets (
  id,
  name,
  public,
  file_size_limit,
  allowed_mime_types
)
values (
  'report-photos',
  'report-photos',
  false,
  5242880,
  array['image/jpeg', 'image/png']
)
on conflict (id) do update
set public = false,
    file_size_limit = excluded.file_size_limit,
    allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists report_photos_insert
on storage.objects;

create policy report_photos_insert
on storage.objects
for insert
to authenticated
with check (
  bucket_id = 'report-photos'
  and split_part(name, '/', 1) = (select auth.uid())::text
  and owner_id = (select auth.uid())::text
  and exists (
    select 1
    from public.app_users u
    where u.id = (select auth.uid())
  )
);

drop policy if exists report_photos_read
on storage.objects;

create policy report_photos_read
on storage.objects
for select
to authenticated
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
    )
  )
);

create or replace function public.submit_report_with_photo(
  p_request_id uuid,
  p_category text,
  p_equipment_id text,
  p_building text,
  p_room text,
  p_description text,
  p_impact text,
  p_urgency text,
  p_photo_path text default null
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor_id uuid := auth.uid();
  clean_path text := nullif(
    btrim(coalesce(p_photo_path, '')),
    ''
  );
  result jsonb;
  saved public.reports%rowtype;
begin
  if actor_id is null then
    raise exception 'Sign in before submitting a report.'
      using errcode = '42501';
  end if;

  if not exists (
    select 1
    from public.app_users u
    where u.id = actor_id
  ) then
    raise exception 'Your account has not been configured.'
      using errcode = '42501';
  end if;

  if p_request_id is null then
    raise exception 'A submission reference is required.'
      using errcode = '22023';
  end if;

  if clean_path is not null then
    if clean_path not in (
      actor_id::text || '/' || p_request_id::text || '.jpg',
      actor_id::text || '/' || p_request_id::text || '.png'
    ) then
      raise exception 'The photo does not belong to this submission.'
        using errcode = '22023';
    end if;

    if not exists (
      select 1
      from storage.objects o
      where o.bucket_id = 'report-photos'
        and o.name = clean_path
        and o.owner_id = actor_id::text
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
        'Upload a valid JPEG or PNG photo, up to 5 MB, before submitting.'
        using errcode = '22023';
    end if;
  end if;

  result := public.submit_report(
    p_request_id,
    p_category,
    p_equipment_id,
    p_building,
    p_room,
    p_description,
    p_impact,
    p_urgency,
    clean_path is not null
  );

  if clean_path is null then
    return result;
  end if;

  select r.*
  into saved
  from public.reports r
  where r.id = result->>'id'
  for update;

  if saved.initial_photo_path is not null then
    if saved.initial_photo_path <> clean_path then
      raise exception
        'This submission already has a different photo.'
        using errcode = '22023';
    end if;

    return to_jsonb(saved);
  end if;

  update public.reports r
  set initial_photo_path = clean_path,
      updated_at = pg_catalog.clock_timestamp()
  where r.id = saved.id
  returning r.* into saved;

  return to_jsonb(saved);
end;
$$;

revoke all on function public.submit_report_with_photo(
  uuid, text, text, text, text, text, text, text, text
) from public, anon, authenticated;

grant execute on function public.submit_report_with_photo(
  uuid, text, text, text, text, text, text, text, text
) to authenticated;

notify pgrst, 'reload schema';

commit;

select
  id,
  public,
  file_size_limit,
  allowed_mime_types
from storage.buckets
where id = 'report-photos';