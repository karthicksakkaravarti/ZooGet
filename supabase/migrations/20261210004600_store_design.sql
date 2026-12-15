-- The largest revision is the published Home. Undo appends a new revision
-- pointing past the restored version, so repeated undo walks back to the seed.
create table zooget_private.store_design_revisions (
  hub_slug text not null references zooget_private.hubs (slug),
  revision integer not null check (revision > 0),
  layout jsonb not null check (jsonb_typeof(layout) = 'object'),
  undo_revision integer check (undo_revision < revision),
  operation text not null check (operation in ('seed', 'publish', 'undo')),
  published_by uuid,
  published_at timestamptz not null default clock_timestamp(),
  primary key (hub_slug, revision),
  foreign key (hub_slug, undo_revision) references zooget_private.store_design_revisions (hub_slug, revision),
  check ((operation = 'seed') = (revision = 1)),
  check ((operation = 'seed') = (published_by is null))
);
alter table zooget_private.store_design_revisions enable row level security;
revoke all on zooget_private.store_design_revisions from public, anon, authenticated, service_role;

-- No upserts or deletion via the client: a published URL remains valid for
-- every undo target. Public delivery uses the object URL, not a listing grant.
insert into storage.buckets(id, name, public, file_size_limit, allowed_mime_types)
values ('storefront-media', 'storefront-media', true, 2097152, array['image/jpeg']);

create policy storefront_media_admin_upload on storage.objects for insert to authenticated
with check (
  bucket_id = 'storefront-media'
  and name collate "C" ~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}\.jpg$'
  and coalesce(auth.jwt()->>'is_anonymous','false') = 'false'
  and public.admin_hub_access_v1('ramanathapuram-city-center')
);

-- Match the shared StoreDesign contract, including absent keys vs JSON null,
-- numeric types, Unicode code point limits and required nonblank copy.
create function zooget_private.design_keys(p_item jsonb, p_keys text[])
returns boolean language sql immutable set search_path = '' as $$
  select case when jsonb_typeof(p_item) = 'object'
    then p_item ?& p_keys and p_item - p_keys = '{}'::jsonb else false end;
$$;

