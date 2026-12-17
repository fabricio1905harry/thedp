-- Item 57 (relatório 15-12): meta de margem com alerta.
-- Antes a meta do alerta era a própria margem de precificação, então um produto com preço calculado pela regra
-- nunca ficava "abaixo da meta". Agora há uma META separada (definida pelo Afonso):
--   * pricing_rules.margin_goal_pct  — meta global (vazio = usa a margem desejada da precificação, como antes)
--   * category_pricing.margin_goal_pct — meta por categoria (vazio = meta global)
-- tdp_product_margin() compara a margem real (USD e EUR) com essa meta; o produto abaixo dela entra no
-- Action Center ("Margem abaixo da meta"). Mudar uma meta reavalia o alerta de todos os produtos na hora.

alter table pricing_rules add column if not exists margin_goal_pct numeric(6,2)
  check (margin_goal_pct is null or (margin_goal_pct >= 0 and margin_goal_pct < 95));
alter table category_pricing add column if not exists margin_goal_pct numeric(6,2)
  check (margin_goal_pct is null or (margin_goal_pct >= 0 and margin_goal_pct < 95));

CREATE OR REPLACE FUNCTION public.tdp_product_margin(p_product uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  p products;
  r pricing_rules;
  fixed numeric;
  cost numeric;
  other_pct numeric;
  target numeric;
  cat_margin numeric;
  cat_goal numeric;
  goal numeric;
  usd_rate numeric;
  eur_rate numeric;
  m_usd numeric;
  m_eur numeric;
  worst numeric;
begin
  select * into p from products where id = p_product;
  select * into r from pricing_rules where id = 1;
  if p.id is null or r is null then return null; end if;

  select coalesce(sum(nullif(e ->> 'amount', '')::numeric), 0) into fixed from jsonb_array_elements(r.fixed_costs) e;
  cost := coalesce(p.original_price, 0) + fixed + coalesce(p.extra_cost_brl, 0);
  other_pct := coalesce(p.commission_pct_override, r.commission_pct) + r.icms_pct + r.pis_cofins_pct + r.card_fee_pct;
  select cp.margin_pct, cp.margin_goal_pct into cat_margin, cat_goal from category_pricing cp where cp.category = p.category;
  target := coalesce(p.margin_pct_override, cat_margin, r.margin_pct);
  -- item 57: the alert goal (category goal → global goal → the pricing margin itself)
  goal := coalesce(cat_goal, r.margin_goal_pct, target);

  if r.fx_mode = 'auto' then
    select f.rate into usd_rate from fx_rates f where f.base = 'BRL' and f.quote = 'USD' order by f.fetched_at desc limit 1;
    select f.rate into eur_rate from fx_rates f where f.base = 'BRL' and f.quote = 'EUR' order by f.fetched_at desc limit 1;
  end if;
  usd_rate := coalesce(nullif(usd_rate, 0), r.usd_rate);
  eur_rate := coalesce(nullif(eur_rate, 0), r.eur_rate);

  if p.price_usd > 0 and cost > 0 then
    m_usd := ((p.price_usd * usd_rate) * (1 - other_pct / 100) - cost) / (p.price_usd * usd_rate) * 100;
  end if;
  if p.price_eur > 0 and cost > 0 then
    m_eur := ((p.price_eur * eur_rate) * (1 - other_pct / 100) - cost) / (p.price_eur * eur_rate) * 100;
  end if;
  worst := least(coalesce(m_usd, m_eur), coalesce(m_eur, m_usd));

  return jsonb_build_object(
    'cost_brl', round(cost, 2),
    'fixed_brl', round(fixed, 2),
    'usd_rate', usd_rate,
    'eur_rate', eur_rate,
    'margin_usd', round(m_usd, 1),
    'margin_eur', round(m_eur, 1),
    'target', goal,
    'pricing_margin', target,
    'status', case when worst is null then 'NO_PRICE' when worst < goal - 0.05 then 'MARGIN_BELOW_TARGET' else 'OK' end
  );
end;
$function$;

create or replace function recheck_margin_alerts(p_category text default null)
returns integer language plpgsql security definer set search_path = public as $$
declare
  pr record;
  info jsonb;
  worst numeric;
  n integer := 0;
begin
  for pr in
    select id, slug, title, price_brl from products
     where status <> 'archived' and coalesce(price_brl, 0) > 0
       and (p_category is null or category = p_category)
  loop
    info := tdp_product_margin(pr.id);
    if info is not null and info ->> 'status' = 'MARGIN_BELOW_TARGET' then
      worst := least(coalesce((info ->> 'margin_usd')::numeric, 999), coalesce((info ->> 'margin_eur')::numeric, 999));
      perform raise_action('margin_below_target', 'margin_below_target:' || pr.id,
        'Margin ' || worst || '% (target ' || (info ->> 'target') || '%)', 'product', pr.id, pr.slug,
        pr.title, pr.price_brl, 'BRL', 1, '/admin/produtos/' || pr.id);
      n := n + 1;
    else
      perform resolve_action('margin_below_target:' || pr.id);
    end if;
  end loop;
  return n;
end;
$$;
grant execute on function recheck_margin_alerts(text) to service_role;

create or replace function margin_goal_changed()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_table_name = 'pricing_rules' then
    perform recheck_margin_alerts(null);
  elsif tg_op = 'DELETE' then
    perform recheck_margin_alerts(old.category);
  else
    perform recheck_margin_alerts(new.category);
  end if;
  return null;
end;
$$;

drop trigger if exists pricing_rules_margin_goal on pricing_rules;
create trigger pricing_rules_margin_goal after update of margin_goal_pct on pricing_rules
  for each row when (old.margin_goal_pct is distinct from new.margin_goal_pct)
  execute function margin_goal_changed();

drop trigger if exists category_pricing_margin_goal on category_pricing;
create trigger category_pricing_margin_goal after insert or update of margin_goal_pct or delete on category_pricing
  for each row execute function margin_goal_changed();
