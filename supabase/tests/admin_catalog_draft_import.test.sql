begin;

create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;

select plan(25);

select ok(has_function_privilege('authenticated', 'public.admin_import_catalog_drafts_v1(text,jsonb)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.admin_import_catalog_drafts_v1(text,jsonb)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.admin_import_catalog_drafts_v1(text,jsonb)', 'EXECUTE'),
  'The import RPC is only available to authenticated sessions');

insert into auth.users(id) values
  ('41400000-0000-4000-8000-000000000001'),
  ('41400000-0000-4000-8000-000000000002'),
  ('41400000-0000-4000-8000-000000000003');
insert into zooget_private.hubs(slug, city_slug, name_en, name_ta)
values ('catalog-import-other-hub', 'ramanathapuram', 'Other hub', 'மற்ற மையம்');
insert into zooget_private.hub_staff_memberships(hub_slug, user_id, role, active) values
  ('ramanathapuram-city-center', '41400000-0000-4000-8000-000000000001', 'admin', true),
  ('ramanathapuram-city-center', '41400000-0000-4000-8000-000000000002', 'admin', false),
  ('catalog-import-other-hub', '41400000-0000-4000-8000-000000000003', 'admin', true);
update zooget_private.hubs set enabled = true where slug = 'ramanathapuram-city-center';
with visible as (
  insert into zooget_private.products(slug, name_en, name_ta, pack_size, category, enabled)
  values ('catalog-visible-control', 'Visible grocery', 'விற்பனையில் உள்ள பொருள்', '1 kg', 'pantry', true) returning id
)
insert into zooget_private.hub_catalog(hub_slug, product_id, price_paise, available_units, enabled)
select 'ramanathapuram-city-center', id, 1000, 2, true from visible;

create function pg_temp.catalog_draft(p_number integer)
returns jsonb language sql immutable as $$
  select jsonb_build_object('slug', 'catalog-draft-' || lpad(p_number::text, 3, '0'),
    'name_en', 'Draft grocery ' || p_number, 'name_ta', 'சோதனை பொருள் ' || p_number,
    'pack_size', case when p_number % 2 = 0 then '500 g' else '1 kg' end,
    'category', (array['pantry', 'produce', 'household'])[p_number % 3 + 1],
    'price_paise', 1000 + p_number,
    'image_url', case when p_number % 2 = 1 then 'https://photos.example.com/catalog/draft-' || p_number || '.webp' end);
$$;

create function pg_temp.catalog_import_error(p_rows jsonb)
returns jsonb language plpgsql as $$
declare
  v_detail text;
begin
  perform public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', p_rows);
  return null;
exception when raise_exception then
  get stacked diagnostics v_detail = pg_exception_detail;
  return jsonb_build_object('message', sqlerrm, 'detail', v_detail);
end;
$$;

create temporary table catalog_import_snapshots (snapshot jsonb not null);
grant select, insert on catalog_import_snapshots to authenticated;

set local role authenticated;
set local request.jwt.claim.sub = '41400000-0000-4000-8000-000000000002';
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', jsonb_build_array(pg_temp.catalog_draft(1)))$$,
  'P0001', 'forbidden', 'An inactive city-center admin cannot import');
set local request.jwt.claim.sub = '41400000-0000-4000-8000-000000000003';
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', jsonb_build_array(pg_temp.catalog_draft(1)))$$,
  'P0001', 'forbidden', 'An active admin from another hub cannot import into city center');
select throws_ok($$select public.admin_import_catalog_drafts_v1('catalog-import-other-hub', jsonb_build_array(pg_temp.catalog_draft(1)))$$,
  'P0001', 'forbidden', 'The launch import cannot target another hub');
set local request.jwt.claim.sub = '41400000-0000-4000-8000-000000000001';
set local request.jwt.claims = '{"aal":"aal1"}';
select is(public.admin_import_catalog_drafts_v1('ramanathapuram-city-center',
  jsonb_build_array(pg_temp.catalog_draft(1) || '{"slug":"catalog-staging-draft"}')), '{"created":1,"preserved":0}'::jsonb,
  'The authorized staging admin can create drafts without paid-pilot assurance');
reset role;
select zooget_private.designate_production_pilot();

set local role authenticated;
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', jsonb_build_array(pg_temp.catalog_draft(1)))$$,
  '42501', 'mfa_required', 'A designated pilot requires verified assurance even to create an unpublished draft');
set local request.jwt.claims = '{"aal":"aal2"}';
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', '{}'::jsonb)$$,
  'P0001', 'invalid_catalog_import', 'The payload must be an array');
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', '[]'::jsonb)$$,
  'P0001', 'invalid_catalog_import', 'The payload must contain at least one row');
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center',
  (select jsonb_agg(pg_temp.catalog_draft(n)) from generate_series(1, 501) n))$$,
  'P0001', 'invalid_catalog_import', 'The import cannot exceed 500 rows');
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center',
  jsonb_build_array(pg_temp.catalog_draft(1) || jsonb_build_object('name_en', repeat('அ', 350000))))$$,
  'P0001', 'invalid_catalog_import', 'A large multibyte payload is rejected by byte size');
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center',
  jsonb_build_array(pg_temp.catalog_draft(1) || '{"enabled":true,"available_units":9}'))$$,
  'P0001', 'invalid_catalog_import', 'The input cannot set a listing state or stock');
