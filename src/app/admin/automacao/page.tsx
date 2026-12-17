import { createClient } from "@/lib/supabase/server";
import { SuppliersAdmin, type SupplierRow } from "@/components/suppliers-admin";

async function getConnectors() {
  if (!process.env.NEXT_PUBLIC_SUPABASE_URL) return null;
  try {
    const supabase = await createClient();
    const withHold = await supabase
      .from("connectors")
      .select("id, supplier_name, supplier_url, status, included_in_contract, stock_hold_hours")
      .order("supplier_name");
    if (!withHold.error) return { rows: (withHold.data ?? []) as SupplierRow[], urlAvailable: true };
    // before migration 0109 there is no stock_hold_hours column
    const withUrl = await supabase
      .from("connectors")
      .select("id, supplier_name, supplier_url, status, included_in_contract")
      .order("supplier_name");
    if (!withUrl.error) return { rows: (withUrl.data ?? []) as SupplierRow[], urlAvailable: true };
    // before migration 0091 there is no supplier_url column
    const { data } = await supabase.from("connectors").select("id, supplier_name, status, included_in_contract").order("supplier_name");
    return { rows: (data ?? []) as SupplierRow[], urlAvailable: false };
  } catch {
    return null;
  }
}

async function getRecentRuns(connectorIds: string[]) {
  if (connectorIds.length === 0) return [];
  try {
    const supabase = await createClient();
    const { data } = await supabase
      .from("sync_runs")
      .select("*")
      .in("connector_id", connectorIds)
      .order("started_at", { ascending: false })
      .limit(20);
    return data ?? [];
  } catch {
    return [];
  }
}

export default async function AdminAutomacaoPage() {
  const connectors = await getConnectors();
  const runs = connectors ? await getRecentRuns(connectors.rows.map((c) => c.id)) : [];
  const connectorName = (id: string) =>
    connectors?.rows.find((c) => c.id === id)?.supplier_name ?? id;

  return (
    <div>
      <h1 className="font-serif text-2xl mb-2">Automação</h1>
      <p className="text-sm text-muted mb-6">
        Fornecedores (conectores n8n) e o histórico das sincronizações. Cadastre aqui o nome e a URL de cada fornecedor;
        o nome é o que a importação usa para vincular os produtos a ele. Cada importação aparece em Sincronizações (novos,
        alterados, erros). Produto já aprovado não é sobrescrito: só custo, estoque e fotos novas (para revisão) entram.
        “Sincronizar agora” chama o fluxo do n8n (variável N8N_SYNC_WEBHOOK_URL).
      </p>
      {connectors === null ? (
        <p className="text-sm text-muted">Não foi possível carregar os conectores.</p>
      ) : (
        <>
          <SuppliersAdmin rows={connectors.rows} urlAvailable={connectors.urlAvailable} />

          <h2 className="text-sm font-medium uppercase tracking-wide mb-3">Sincronizações recentes</h2>
          {runs.length === 0 ? (
            <p className="text-sm text-muted">
              Nenhuma sincronização registrada ainda — cada importação do n8n (/api/ingest/product) passa a aparecer aqui
              depois da migração 0110.
            </p>
          ) : (
            <table className="w-full text-sm">
              <thead>
                <tr className="text-left text-xs text-muted uppercase border-b border-border">
                  <th className="py-2 pr-4">Fornecedor</th>
                  <th className="py-2 pr-4">Início</th>
                  <th className="py-2 pr-4">Fim</th>
                  <th className="py-2 pr-4">Novos</th>
                  <th className="py-2 pr-4">Alterados</th>
                  <th className="py-2 pr-4" title="Produtos aprovados: só custo, estoque e fotos novas entram">Aprovados protegidos</th>
                  <th className="py-2">Erros</th>
                </tr>
              </thead>
              <tbody>
                {runs.map((r) => (
                  <tr key={r.id} className="border-b border-border">
                    <td className="py-2 pr-4">{connectorName(r.connector_id)}</td>
                    <td className="py-2 pr-4">{new Date(r.started_at).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" })}</td>
                    <td className="py-2 pr-4">
                      {r.finished_at ? new Date(r.finished_at).toLocaleString("pt-BR", { timeZone: "America/Sao_Paulo" }) : "em execução…"}
                    </td>
                    <td className="py-2 pr-4">{r.created}</td>
                    <td className="py-2 pr-4">{r.updated}</td>
                    <td className="py-2 pr-4">{r.protected ?? "—"}</td>
                    <td className="py-2">
                      <span className={r.failed > 0 ? "text-accent font-medium" : ""}>
                        {r.failed}
                      </span>
                      {Array.isArray(r.error_log) && r.error_log.length > 0 && (
                        <details className="text-xs text-muted">
                          <summary className="cursor-pointer">ver</summary>
                          <ul className="list-disc pl-4">
                            {(r.error_log as { ref?: string | null; error?: string }[]).slice(0, 10).map((e, i) => (
                              <li key={i}>
                                {e.ref ? `${e.ref}: ` : ""}
                                {e.error}
                              </li>
                            ))}
                          </ul>
                        </details>
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
        </>
      )}
    </div>
  );
}
