-- 0101 · Item 48 d/e (relatório 15/12)
-- d) Tamanho que o sistema não sabe ligar: pendência "SIZE MAPPING REVIEW REQUIRED"
--    no Action Center; o site esconde esse tamanho do cliente até alguém ligar
--    o tamanho (ou um apelido) em Admin › Tamanhos. BR 40 = M / US 6 e
--    BR 42 = L / US 8 (tabela da pág. 116).
-- e) Embalagens: Caixa 7 (até 12 vestidos ou 20 kg) e Caixa 8 (até 20 vestidos
--    ou 25 kg), medidas reais dos embarques. Caixas menores ficam desligadas
--    até um teste físico. Tudo editável em Admin › Embalagens.

update size_chart set letter = 'M', size_us = '6' where size_br = '40';
update size_chart set letter = 'L', size_us = '8' where size_br = '42';

create or replace function refresh_size_mapping_action()
returns integer
language plpgsql
security definer set search_path = public
as $$
declare
  n integer;
  sample text;
begin
  select count(*), string_agg(sz, ', ' order by sz)
    into n, sample
    from (
      select distinct trim(v.size) as sz
        from variants v
        join products p on p.id = v.product_id and p.status <> 'archived'
       where coalesce(trim(v.size), '') <> ''
         and not exists (
           select 1 from size_chart s
            where lower(s.size_br) = lower(trim(v.size))
               or lower(coalesce(s.letter, '')) = lower(trim(v.size))
               or exists (select 1 from unnest(s.aliases) a where lower(a) = lower(trim(v.size)))
         )
       limit 50
    ) x;
  if n > 0 then
    perform raise_action(
      'size_mapping_review', 'size_mapping_review',
      'SIZE MAPPING REVIEW REQUIRED — ' || n || ' tamanho(s) do fornecedor sem par na tabela (escondidos do cliente até revisar em Admin › Tamanhos): ' || left(sample, 120),
      null, null, null, null, null, null, n, '/admin/tamanhos'
    );
  else
    perform resolve_action('size_mapping_review');
  end if;
  return n;
end;
$$;

select refresh_size_mapping_action();

-- e) boxes
insert into packaging_types (code, name, length_cm, width_cm, height_cm, empty_weight_kg, max_weight_kg, active)
values ('DHL_BOX_7', 'DHL Caixa 7', 48.1, 40.4, 38.9, 0, 20, true)
on conflict (code) do update set
  name = excluded.name, length_cm = excluded.length_cm, width_cm = excluded.width_cm,
  height_cm = excluded.height_cm, empty_weight_kg = excluded.empty_weight_kg,
  max_weight_kg = excluded.max_weight_kg, active = true;

update packaging_types
   set name = 'DHL Caixa 8', length_cm = 54.1, width_cm = 44.4, height_cm = 40.9,
       empty_weight_kg = 0, max_weight_kg = 25, active = true
 where code = 'DHL_BOX_8';

-- smaller boxes (2 to 6) only after a physical test
update packaging_types set active = false where code not in ('DHL_BOX_7', 'DHL_BOX_8');

-- capacity rules for dresses: Caixa 7 up to 12, Caixa 8 up to 20 (weight limit applies too)
update packaging_capacity_rules set active = false
 where lower(category) in ('vestidos', 'dresses')
   and packaging_type_id in (select id from packaging_types where code not in ('DHL_BOX_7', 'DHL_BOX_8'));

delete from packaging_capacity_rules
 where lower(category) in ('vestidos', 'dresses')
   and packaging_type_id in (select id from packaging_types where code in ('DHL_BOX_7', 'DHL_BOX_8'));

insert into packaging_capacity_rules (packaging_type_id, category, min_quantity, max_quantity, active)
select id, 'Vestidos', 1, case code when 'DHL_BOX_7' then 12 else 20 end, true
  from packaging_types where code in ('DHL_BOX_7', 'DHL_BOX_8');
