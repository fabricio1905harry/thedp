"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";
import { guardStaff } from "@/lib/admin-guard";

type Result = { error?: string; ok?: boolean };

export interface SupplierInput {
  /** empty for a new supplier */
  id: string;
  name: string;
  url: string;
  status: "active" | "pending" | "not_built";
  includedInContract: boolean;
  /** item 59: temporary stock hold the supplier gives (hours; 0 = no hold) */
  holdHours?: number;
}

const STATUSES = ["active", "pending", "not_built"] as const;

function cleanUrl(raw: string): string | null | "invalid" {
  const v = raw.trim();
  if (!v) return null;
  const withProto = /^https?:\/\//i.test(v) ? v : `https://${v}`;
  try {
    const u = new URL(withProto);
    if (!u.hostname.includes(".")) return "invalid";
    return u.toString().slice(0, 500);
  } catch {
    return "invalid";
  }
}

function refresh() {
  revalidatePath("/admin/automacao");
  revalidatePath("/admin/categorias");
  revalidatePath("/admin/produtos");
}

/** Registers / edits a supplier (connector): name and site URL, plus status and contract. */
export async function saveSupplier(i: SupplierInput): Promise<Result> {
  const g = await guardStaff();
  if (!g.staff) return { error: g.error };
  const name = i.name.trim().replace(/\s+/g, " ").slice(0, 120);
  if (!name) return { error: "Informe o nome do fornecedor." };
  const url = cleanUrl(i.url);
  if (url === "invalid") return { error: "URL inválida. Ex.: https://www.fornecedor.com.br" };
  const status = STATUSES.includes(i.status) ? i.status : "not_built";

  const supabase = await createClient();
  const holdHours = Math.max(0, Math.min(720, Math.round(Number(i.holdHours ?? 48))));
  if (!Number.isFinite(holdHours)) return { error: "Horas de reserva inválidas (0 a 720)." };
  const row = {
    supplier_name: name,
    supplier_url: url,
    status,
    included_in_contract: i.includedInContract,
    stock_hold_hours: holdHours,
    updated_at: new Date().toISOString(),
  };
  const { error } = i.id
    ? await supabase.from("connectors").update(row).eq("id", i.id)
    : await supabase.from("connectors").insert(row);
  if (error) {
    if (error.message.includes("connectors_supplier_name_key") || error.code === "23505") return { error: "Já existe um fornecedor com esse nome." };
    if (/stock_hold_hours/.test(error.message)) return { error: "Rode a migration 0109 no Supabase para salvar as horas de reserva." };
    if (/supplier_url|updated_at/.test(error.message)) return { error: "Rode a migration 0091 no Supabase para salvar a URL do fornecedor." };
    return { error: error.message };
  }
  refresh();
  return { ok: true };
}

/** Removes a supplier that has no products and no sync history yet (otherwise set it as "não construído"). */
export async function deleteSupplier(id: string): Promise<Result> {
  const g = await guardStaff();
  if (!g.staff) return { error: g.error };
  const supabase = await createClient();
  const [{ count: products }, { count: links }, { count: runs }] = await Promise.all([
    supabase.from("products").select("id", { count: "exact", head: true }).eq("connector_id", id),
    supabase.from("product_connectors").select("product_id", { count: "exact", head: true }).eq("connector_id", id),
    supabase.from("sync_runs").select("id", { count: "exact", head: true }).eq("connector_id", id),
  ]);
  if ((products ?? 0) + (links ?? 0) > 0) return { error: "Há produtos vinculados a este fornecedor. Desvincule-os antes de excluir." };
  if ((runs ?? 0) > 0) return { error: "Este fornecedor já tem sincronizações registradas; mude o status em vez de excluir." };
  const { error } = await supabase.from("connectors").delete().eq("id", id);
  if (error) return { error: error.message };
  refresh();
  return { ok: true };
}

/**
 * Item 2: "Sincronizar agora" — asks n8n to run the supplier's import right away.
 * Calls the webhook in N8N_SYNC_WEBHOOK_URL (Vercel env of the Admin project) with
 * { connector_id, supplier_name, mode: "full" }; when N8N_SYNC_WEBHOOK_SECRET is set it goes in `x-api-key`.
 * The products then arrive through /api/ingest/product and the run shows up in "Sincronizações".
 */
export async function syncSupplierNow(id: string): Promise<Result> {
  const g = await guardStaff();
  if (!g.staff) return { error: g.error };
  const url = process.env.N8N_SYNC_WEBHOOK_URL?.trim();
  if (!url) {
    return { error: "Webhook do n8n não configurado: cadastre N8N_SYNC_WEBHOOK_URL nas variáveis do projeto Admin na Vercel (URL do Webhook do fluxo de importação)." };
  }
  const supabase = await createClient();
  const { data: supplier } = await supabase.from("connectors").select("id, supplier_name").eq("id", id).maybeSingle();
  if (!supplier) return { error: "Fornecedor não encontrado." };
  try {
    const secret = process.env.N8N_SYNC_WEBHOOK_SECRET?.trim();
    const res = await fetch(url, {
      method: "POST",
      headers: { "content-type": "application/json", ...(secret ? { "x-api-key": secret } : {}) },
      body: JSON.stringify({ connector_id: supplier.id, supplier_name: supplier.supplier_name, mode: "full", requested_at: new Date().toISOString() }),
      signal: AbortSignal.timeout(15000),
    });
    if (!res.ok) return { error: `O n8n respondeu ${res.status}. Verifique se o fluxo está ativo.` };
  } catch (e) {
    return { error: `Não foi possível chamar o n8n: ${e instanceof Error ? e.message : "erro de rede"}.` };
  }
  try {
    await supabase.rpc("log_system_event", {
      p_level: "info",
      p_type: "sync_requested",
      p_message: `Sincronização solicitada no Admin: ${supplier.supplier_name}`,
      p_reference_type: "connector",
      p_reference_id: supplier.id,
      p_metadata: { by: g.staff.id },
    });
  } catch {
    // informational only
  }
  refresh();
  return { ok: true };
}
