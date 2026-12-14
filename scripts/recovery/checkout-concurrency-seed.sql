begin;

do $$
begin
  if current_database() <> 'zooget_checkout_concurrency'
    or current_setting('listen_addresses') <> '' or inet_server_addr() is not null
    or zooget_private.production_pilot_is_designated() then
    raise exception 'Checkout fixtures require the disposable local checkout database';
  end if;
end;
$$;

insert into auth.users (id) values /* test customers */;
insert into zooget_private.staging_checkout_testers (user_id)
select id from auth.users;

update zooget_private.hubs set enabled = true, checkout_enabled = true
where slug = 'ramanathapuram-city-center';
insert into zooget_private.service_zones (hub_slug, area, enabled)
values ('ramanathapuram-city-center',
  extensions.st_geomfromtext('POLYGON((78 9,79 9,79 10,78 10,78 9))', 4326), true);

insert into zooget_private.products (id, slug, name_en, name_ta, pack_size, category, enabled)
values
  ('49200000-0000-4000-8000-000000000001', 'concurrency-rice', 'Rehearsal rice', 'சோதனை அரிசி', '1 kg', 'pantry', true),
  ('49200000-0000-4000-8000-000000000002', 'concurrency-dal', 'Rehearsal dal', 'சோதனை பருப்பு', '1 kg', 'pantry', true),
  ('49200000-0000-4000-8000-000000000003', 'concurrency-last-unit', 'Rehearsal last unit', 'சோதனைப் பொருள்', '1 kg', 'pantry', true);

insert into zooget_private.hub_catalog (hub_slug, product_id, price_paise, available_units, enabled)
select 'ramanathapuram-city-center', fixture.id::uuid, fixture.price, fixture.units, true
from (values /* test stock */) fixture(id, price, units);

create schema zooget_rehearsal;
grant usage on schema zooget_rehearsal to authenticated;

create function zooget_rehearsal.try_last_unit(p_items jsonb, p_request uuid, p_address text)
returns jsonb
language plpgsql
set search_path = ''
as $$
begin
  return (select to_jsonb(r) from public.reserve_checkout_v2(9.5, 78.5, p_items, p_request, p_address, 'Synthetic landmark') r);
exception when raise_exception then
  if sqlerrm <> 'stock_unavailable' then
    raise;
  end if;
  return 'null'::jsonb;
end;
$$;

revoke execute on function zooget_rehearsal.try_last_unit(jsonb, uuid, text) from public;
grant execute on function zooget_rehearsal.try_last_unit(jsonb, uuid, text) to authenticated;

commit;
