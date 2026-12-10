create schema if not exists extensions;
create extension if not exists postgis with schema extensions;

create schema zooget_private;
revoke all on schema zooget_private from public, anon, authenticated;

create table zooget_private.cities (
  slug text primary key,
  name_en text not null,
  name_ta text not null
);

create table zooget_private.hubs (
  slug text primary key,
  city_slug text not null references zooget_private.cities (slug),
  name_en text not null,
  name_ta text not null,
  enabled boolean not null default false
);

create table zooget_private.service_zones (
  id uuid primary key default gen_random_uuid(),
  hub_slug text not null references zooget_private.hubs (slug),
  area extensions.geometry(Polygon, 4326) not null,
  enabled boolean not null default false,
  constraint valid_zone check (
    not extensions.st_isempty(area) and extensions.st_isvalid(area)
  )
);

create index enabled_service_zone_area_idx
  on zooget_private.service_zones using gist (area) where enabled;

create table zooget_private.products (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  name_en text not null,
  name_ta text not null,
  pack_size text not null,
  category text not null check (category in ('pantry', 'produce', 'household')),
  enabled boolean not null default false
);

create table zooget_private.hub_catalog (
  hub_slug text not null references zooget_private.hubs (slug),
  product_id uuid not null references zooget_private.products (id),
  price_paise integer not null check (price_paise > 0),
  available_units integer not null default 0 check (available_units >= 0),
  enabled boolean not null default false,
  primary key (hub_slug, product_id)
);

alter table zooget_private.cities enable row level security;
alter table zooget_private.hubs enable row level security;
alter table zooget_private.service_zones enable row level security;
alter table zooget_private.products enable row level security;
alter table zooget_private.hub_catalog enable row level security;

revoke all on all tables in schema zooget_private from public, anon, authenticated;

insert into zooget_private.cities (slug, name_en, name_ta)
values ('ramanathapuram', 'Ramanathapuram', 'இராமநாதபுரம்');

-- Operations must survey and explicitly enable the zone and hub before service begins.
insert into zooget_private.hubs (slug, city_slug, name_en, name_ta)
values ('ramanathapuram-city-center', 'ramanathapuram', 'City center', 'நகர மையம்');

create function public.storefront_catalog_v1(p_hub_slug text)
returns table (
  id text,
  slug text,
  name_en text,
  name_ta text,
  pack_size text,
  price_paise integer,
  category text
)
language sql
stable
security definer
set search_path = ''
as $$
  select p.id::text, p.slug, p.name_en, p.name_ta, p.pack_size, c.price_paise, p.category
  from zooget_private.hub_catalog as c
  join zooget_private.products as p on p.id = c.product_id
  join zooget_private.hubs as h on h.slug = c.hub_slug
  where h.slug = p_hub_slug
    and h.enabled
    and p.enabled
    and c.enabled
    and c.available_units > 0
  order by p.name_en, p.id;
$$;

create function public.check_serviceability_v1(
  p_latitude double precision,
  p_longitude double precision
)
returns table (serviceable boolean)
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when p_latitude between -90 and 90 and p_longitude between -180 and 180 then exists (
      select 1
      from zooget_private.service_zones as z
      join zooget_private.hubs as h on h.slug = z.hub_slug
      where z.enabled and h.enabled
        and extensions.st_covers(
          z.area, extensions.st_setsrid(extensions.st_makepoint(p_longitude, p_latitude), 4326)
        )
    )
    else false
  end;
$$;

revoke all on function public.storefront_catalog_v1(text) from public;
revoke all on function public.check_serviceability_v1(double precision, double precision) from public;
grant execute on function public.storefront_catalog_v1(text) to anon, authenticated;
grant execute on function public.check_serviceability_v1(double precision, double precision) to anon, authenticated;
