-- 0104 · Item 17 (relatório 15/12): fila de NCM que se atualiza sozinha.
-- Antes, todo produto com algum dado herdado da categoria ficava "pendente",
-- mesmo com NCM, HS, peso e medidas preenchidos. Agora fica na fila só o
-- produto que ainda não tem algum desses dados, e ele sai sozinho quando passa
-- a ter (digitado, por regra de composição ou pela categoria).

CREATE OR REPLACE FUNCTION public.products_inherit_shipping()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  cat category_shipping_defaults;
  par category_shipping_defaults;
  sup category_supplier_defaults;
  r hs_rules;
  m hs_codes_master;
  inherited text[] := coalesce(new.shipping_inherited, '{}');
  catkey text := tdp_category_key(new.category);
  ckey text := tdp_composition_key(new.composition);
  refresh boolean;
  v_ncm text; v_hs text; v_w integer; v_d jsonb;
  ncm_rule boolean := false; hs_rule boolean := false; w_rule boolean := false; d_rule boolean := false;
  empty_d boolean;
begin
  refresh := tg_op = 'INSERT'
    or new.category is distinct from old.category
    or new.connector_id is distinct from old.connector_id
    or new.composition is distinct from old.composition
    or coalesce(current_setting('tdp.reapply_category', true), '') = 'on';

  -- a value edited by hand is no longer inherited
  if tg_op = 'UPDATE' then
    if new.ncm is distinct from old.ncm then inherited := array_remove(inherited, 'ncm'); end if;
    if new.hs_code is distinct from old.hs_code then inherited := array_remove(inherited, 'hs_code'); end if;
    if new.weight_g is distinct from old.weight_g then inherited := array_remove(inherited, 'weight_g'); end if;
    if new.dims_cm is distinct from old.dims_cm then inherited := array_remove(inherited, 'dims_cm'); end if;
  end if;
  inherited := array_remove(inherited, 'composition');

  if catkey <> '' then
    select * into cat from category_shipping_defaults where tdp_category_key(category) = catkey limit 1;
    if cat.category is not null and cat.parent_category is not null then
      select * into par from category_shipping_defaults where category = cat.parent_category;
    end if;
    if new.connector_id is not null then
      select * into sup from category_supplier_defaults s where s.connector_id = new.connector_id and tdp_category_key(s.category) = catkey limit 1;
    end if;
    if ckey is not null then
      select * into r from hs_rules where category_key = catkey and composition_key = ckey and active;
    end if;
  end if;

  -- candidate values
  if r.id is not null and regexp_replace(coalesce(r.hs_code, ''), '\D', '', 'g') ~ '^\d{8}$' then
    v_ncm := regexp_replace(r.hs_code, '\D', '', 'g'); ncm_rule := true;
  else
    v_ncm := coalesce(nullif(cat.ncm, ''), nullif(par.ncm, ''));
  end if;
  if r.id is not null and r.hs_code is not null then
    v_hs := r.hs_code; hs_rule := true;
  else
    v_hs := coalesce(nullif(cat.hs_code, ''), nullif(left(cat.ncm, 6), ''), nullif(par.hs_code, ''), nullif(left(par.ncm, 6), ''));
  end if;
  select * into m from hs_codes_master where code = coalesce(nullif(trim(new.hs_code), ''), v_hs);
  if sup.weight_g is not null then v_w := sup.weight_g;
  elsif r.id is not null and r.weight_g is not null then v_w := r.weight_g; w_rule := true;
  else v_w := coalesce(cat.weight_g, par.weight_g, m.default_weight_g);
  end if;
  if sup.dims_cm is not null and sup.dims_cm <> '{}'::jsonb then v_d := sup.dims_cm;
  elsif r.id is not null and r.dims_cm is not null and r.dims_cm <> '{}'::jsonb then v_d := r.dims_cm; d_rule := true;
  else
    v_d := case
      when cat.dims_cm is not null and cat.dims_cm <> '{}'::jsonb then cat.dims_cm
      when par.dims_cm is not null and par.dims_cm <> '{}'::jsonb then par.dims_cm
      when m.default_dims_cm is not null and m.default_dims_cm <> '{}'::jsonb then m.default_dims_cm
    end;
  end if;

  -- NCM
  if coalesce(trim(new.ncm), '') = '' or (refresh and 'ncm' = any(inherited)) then
    new.ncm := v_ncm;
    inherited := array_remove(inherited, 'ncm');
    if v_ncm is not null and not ncm_rule then inherited := array_append(inherited, 'ncm'); end if;
  end if;
  -- HS
  if coalesce(trim(new.hs_code), '') = '' or (refresh and 'hs_code' = any(inherited)) then
    new.hs_code := v_hs;
    inherited := array_remove(inherited, 'hs_code');
    if v_hs is not null and not hs_rule then inherited := array_append(inherited, 'hs_code'); end if;
  end if;
  -- weight
  if new.weight_g is null or (refresh and 'weight_g' = any(inherited)) then
    new.weight_g := v_w;
    inherited := array_remove(inherited, 'weight_g');
    if v_w is not null and not w_rule then inherited := array_append(inherited, 'weight_g'); end if;
  end if;
  -- dimensions
  -- the Admin form used to save empty dimensions as {"length": null, ...}: that is empty too
  empty_d := new.dims_cm is null or jsonb_typeof(new.dims_cm) <> 'object'
    or coalesce(nullif(new.dims_cm ->> 'length', ''), '0')::numeric <= 0;
  if empty_d or (refresh and 'dims_cm' = any(inherited)) then
    new.dims_cm := v_d;
    inherited := array_remove(inherited, 'dims_cm');
    if v_d is not null and not d_rule then inherited := array_append(inherited, 'dims_cm'); end if;
  end if;

  -- new composition: there is no rule for this category + composition yet
  if catkey <> '' and ckey is not null and r.id is null and cardinality(inherited) > 0 then
    inherited := array_append(inherited, 'composition');
  end if;

  new.shipping_inherited := inherited;
  -- item 17: the NCM queue lists only products that still MISS data; a product that has NCM, HS,
  -- weight and dimensions (typed, from a rule or from its category) leaves the queue by itself
  new.hs_review_status := case
    when coalesce(trim(new.ncm), '') = '' or coalesce(trim(new.hs_code), '') = '' or new.weight_g is null
      or new.dims_cm is null or jsonb_typeof(new.dims_cm) <> 'object'
      or coalesce(nullif(new.dims_cm ->> 'length', ''), '0')::numeric <= 0
    then 'needs_review' else 'ok' end;
  return new;
end;
$function$;

-- re-evaluate every product now
update products set shipping_inherited = shipping_inherited;
