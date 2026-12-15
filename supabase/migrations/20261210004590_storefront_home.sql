-- The largest revision is the published Home. Undo appends a new revision
-- pointing past the restored version, so repeated undo walks back to the seed.
create table zooget_private.home_revisions (
  hub_slug text not null references zooget_private.hubs (slug),
  revision integer not null check (revision > 0),
  layout jsonb not null check (jsonb_typeof(layout) = 'object'),
  undo_revision integer check (undo_revision < revision),
  operation text not null check (operation in ('seed', 'publish', 'undo')),
  published_by uuid,
  published_at timestamptz not null default clock_timestamp(),
  primary key (hub_slug, revision),
  foreign key (hub_slug, undo_revision) references zooget_private.home_revisions (hub_slug, revision),
  check ((operation = 'seed') = (revision = 1)),
  check ((operation = 'seed') = (published_by is null))
);
alter table zooget_private.home_revisions enable row level security;
revoke all on zooget_private.home_revisions from public, anon, authenticated, service_role;

insert into zooget_private.home_revisions (hub_slug, revision, operation, layout)
values ('ramanathapuram-city-center', 1, 'seed', '{
  "schema":1, "theme":"winter", "bannerEn":"Winter sale", "bannerTa":"குளிர்காலச் சலுகை",
  "sections":["campaign","collections","featured","products"], "featuredIds":[]
}'::jsonb);

-- Only display settings and product references can be published. The catalog
-- still owns visibility, pricing and stock, even for a previously featured ID.
create function zooget_private.validate_home_layout(p_hub_slug text, p_layout jsonb)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_banner text;
  v_id text;
  v_ids uuid[] := '{}';
  v_link_count integer;
begin
  if jsonb_typeof(p_layout) is distinct from 'object' or octet_length(p_layout::text) > 4096 then
    raise exception 'invalid_home_layout';
  end if;
  if p_layout - array['schema','theme','bannerEn','bannerTa','sections','featuredIds'] <> '{}'::jsonb
    or p_layout->'schema' is distinct from '1'::jsonb
    or (p_layout->>'theme' in ('winter','sunrise','leaf')) is not true
    or jsonb_typeof(p_layout->'bannerEn') is distinct from 'string'
    or jsonb_typeof(p_layout->'bannerTa') is distinct from 'string'
    or jsonb_typeof(p_layout->'sections') is distinct from 'array'
    or jsonb_typeof(p_layout->'featuredIds') is distinct from 'array' then
    raise exception 'invalid_home_layout';
  end if;
  foreach v_banner in array array[p_layout->>'bannerEn', p_layout->>'bannerTa'] loop
    if char_length(v_banner) not between 1 and 60
      or v_banner ~ U&'[\0001-\001F\007F-\009F\2028\2029]'
      or btrim(v_banner, U&'\0020\00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\2028\2029\202F\205F\3000\FEFF') = '' then
      raise exception 'invalid_home_layout';
    end if;
  end loop;
  if jsonb_array_length(p_layout->'sections') not between 1 and 4
    or not (p_layout->'sections' @> '["products"]'::jsonb)
    or not (p_layout->'sections' <@ '["campaign","collections","featured","products"]'::jsonb)
    or (select count(distinct value) from jsonb_array_elements(p_layout->'sections'))
       <> jsonb_array_length(p_layout->'sections')
    or jsonb_array_length(p_layout->'featuredIds') > 12 then
    raise exception 'invalid_home_layout';
  end if;
  for v_id in select value from jsonb_array_elements_text(p_layout->'featuredIds') loop
    if v_id is null or v_id collate "C" !~ '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$' then
      raise exception 'invalid_home_layout';
    end if;
    if v_id::uuid = any(v_ids) then raise exception 'invalid_home_layout'; end if;
    v_ids := array_append(v_ids, v_id::uuid);
  end loop;
  -- Protect the hub links against removal through commit, without locking
  -- stock levels or reserving items on behalf of the storefront.
  perform 1 from zooget_private.hub_catalog c
  where c.hub_slug = p_hub_slug and c.product_id = any(v_ids)
  order by c.product_id for key share;
  get diagnostics v_link_count = row_count;
  if v_link_count <> cardinality(v_ids) then raise exception 'invalid_home_layout'; end if;
  return jsonb_set(p_layout, '{featuredIds}', to_jsonb(v_ids));