select is(pg_temp.catalog_import_error(jsonb_build_array(pg_temp.catalog_draft(1), pg_temp.catalog_draft(1))),
  '{"message":"invalid_catalog_import","detail":"catalog-draft-001"}'::jsonb, 'In-file duplicate errors identify the valid slug');
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center',
  jsonb_build_array(pg_temp.catalog_draft(1), pg_temp.catalog_draft(2) - 'name_ta'))$$,
  'P0001', 'invalid_catalog_import', 'Every row must have a Tamil product name');
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center',
  jsonb_build_array(pg_temp.catalog_draft(1) || '{"price_paise":24.5}'))$$,
  'P0001', 'invalid_catalog_import', 'Prices must be whole paise');
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center',
  jsonb_build_array(pg_temp.catalog_draft(1) || '{"image_url":"https://photos.example.com/photo.webp?token=secret"}'))$$,
  'P0001', 'invalid_catalog_import', 'Photos use the existing public image URL rules');

select is(public.admin_import_catalog_drafts_v1('ramanathapuram-city-center',
  (select jsonb_agg(pg_temp.catalog_draft(n) order by n desc) from generate_series(1, 500) n)),
  '{"created":500,"preserved":0}'::jsonb, 'One batch supports the complete 500-item launch catalog');
insert into catalog_import_snapshots values (public.admin_catalog_v1('ramanathapuram-city-center'));
select is(public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', (select jsonb_agg(
  case when n % 2 = 0 then pg_temp.catalog_draft(n) - 'image_url' else pg_temp.catalog_draft(n) end order by n)
  from generate_series(1, 500) n)), '{"created":0,"preserved":500}'::jsonb,
  'A reordered retry and an omitted null photo preserve each identical draft');
select is(public.admin_catalog_v1('ramanathapuram-city-center'), (select snapshot from catalog_import_snapshots),
  'Replay preserves every product ID and catalog revision');

select is(pg_temp.catalog_import_error(jsonb_build_array(pg_temp.catalog_draft(1) || '{"price_paise":2000}', pg_temp.catalog_draft(0))),
  '{"message":"catalog_import_conflict","detail":"catalog-draft-001"}'::jsonb,
  'A valid new slug and a changed draft in the same batch report the conflicting slug');
select is(public.admin_catalog_v1('ramanathapuram-city-center'), (select snapshot from catalog_import_snapshots),
  'A mixed conflict rolls back new rows processed before the conflicting slug');
reset role;

select ok((select count(*) = 500 and bool_and(c.hub_slug = 'ramanathapuram-city-center'
    and not c.enabled and c.available_units = 0 and c.price_paise = (d.payload->>'price_paise')::integer
    and (p.name_en, p.name_ta, p.pack_size, p.category, p.image_url) is not distinct from
      (d.payload->>'name_en', d.payload->>'name_ta', d.payload->>'pack_size', d.payload->>'category', d.payload->>'image_url'))
  from generate_series(1, 500) n cross join lateral (select pg_temp.catalog_draft(n) as payload) d
  join zooget_private.products p on p.slug = d.payload->>'slug' join zooget_private.hub_catalog c on c.product_id = p.id),
  'Every launch item preserves distinct metadata and is linked only as a disabled zero-stock city-center draft');
set local role anon;
select results_eq($$select 1 as version, slug from public.storefront_catalog_v1('ramanathapuram-city-center')
  union all select 2, slug from public.storefront_catalog_v2('ramanathapuram-city-center') order by 1$$,
  $$values (1,'catalog-visible-control'::text), (2,'catalog-visible-control'::text)$$,
  'Both public storefront versions exclude drafts from an otherwise visible catalog');
reset role;

update zooget_private.hub_catalog c set enabled = p.slug = 'catalog-draft-003',
  available_units = case when p.slug = 'catalog-draft-004' then 2 else 0 end
from zooget_private.products p where c.product_id = p.id and p.slug in ('catalog-draft-003', 'catalog-draft-004');
insert into zooget_private.hub_catalog(hub_slug, product_id, price_paise)
select 'catalog-import-other-hub', id, 1005 from zooget_private.products where slug = 'catalog-draft-005';

set local role authenticated;
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', jsonb_build_array(pg_temp.catalog_draft(3)))$$,
  'P0001', 'catalog_import_conflict', 'An enabled listing cannot be treated as a draft even at zero stock');
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', jsonb_build_array(pg_temp.catalog_draft(4)))$$,
  'P0001', 'catalog_import_conflict', 'A disabled listing with stock cannot be treated as a draft');
select throws_ok($$select public.admin_import_catalog_drafts_v1('ramanathapuram-city-center', jsonb_build_array(pg_temp.catalog_draft(5)))$$,
  'P0001', 'catalog_import_conflict', 'An otherwise identical draft linked to another hub cannot be reused');

select * from finish();
rollback;
