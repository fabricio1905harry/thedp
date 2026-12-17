"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { saveCategoryMargin, saveMarginGoal } from "@/app/admin/precificacao/actions";

const str = (v: number | null | undefined) => (v === null || v === undefined ? "" : String(v));

/**
 * Margin per category (empty = follows the global margin) and — item 57 — the margin GOAL used by the
 * "Margem abaixo da meta" alert (global and per category).
 */
export function CategoryMargins({
  categories,
  globalMargin,
  globalGoal,
  values,
  goals,
}: {
  categories: string[];
  globalMargin: number;
  globalGoal: number | null;
  values: Record<string, number | null>;
  goals: Record<string, number | null>;
}) {
  const router = useRouter();
  const [draft, setDraft] = useState<Record<string, string>>(Object.fromEntries(categories.map((c) => [c, str(values[c])])));
  const [goalDraft, setGoalDraft] = useState<Record<string, string>>(Object.fromEntries(categories.map((c) => [c, str(goals[c])])));
  const [globalGoalDraft, setGlobalGoalDraft] = useState(str(globalGoal));
  const [msg, setMsg] = useState<string | null>(null);
  const [pending, start] = useTransition();
  const effectiveGlobalGoal = globalGoal ?? globalMargin;

  function save(category: string) {
    setMsg(null);
    start(async () => {
      const raw = draft[category]?.trim() ?? "";
      const rawGoal = goalDraft[category]?.trim() ?? "";
      const res = await saveCategoryMargin(category, raw === "" ? null : Number(raw));
      const resGoal = res.error ? res : await saveMarginGoal(category, rawGoal === "" ? null : Number(rawGoal));
      setMsg(res.error ?? resGoal.error ?? `“${category}” salva: produtos recalculados e alerta de margem reavaliado.`);
      router.refresh();
    });
  }

  function saveGlobalGoal() {
    setMsg(null);
    start(async () => {
      const raw = globalGoalDraft.trim();
      const res = await saveMarginGoal(null, raw === "" ? null : Number(raw));
      setMsg(res.error ?? "Meta de margem global salva — alerta reavaliado em todos os produtos.");
      router.refresh();
    });
  }

  return (
    <section className="space-y-3">
      <div>
        <h2 className="font-serif text-xl">Meta de margem e margem por categoria</h2>
        <p className="text-sm text-muted max-w-3xl">
          <strong>Meta de margem</strong>: abaixo dela o produto entra no Action Center como “Margem abaixo da meta” (margem real calculada em USD e
          em EUR). Não muda preço. Vazio = a meta é a própria margem desejada. <strong>Margem</strong> da categoria: usada no cálculo do preço de
          todos os produtos dela (a margem do próprio produto prevalece). Vazio = margem global ({globalMargin}%).
        </p>
      </div>
      <div className="flex flex-wrap items-center gap-3 text-sm border border-foreground px-3 py-2 max-w-xl">
        <span className="flex-1 min-w-0 font-medium">Meta de margem global</span>
        <input
          type="number"
          step="0.01"
          min="0"
          max="94"
          placeholder={String(globalMargin)}
          aria-label="Meta de margem global %"
          className="border border-border px-2 py-1 w-24 text-sm"
          value={globalGoalDraft}
          onChange={(e) => setGlobalGoalDraft(e.target.value)}
        />
        <span className="text-xs text-muted">%</span>
        <button type="button" disabled={pending} onClick={saveGlobalGoal} className="border border-border px-3 py-1 text-xs">
          Salvar
        </button>
        <span className="basis-full text-xs text-muted">Meta em uso: {effectiveGlobalGoal}%{globalGoal === null ? " (= margem desejada)" : ""}</span>
      </div>
      {categories.length > 0 && (
        <div className="border border-border divide-y divide-border max-w-2xl">
          <div className="flex items-center gap-3 px-3 py-1.5 text-[10px] uppercase tracking-wider text-muted">
            <span className="flex-1">Categoria</span>
            <span className="w-28">Margem %</span>
            <span className="w-28">Meta %</span>
            <span className="w-16" />
          </div>
          {categories.map((c) => (
            <div key={c} className="flex items-center gap-3 px-3 py-2 text-sm">
              <span className="flex-1 min-w-0 truncate">{c}</span>
              <input
                type="number"
                step="0.01"
                min="0"
                max="94"
                placeholder={String(globalMargin)}
                aria-label={`Margem % de ${c}`}
                className="border border-border px-2 py-1 w-28 text-sm"
                value={draft[c] ?? ""}
                onChange={(e) => setDraft((d) => ({ ...d, [c]: e.target.value }))}
              />
              <input
                type="number"
                step="0.01"
                min="0"
                max="94"
                placeholder={String(effectiveGlobalGoal)}
                aria-label={`Meta de margem % de ${c}`}
                className="border border-border px-2 py-1 w-28 text-sm"
                value={goalDraft[c] ?? ""}
                onChange={(e) => setGoalDraft((d) => ({ ...d, [c]: e.target.value }))}
              />
              <button type="button" disabled={pending} onClick={() => save(c)} className="border border-border px-3 py-1 text-xs w-16">
                Salvar
              </button>
            </div>
          ))}
        </div>
      )}
      {msg && <p className="text-xs">{msg}</p>}
    </section>
  );
}
