-- =====================================================================
-- Item 42 (relatório 15/12): uma marca só — "The Dressing Project".
-- Junta as marcas duplicadas com esse nome na mais antiga (ou na de slug
-- the-dressing-project), liga a ela os produtos da Vesti sem marca e apaga
-- as duplicadas. Rode a prévia, confira e depois a transação.
-- =====================================================================

-- prévia
select b.id, b.name, b.slug, b.created_at,
       (select count(*) from products p where p.brand_id = b.id) as produtos
  from brands b
 where lower(trim(b.name)) = 'the dressing project'
 order by (b.slug = 'the-dressing-project') desc, b.created_at;

select count(*) as produtos_sem_marca from products where brand_id is null;

-- limpeza
begin;

create temp table _tdp_brand on commit drop as
select id from brands
 where lower(trim(name)) = 'the dressing project'
 order by (slug = 'the-dressing-project') desc, created_at
 limit 1;

create temp table _dup_brands on commit drop as
select id from brands
 where lower(trim(name)) = 'the dressing project'
   and id not in (select id from _tdp_brand);

update products set brand_id = (select id from _tdp_brand)
 where brand_id in (select id from _dup_brands)
    or (brand_id is null and connector_id is not null);
update lookbooks set brand_id = (select id from _tdp_brand) where brand_id in (select id from _dup_brands);
insert into tdp_edit_brands (edit_id, brand_id)
select distinct e.edit_id, (select id from _tdp_brand)
  from tdp_edit_brands e
 where e.brand_id in (select id from _dup_brands)
on conflict do nothing;
delete from brands where id in (select id from _dup_brands);

select b.name, b.slug, (select count(*) from products p where p.brand_id = b.id) as produtos
  from brands b where lower(trim(b.name)) = 'the dressing project';

commit;