create function zooget_private.design_copy(p_value jsonb, p_limit integer, p_required boolean)
returns boolean language sql immutable set search_path = '' as $$
  select (jsonb_typeof(p_value) = 'string' and char_length(p_value #>> '{}') <= p_limit
    and (p_value #>> '{}') collate "C" !~ U&'[\0001-\001F\007F-\009F\2028\2029]'
    and (not p_required or btrim(p_value #>> '{}',
      U&'\0020\00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\2028\2029\202F\205F\3000\FEFF') <> '')
  ) is true;
$$;

create function zooget_private.design_integer(p_value jsonb, p_min integer, p_max integer)
returns boolean language sql immutable set search_path = '' as $$
  select case when jsonb_typeof(p_value) = 'number' then
    p_value::numeric = trunc(p_value::numeric) and p_value::numeric between p_min and p_max
    else false end;
$$;

create function zooget_private.validate_store_design(p_hub_slug text, p_layout jsonb)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_group text;
  v_row jsonb;
  v_kind text;
  v_required boolean;
  v_tabs jsonb;
  v_uuid constant text := '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}';
  v_ids uuid[];
  v_count integer;
  v_bytes integer;
begin
  -- Bound work before walking nested arrays. jsonb::text includes separator
  -- spaces so this first check allows extra headroom for the exact limit below.
  if octet_length(p_layout::text) > 196608
    or not zooget_private.design_keys(p_layout, array['schema','themes','themeId','tabs','defaultTabId','blocks'])
    or p_layout->'schema' is distinct from '2'::jsonb
    or jsonb_typeof(p_layout->'themes') is distinct from 'array'
    or jsonb_typeof(p_layout->'tabs') is distinct from 'array'
    or jsonb_typeof(p_layout->'blocks') is distinct from 'array' then
    raise exception 'invalid_home_layout';
  end if;
  if jsonb_array_length(p_layout->'themes') not between 1 and 20
    or jsonb_array_length(p_layout->'tabs') not between 1 and 24
    or jsonb_array_length(p_layout->'blocks') not between 1 and 64 then
    raise exception 'invalid_home_layout';
  end if;

  select jsonb_agg(value->'id') into v_tabs from jsonb_array_elements(p_layout->'tabs');
  if not exists (select 1 from jsonb_array_elements(p_layout->'themes')
      where value->'id' = p_layout->'themeId')
    or not exists (select 1 from jsonb_array_elements(v_tabs) where value = p_layout->'defaultTabId')
    or not exists (select 1 from jsonb_array_elements(p_layout->'blocks') where value->'hidden' = 'false'::jsonb)
    or exists (select 1 from jsonb_array_elements(p_layout->'blocks') where value->>'kind' in ('search','tabs')
      group by value->>'kind' having count(*) > 1) then
    raise exception 'invalid_home_layout';
  end if;

  foreach v_group in array array['themes','tabs','blocks'] loop
    if (select count(distinct value->'id') from jsonb_array_elements(p_layout->v_group))
      <> jsonb_array_length(p_layout->v_group) then
      raise exception 'invalid_home_layout';
    end if;
    for v_row in select value from jsonb_array_elements(p_layout->v_group) loop
      if jsonb_typeof(v_row->'id') is distinct from 'string'
        or (v_row->>'id') collate "C" !~ '^[A-Za-z0-9_-]{1,48}$' then
        raise exception 'invalid_home_layout';
      end if;

      if v_group = 'themes' then
        if not zooget_private.design_keys(v_row,
            array['id','name','header','rail','canvas','ink','accent','tile','decoration','radius'])
          or not zooget_private.design_copy(v_row->'name',40,true)
          or (v_row->>'decoration' in ('snow','plain')) is not true
          or not zooget_private.design_integer(v_row->'radius',0,32)
          or exists (select 1 from unnest(array['header','rail','canvas','ink','accent','tile']) k
            where ((v_row->>k) collate "C" ~ '^#[A-Fa-f0-9]{6}$') is not true) then
          raise exception 'invalid_home_layout';
        end if;
        continue;
      end if;

      -- Product selectors and image references are valid even on hidden
      -- blocks and inactive selectors, so a later toggle cannot reveal bad data.
      if (v_row->>'source' in ('all','manual','produce','pantry','household')) is not true
        or jsonb_typeof(v_row->'productIds') is distinct from 'array'
        or (v_row->>'image' = '' or (v_row->>'image') collate "C" ~ (v_uuid || '\.jpg$')) is not true then
        raise exception 'invalid_home_layout';
      end if;
      if jsonb_array_length(v_row->'productIds') > 100
        or (select count(distinct value) from jsonb_array_elements_text(v_row->'productIds')
          where value collate "C" ~ (v_uuid || '$')) <> jsonb_array_length(v_row->'productIds') then
        raise exception 'invalid_home_layout';
      end if;
      if v_group = 'tabs' then
        if not zooget_private.design_keys(v_row,array['id','en','ta','icon','image','source','productIds'])
          or not zooget_private.design_copy(v_row->'en',40,true)
          or not zooget_private.design_copy(v_row->'ta',40,true)
          or (v_row->>'icon' in ('all','produce','pantry','household','dairy','bakery','snacks','care')) is not true then
          raise exception 'invalid_home_layout';
        end if;
        continue;
      end if;

      v_kind := v_row->>'kind';
      v_required := v_kind = 'text' or (v_kind = 'banner' and v_row->>'image' = '');
      if not zooget_private.design_keys(v_row,array['id','kind','en','ta','image','target','source','productIds',
          'tabIds','size','columns','background','foreground','align','hidden'])
        or (v_kind in ('search','tabs','campaign','banner','collections','shelf','grid','text','spacer')) is not true
        or not zooget_private.design_copy(v_row->'en',160,v_required)
        or not zooget_private.design_copy(v_row->'ta',160,v_required)
        or jsonb_typeof(v_row->'tabIds') is distinct from 'array'
        or jsonb_typeof(v_row->'target') is distinct from 'string'
        or (v_row->>'target' <> '' and not (v_tabs ? (v_row->>'target')))
        or exists (select 1 from unnest(array['background','foreground']) k
          where ((v_row->>k) collate "C" ~ '^(#[A-Fa-f0-9]{6})?$') is not true)
        or (v_row->>'align' in ('left','center','right')) is not true
        or not zooget_private.design_integer(v_row->'size',8,400)
        or not zooget_private.design_integer(v_row->'columns',1,3)
        or jsonb_typeof(v_row->'hidden') is distinct from 'boolean' then
        raise exception 'invalid_home_layout';
      end if;
      if jsonb_array_length(v_row->'tabIds') > 24
        or (select count(distinct value) from jsonb_array_elements(v_row->'tabIds')
          where jsonb_typeof(value) = 'string' and v_tabs ? (value #>> '{}')) <> jsonb_array_length(v_row->'tabIds') then
        raise exception 'invalid_home_layout';
      end if;
    end loop;
  end loop;

  -- JSON.stringify counts no spaces after commas or colons. Subtract only
  -- structural spaces, preserving punctuation and whitespace within copy.
  select octet_length(p_layout::text) - sum(case jsonb_typeof(node)
      when 'object' then 2 * (select count(*) from jsonb_object_keys(node)) - 1
      when 'array' then greatest(jsonb_array_length(node) - 1, 0) else 0 end)
    into v_bytes from jsonb_path_query(p_layout,'strict $.**') as q(node);
  if v_bytes > 163840 then raise exception 'invalid_home_layout'; end if;

  -- Require completed JPEG uploads and actual listings at this hub. Product
  -- availability, pricing and stock always remain with the live catalog.
  if exists (select 1 from jsonb_array_elements((p_layout->'tabs') || (p_layout->'blocks')) item
    where item->>'image' <> '' and not exists (
      select 1 from storage.objects o
      where o.bucket_id = 'storefront-media' and o.name = item->>'image'
        and o.metadata->>'mimetype' = 'image/jpeg'
        and case when o.metadata->>'size' ~ '^[0-9]{1,7}$'
          then (o.metadata->>'size')::integer between 1 and 2097152 else false end
    )) then
    raise exception 'invalid_home_layout';
  end if;
  select array_agg(distinct id::uuid) into v_ids
    from jsonb_array_elements((p_layout->'tabs') || (p_layout->'blocks')) item,
      lateral jsonb_array_elements_text(item->'productIds') as product(id);
  perform 1 from zooget_private.hub_catalog c
  where c.hub_slug = p_hub_slug and c.product_id = any(v_ids)
  order by c.product_id for key share;
  get diagnostics v_count = row_count;
  if v_count <> coalesce(cardinality(v_ids),0) then raise exception 'invalid_home_layout'; end if;
  return p_layout;
end;
$$;

-- Snapshot V1 just once, including its latest section order, omissions and
-- manual selections. Thereafter V1 clients continue using their own history.
do $$
declare
  v_hub constant text := 'ramanathapuram-city-center';
  v_template jsonb := $design$
  {
    "schema": 2,
    "themes": [
      {"id":"winter","name":"Winter","header":"#215FAF","rail":"#3985D3","canvas":"#EDF6FF","ink":"#0B2245","accent":"#FFA600","tile":"#FFFFFF","decoration":"snow","radius":16},
      {"id":"sunrise","name":"Sunrise","header":"#A03822","rail":"#C34C24","canvas":"#FFF6ED","ink":"#0B2245","accent":"#FFC044","tile":"#FFFFFF","decoration":"plain","radius":16},
      {"id":"leaf","name":"Leaf","header":"#09533D","rail":"#187456","canvas":"#F2FAF5","ink":"#0B2245","accent":"#FAD167","tile":"#FFFFFF","decoration":"plain","radius":16}
    ],
    "themeId": "winter",
    "tabs": [
      {"id":"all","en":"All","ta":"அனைத்தும்","source":"all","icon":"all","image":"","productIds":[]},
      {"id":"produce","en":"Produce","ta":"விளைபொருட்கள்","source":"produce","icon":"produce","image":"","productIds":[]},
      {"id":"pantry","en":"Pantry","ta":"மளிகை","source":"pantry","icon":"pantry","image":"","productIds":[]},
      {"id":"household","en":"Household","ta":"வீட்டு உபயோகம்","source":"household","icon":"household","image":"","productIds":[]}
    ],
    "defaultTabId": "all",
    "blocks": [
      {"id":"search","kind":"search","en":"Search groceries","ta":"மளிகைப் பொருட்களைத் தேடுங்கள்","size":18,"columns":2,"hidden":false,"image":"","target":"","source":"all","align":"left","productIds":[],"tabIds":[],"background":"","foreground":""},
      {"id":"tabs","kind":"tabs","en":"","ta":"","size":18,"columns":2,"hidden":false,"image":"","target":"","source":"all","align":"left","productIds":[],"tabIds":[],"background":"","foreground":""},
      {"id":"campaign","kind":"campaign","en":"Winter sale","ta":"குளிர்காலச் சலுகை","size":18,"columns":2,"hidden":false,"image":"","target":"","source":"all","align":"center","productIds":[],"tabIds":["all"],"background":"","foreground":""},
      {"id":"collections","kind":"collections","en":"Shop by category","ta":"வகை வாரியாக வாங்குங்கள்","size":18,"columns":2,"hidden":false,"image":"","target":"","source":"all","align":"left","productIds":[],"tabIds":["all"],"background":"","foreground":""},
      {"id":"shelf","kind":"shelf","en":"Handpicked for you","ta":"உங்களுக்காகத் தேர்ந்தெடுத்தவை","size":18,"columns":2,"hidden":false,"image":"","target":"","source":"manual","align":"left","productIds":[],"tabIds":["all"],"background":"","foreground":""},
      {"id":"grid","kind":"grid","en":"Shop all products","ta":"அனைத்துப் பொருட்கள்","size":18,"columns":2,"hidden":false,"image":"","target":"","source":"all","align":"left","productIds":[],"tabIds":[],"background":"","foreground":""}
    ]
  }
  $design$::jsonb;
  v_old jsonb;
  v_lookup jsonb;
  v_order jsonb;
  v_key text;
  v_item jsonb;
begin
  lock table zooget_private.home_revisions in share mode;
  select layout into strict v_old from zooget_private.home_revisions
    where hub_slug = v_hub order by revision desc limit 1;
  select jsonb_object_agg(value->>'id', value) into v_lookup from jsonb_array_elements(v_template->'blocks');
  v_order := jsonb_build_array(v_lookup->'search', v_lookup->'tabs');
  for v_key in select value from jsonb_array_elements_text(v_old->'sections') loop
    v_item := v_lookup->(case v_key when 'featured' then 'shelf' when 'products' then 'grid' else v_key end);
    if v_key = 'campaign' then
      v_item := v_item || jsonb_build_object('en', v_old->'bannerEn', 'ta', v_old->'bannerTa');
      if jsonb_array_length(v_old->'featuredIds') > 0 then
        v_item := v_item || '{"source":"manual"}'::jsonb;
      end if;
    end if;
    if v_key in ('campaign','featured') then
      v_item := v_item || jsonb_build_object('productIds', v_old->'featuredIds');
    end if;
    v_order := v_order || jsonb_build_array(v_item);
  end loop;
  v_template := v_template || jsonb_build_object('themeId', v_old->'theme', 'blocks', v_order);
  insert into zooget_private.store_design_revisions(hub_slug, revision, operation, layout)
    values (v_hub, 1, 'seed', zooget_private.validate_store_design(v_hub,v_template));
end;
$$;

create function public.storefront_home_v2(p_hub_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if auth.uid() is null or coalesce(auth.jwt()->>'is_anonymous', 'false') <> 'false'
    or p_hub_slug is distinct from 'ramanathapuram-city-center' then
    raise exception 'forbidden';
  end if;
  return (select jsonb_build_object(
      'revision', r.revision, 'layout', r.layout, 'canUndo', r.undo_revision is not null)
    from zooget_private.store_design_revisions r
    where r.hub_slug = p_hub_slug order by r.revision desc limit 1);
end;
$$;

create function public.admin_home_v2(p_hub_slug text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.admin_hub_access_v1(p_hub_slug) then raise exception 'forbidden'; end if;
  return public.storefront_home_v2(p_hub_slug);
end;
$$;

create function zooget_private.write_store_design_revision(
  p_hub_slug text, p_expected_revision integer, p_layout jsonb, p_undo boolean
)
returns jsonb language plpgsql set search_path = '' as $$
declare
  v_current zooget_private.store_design_revisions%rowtype;
  v_layout jsonb;
  v_undo_revision integer;
begin
  if coalesce(auth.jwt()->>'is_anonymous','false') <> 'false' then raise exception 'forbidden'; end if;
  perform zooget_private.lock_admin_membership(p_hub_slug);
  select * into v_current from zooget_private.store_design_revisions r
  where r.hub_slug = p_hub_slug order by r.revision desc limit 1;
  if not found or p_expected_revision is distinct from v_current.revision then
    raise exception 'stale_revision';
  end if;
  if p_undo then
    if v_current.undo_revision is null then raise exception 'nothing_to_undo'; end if;
    select r.layout, r.undo_revision into strict v_layout, v_undo_revision
    from zooget_private.store_design_revisions r
    where r.hub_slug = p_hub_slug and r.revision = v_current.undo_revision;
  else
    v_layout := p_layout;
    v_undo_revision := v_current.revision;
  end if;
  v_layout := zooget_private.validate_store_design(p_hub_slug, v_layout);

  -- Concurrent writers starting at the same revision must claim the same
  -- primary key. Only one can publish, including when a publish races undo.
  insert into zooget_private.store_design_revisions
    (hub_slug, revision, layout, undo_revision, operation, published_by)
  values (p_hub_slug, v_current.revision + 1, v_layout, v_undo_revision,
    case when p_undo then 'undo' else 'publish' end, auth.uid())
  on conflict (hub_slug, revision) do nothing;
  if not found then raise exception 'stale_revision'; end if;
  return public.storefront_home_v2(p_hub_slug);
end;
$$;

create function public.admin_publish_home_v2(p_hub_slug text, p_expected_revision integer, p_layout jsonb)
returns jsonb language sql security definer set search_path = '' as $$
  select zooget_private.write_store_design_revision(p_hub_slug, p_expected_revision, p_layout, false);
$$;

create function public.admin_undo_home_v2(p_hub_slug text, p_expected_revision integer)
returns jsonb language sql security definer set search_path = '' as $$
  select zooget_private.write_store_design_revision(p_hub_slug, p_expected_revision, null, true);
$$;

revoke all on function zooget_private.design_keys(jsonb,text[]),
  zooget_private.design_copy(jsonb,integer,boolean), zooget_private.design_integer(jsonb,integer,integer),
  zooget_private.validate_store_design(text,jsonb),
  zooget_private.write_store_design_revision(text,integer,jsonb,boolean),
  public.storefront_home_v2(text), public.admin_home_v2(text),
  public.admin_publish_home_v2(text,integer,jsonb), public.admin_undo_home_v2(text,integer)
from public, anon, authenticated, service_role;
grant execute on function public.storefront_home_v2(text), public.admin_home_v2(text),
  public.admin_publish_home_v2(text,integer,jsonb), public.admin_undo_home_v2(text,integer)
to authenticated;
