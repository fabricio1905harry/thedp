-- Item 29 (relatório 15-12): um único câmbio valendo em todo o sistema.
-- Antes: "Fixo" (pricing_rules.usd_rate/eur_rate, 5,60) e "Automático" (última linha de fx_rates, 5,70)
-- conviviam — a precificação usava o fixo e pagamentos/taxa bancária/conversões o automático.
-- Agora: Fixo, com atualização automática semanal.
--   * Toda nova cotação em fx_rates (automática ou digitada em Admin › Câmbio) passa a ser o câmbio fixo
--     em pricing_rules (modo manual) — e editar o câmbio em Admin › Precificação grava a mesma cotação
--     em fx_rates. Os dois lados ficam sempre iguais; latest_brl_rate() e a precificação usam o mesmo número.
--   * A atualização automática passa a ser semanal (app_settings.fx_auto.frequency = 'weekly').

create or replace function fx_rates_sync_pricing()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.base <> 'BRL' or new.quote not in ('USD', 'EUR') or new.rate <= 0 then
    return null;
  end if;
  if new.quote = 'USD' then
    update pricing_rules set usd_rate = round(new.rate, 4), updated_at = now()
     where id = 1 and fx_mode = 'manual' and usd_rate is distinct from round(new.rate, 4);
  else
    update pricing_rules set eur_rate = round(new.rate, 4), updated_at = now()
     where id = 1 and fx_mode = 'manual' and eur_rate is distinct from round(new.rate, 4);
  end if;
  return null;
end;
$$;

drop trigger if exists fx_rates_sync_pricing on fx_rates;
create trigger fx_rates_sync_pricing after insert on fx_rates
  for each row execute function fx_rates_sync_pricing();

create or replace function pricing_rules_sync_fx()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.fx_mode <> 'manual' then
    return null;
  end if;
  if new.usd_rate > 0 and new.usd_rate is distinct from round(coalesce(latest_brl_rate('USD'), 0), 4) then
    insert into fx_rates (base, quote, rate, source, provider, updated_by, fetched_at)
    values ('BRL', 'USD', new.usd_rate, 'manual', 'pricing_rules', new.updated_by, clock_timestamp());
  end if;
  if new.eur_rate > 0 and new.eur_rate is distinct from round(coalesce(latest_brl_rate('EUR'), 0), 4) then
    insert into fx_rates (base, quote, rate, source, provider, updated_by, fetched_at)
    values ('BRL', 'EUR', new.eur_rate, 'manual', 'pricing_rules', new.updated_by, clock_timestamp());
  end if;
  return null;
end;
$$;

drop trigger if exists pricing_rules_sync_fx on pricing_rules;
create trigger pricing_rules_sync_fx after insert or update of usd_rate, eur_rate, fx_mode on pricing_rules
  for each row execute function pricing_rules_sync_fx();

-- Alinha hoje: o câmbio fixo vale (vira a última cotação de fx_rates).
insert into fx_rates (base, quote, rate, source, provider)
select 'BRL', q.quote, q.rate, 'manual', 'pricing_rules'
  from pricing_rules p
  cross join lateral (values ('USD', p.usd_rate), ('EUR', p.eur_rate)) as q(quote, rate)
 where p.id = 1 and p.fx_mode = 'manual' and q.rate > 0
   and q.rate is distinct from round(coalesce(latest_brl_rate(q.quote), 0), 4);

-- Atualização automática semanal.
update app_settings
   set value = jsonb_set(coalesce(value, '{}'::jsonb), '{frequency}', '"weekly"')
 where key = 'fx_auto';
