import { getLatestFxRates, isStale, FX_STALE_DAYS } from "@/lib/fx";
import { FxRateField } from "@/components/fx-rate-field";
import { FxUpdateNowButton } from "@/components/fx-update-now-button";
import { FxSettingsForm } from "@/components/fx-settings-form";
import { getFxSettings } from "@/lib/fx-auto";
import { createServiceRoleClient } from "@/lib/supabase/server";

export default async function AdminCambioPage() {
  const rates = await getLatestFxRates();
  const fxSettings = await getFxSettings();
  const { data: rules } = await createServiceRoleClient().from("pricing_rules").select("fx_mode, usd_rate, eur_rate").eq("id", 1).maybeSingle();
  const fixed = rules?.fx_mode !== "auto";
  const fmt = (n: number | null | undefined) => (n == null ? "—" : `R$ ${Number(n).toFixed(4).replace(".", ",")}`);
  const inUse = fixed && rules
    ? { usd: Number(rules.usd_rate), eur: Number(rules.eur_rate) }
    : { usd: rates.USD?.rate ?? null, eur: rates.EUR?.rate ?? null };
  const hasStaleRate =
    (rates.USD && isStale(rates.USD.fetchedAt)) ||
    (rates.EUR && isStale(rates.EUR.fetchedAt));

  return (
    <div>
      <h1 className="font-serif text-2xl mb-2">Configurações Financeiras & Câmbio</h1>
      <p className="text-sm text-muted mb-6 max-w-xl">
        A cotação é atualizada automaticamente (fonte e frequência configuráveis abaixo) e pode ser
        atualizada na hora com ATUALIZAR CÂMBIO AGORA ou digitada manualmente abaixo. O preço exibido para os
        compradores usa sempre a última cotação salva. Cotações sem atualização há mais de {FX_STALE_DAYS} dias
        são sinalizadas com um alerta; falhas na atualização automática entram no Action Center.
      </p>

      <div className="mb-6 p-4 border-2 border-foreground rounded-md max-w-2xl text-sm">
        <strong>Câmbio em uso:</strong> USD {fmt(inUse.usd)} · EUR {fmt(inUse.eur)}
        <span className="block text-xs text-muted mt-1">
          {fixed
            ? `Câmbio fixo (Admin › Precificação), atualizado automaticamente ${fxSettings.enabled ? (fxSettings.frequency === "weekly" ? "toda semana" : "todo dia") : "— atualização automática desligada"}. É o mesmo valor usado nos preços, pagamentos, taxa bancária e conversões.`
            : "Modo automático: vale sempre a última cotação abaixo."}
          {fxSettings.last_run ? ` Última atualização automática: ${new Date(fxSettings.last_run.at).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" })}${fxSettings.last_run.ok ? "" : " (falhou — mantido o último câmbio)"}.` : ""}
        </span>
      </div>

      <FxSettingsForm settings={fxSettings} />

      <FxUpdateNowButton />

      {hasStaleRate && (
        <div className="mb-6 p-4 bg-surface border-2 border-foreground text-foreground text-sm rounded-md max-w-2xl">
          <strong>⚠️ Alerta de Câmbio Desatualizado:</strong> Uma ou mais cotações de moeda não são atualizadas há mais de {FX_STALE_DAYS} dias. Verifique os valores abaixo e salve a nova taxa para garantir a precificação correta.
        </div>
      )}

      <div className="flex flex-wrap gap-6">
        <FxRateField
          quote="USD"
          currentRate={rates.USD?.rate ?? null}
          fetchedAt={rates.USD?.fetchedAt ?? null}
          updatedByEmail={rates.USD?.updatedByEmail ?? null}
          stale={rates.USD ? isStale(rates.USD.fetchedAt) : false}
        />
        <FxRateField
          quote="EUR"
          currentRate={rates.EUR?.rate ?? null}
          fetchedAt={rates.EUR?.fetchedAt ?? null}
          updatedByEmail={rates.EUR?.updatedByEmail ?? null}
          stale={rates.EUR ? isStale(rates.EUR.fetchedAt) : false}
        />
      </div>
    </div>
  );
}