end;
$$;

create function public.storefront_home_v1(p_hub_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or coalesce(auth.jwt()->>'is_anonymous', 'false') <> 'false'
    or p_hub_slug is distinct from 'ramanathapuram-city-center' then
    raise exception 'forbidden';
  end if;
  return (select jsonb_build_object(
      'revision', r.revision, 'layout', r.layout, 'canUndo', r.undo_revision is not null)
    from zooget_private.home_revisions r
    where r.hub_slug = p_hub_slug order by r.revision desc limit 1);
end;
$$;

create function public.admin_home_v1(p_hub_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.admin_hub_access_v1(p_hub_slug) then raise exception 'forbidden'; end if;
  return public.storefront_home_v1(p_hub_slug);
end;
$$;

create function zooget_private.write_home_revision(
  p_hub_slug text, p_expected_revision integer, p_layout jsonb, p_undo boolean
)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_current zooget_private.home_revisions%rowtype;
  v_layout jsonb;
  v_undo_revision integer;
begin
  perform zooget_private.lock_admin_membership(p_hub_slug);
  select * into v_current from zooget_private.home_revisions r
  where r.hub_slug = p_hub_slug order by r.revision desc limit 1;
  if not found or p_expected_revision is distinct from v_current.revision then
    raise exception 'stale_revision';
  end if;
  if p_undo then
    if v_current.undo_revision is null then raise exception 'nothing_to_undo'; end if;
    select r.layout, r.undo_revision into strict v_layout, v_undo_revision
    from zooget_private.home_revisions r
    where r.hub_slug = p_hub_slug and r.revision = v_current.undo_revision;
  else
    v_layout := p_layout;
    v_undo_revision := v_current.revision;
  end if;
  v_layout := zooget_private.validate_home_layout(p_hub_slug, v_layout);

  -- Concurrent writers starting at the same revision must claim the same
  -- primary key. Only one can publish, including when a publish races undo.
  insert into zooget_private.home_revisions
    (hub_slug, revision, layout, undo_revision, operation, published_by)
  values (p_hub_slug, v_current.revision + 1, v_layout, v_undo_revision,
    case when p_undo then 'undo' else 'publish' end, auth.uid())
  on conflict (hub_slug, revision) do nothing;
  if not found then raise exception 'stale_revision'; end if;
  return public.storefront_home_v1(p_hub_slug);
end;
$$;

create function public.admin_publish_home_v1(p_hub_slug text, p_expected_revision integer, p_layout jsonb)
returns jsonb language sql security definer set search_path = '' as $$
  select zooget_private.write_home_revision(p_hub_slug, p_expected_revision, p_layout, false);
$$;

create function public.admin_undo_home_v1(p_hub_slug text, p_expected_revision integer)
returns jsonb language sql security definer set search_path = '' as $$
  select zooget_private.write_home_revision(p_hub_slug, p_expected_revision, null, true);
$$;

revoke all on function zooget_private.validate_home_layout(text,jsonb),
  zooget_private.write_home_revision(text,integer,jsonb,boolean),
  public.storefront_home_v1(text), public.admin_home_v1(text),
  public.admin_publish_home_v1(text,integer,jsonb), public.admin_undo_home_v1(text,integer)
from public, anon, authenticated, service_role;
grant execute on function public.storefront_home_v1(text), public.admin_home_v1(text),
  public.admin_publish_home_v1(text,integer,jsonb), public.admin_undo_home_v1(text,integer)
to authenticated;
