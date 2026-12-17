import { after } from "next/server";
import { createServiceRoleClient } from "@/lib/supabase/server";
import { findTemplate, loadTemplateIndex, renderTemplateRow } from "@/lib/notification-templates";
import { EMAIL_DRAFTS } from "@/lib/notification-events";

/**
 * Transactional e-mail. Rows queue in email_outbox (status queued) and are
 * sent through Resend's REST API when RESEND_API_KEY and EMAIL_FROM are set.
 * Nothing is lost when the provider is not configured: rows stay queued and
 * go out on the next flush (hourly cron or the next admin action).
 */

type Locale = "en" | "es" | "pt";
type Payload = Record<string, unknown>;

const SIGN: Record<Locale, string> = {
  en: "The Dressing Project — Wholesale Team",
  es: "The Dressing Project — Wholesale Team",
  pt: "The Dressing Project — Wholesale Team",
};

const OPEN: Record<Locale, string> = { en: "Open", es: "Abrir", pt: "Abrir" };

/** "Pay here: https://…" → { label: "Pay here", url } — a line that ends in a link becomes a button. */
export function buttonLine(line: string): { label: string; url: string } | null {
  const m = line.trim().match(/^(.{0,90}?)\s*[:：]?\s*(https?:\/\/\S+)$/);
  if (!m) return null;
  return { label: m[1].replace(/[:：\s]+$/, "").trim(), url: m[2] };
}

function linkify(html: string) {
  return html.replace(/(https?:\/\/[^\s<]+)/g, '<a href="$1" style="color:#111;text-decoration:underline;word-break:break-all">$1</a>');
}

function loc(l: string | null | undefined): Locale {
  return l === "es" || l === "pt" ? l : "en";
}

function escapeHtml(s: string) {
  return s.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

interface Rendered {
  subject: string;
  lines: string[];
  /** the customer's original message, shown as a quoted block under the reply */
  quote?: { label: string; text: string };
}

/**
 * Logo shown at the top of every e-mail (public image, rendered at a fixed width): env EMAIL_LOGO_URL,
 * else the TDP logo served by the site itself (/brand/logo-vertical.png).
 */
const LEGACY_LOGO_URL = "https://fkyrjdunrfkfpydufxuq.supabase.co/storage/v1/object/public/aleatrorio/marca-vertical_6.png";
export function emailLogoUrl(): string {
  if (process.env.EMAIL_LOGO_URL) return process.env.EMAIL_LOGO_URL;
  const origin = (process.env.NEXT_PUBLIC_SITE_URL ?? "").replace(/\/$/, "");
  return origin ? `${origin}/brand/logo-vertical.png` : LEGACY_LOGO_URL;
}
export const EMAIL_LOGO_URL = LEGACY_LOGO_URL;

function render(template: string, locale: Locale, payload: Payload): Rendered | null {
  const name = (payload.buyer_name as string) || "";
  const note = (payload.note as string) || "";
  const order = (payload.order_number as string) || "";
  const hi = { en: `Hello${name ? ` ${name}` : ""},`, es: `Hola${name ? ` ${name}` : ""},`, pt: `Olá${name ? ` ${name}` : ""},` }[locale];

  switch (template) {
    case "wholesale_account_approved":
      return {
        subject: { en: "Your wholesale account is approved", es: "Tu cuenta mayorista fue aprobada", pt: "Sua conta de atacado foi aprovada" }[locale],
        lines: [
          hi,
          {
            en: "Your wholesale account at The Dressing Project has been approved. You can now sign in to see wholesale prices and place your order requests.",
            es: "Tu cuenta mayorista en The Dressing Project fue aprobada. Ya puedes iniciar sesión para ver los precios mayoristas y enviar tus solicitudes de pedido.",
            pt: "Sua conta de atacado na The Dressing Project foi aprovada. Agora você já pode entrar para ver os preços de atacado e enviar seus pedidos.",
          }[locale],
        ],
      };
    case "wholesale_more_info":
      return {
        subject: { en: "More information needed for your wholesale application", es: "Necesitamos más información para tu solicitud mayorista", pt: "Precisamos de mais informações para o seu cadastro de atacado" }[locale],
        lines: [
          hi,
          {
            en: "To continue reviewing your wholesale application we need a bit more information:",
            es: "Para seguir revisando tu solicitud mayorista necesitamos un poco más de información:",
            pt: "Para continuar a análise do seu cadastro de atacado precisamos de mais algumas informações:",
          }[locale],
          note,
          {
            en: "Just reply to this e-mail with the details.",
            es: "Solo responde a este e-mail con los datos.",
            pt: "Basta responder a este e-mail com os dados.",
          }[locale],
        ],
      };
    case "payment_window_expired":
      return {
        subject: { en: `Payment window expired${order ? ` — ${order}` : ""}`, es: `Plazo de pago vencido${order ? ` — ${order}` : ""}`, pt: `Prazo de pagamento expirado${order ? ` — ${order}` : ""}` }[locale],
        lines: [
          hi,
          {
            en: `The payment window for your order ${order} has expired and the pieces are no longer held. Reply to this e-mail and we will check availability again.`,
            es: `El plazo de pago de tu pedido ${order} venció y las piezas ya no están reservadas. Responde a este e-mail y volveremos a verificar la disponibilidad.`,
            pt: `O prazo de pagamento do seu pedido ${order} expirou e as peças não estão mais reservadas. Responda a este e-mail e verificaremos a disponibilidade novamente.`,
          }[locale],
        ],
      };
    // --- Order Request / contact -----------------
    case "order_request_received": {
      const currency = (payload.currency as string) || "";
      const link = (payload.account_url as string) || "";
      return {
        subject: {
          en: `Order Request received${order ? ` — ${order}` : ""}`,
          es: `Solicitud de pedido recibida${order ? ` — ${order}` : ""}`,
          pt: `Order Request recebido${order ? ` — ${order}` : ""}`,
        }[locale],
        lines: [
          hi,
          {
            en: `We received your Order Request ${order}${currency ? ` (currency: ${currency})` : ""}. We are now confirming the availability of each item. No payment is required at this stage.`,
            es: `Recibimos tu solicitud de pedido ${order}${currency ? ` (moneda: ${currency})` : ""}. Ahora estamos confirmando la disponibilidad de cada artículo. No se requiere pago en esta etapa.`,
            pt: `Recebemos o seu pedido ${order}${currency ? ` (moeda: ${currency})` : ""}. Estamos confirmando a disponibilidade de cada item. Nenhum pagamento é necessário nesta etapa.`,
          }[locale],
          {
            en: "Freight and import duties are informed after stock confirmation, before you pay. You will be notified as soon as your confirmed order is ready for review.",
            es: "El flete y los aranceles se informan después de confirmar el stock, antes de que pagues. Te avisaremos en cuanto tu pedido confirmado esté listo para revisión.",
            pt: "Frete e impostos de importação são informados após a confirmação de estoque, antes do pagamento. Avisaremos assim que o seu pedido confirmado estiver pronto para revisão.",
          }[locale],
          link ? { en: `Follow your order in My account: ${link}`, es: `Sigue tu pedido en Mi cuenta: ${link}`, pt: `Acompanhe o pedido em Minha conta: ${link}` }[locale] : "",
        ],
      };
    }
    case "contact_received":
      return {
        subject: { en: "We received your message", es: "Recibimos tu mensaje", pt: "Recebemos sua mensagem" }[locale],
        lines: [
          hi,
          {
            en: "Thank you for contacting The Dressing Project. We received your message and our team will reply as soon as possible.",
            es: "Gracias por contactar a The Dressing Project. Recibimos tu mensaje y nuestro equipo responderá lo antes posible.",
            pt: "Obrigado por entrar em contato com a The Dressing Project. Recebemos sua mensagem e nossa equipe responderá o quanto antes.",
          }[locale],
        ],
        quote: payload.message
          ? { label: { en: "Your message", es: "Tu mensaje", pt: "Sua mensagem" }[locale], text: String(payload.message).slice(0, 600) }
          : undefined,
      };
    case "contact_reply":
      return {
        subject: {
          en: `Re: ${(payload.subject as string) || "your message"}${order ? ` — ${order}` : ""}`,
          es: `Re: ${(payload.subject as string) || "tu mensaje"}${order ? ` — ${order}` : ""}`,
          pt: `Re: ${(payload.subject as string) || "sua mensagem"}${order ? ` — ${order}` : ""}`,
        }[locale],
        lines: [hi, String(payload.reply ?? "")],
        quote: payload.original
          ? { label: { en: "Your message", es: "Tu mensaje", pt: "Sua mensagem" }[locale], text: String(payload.original).slice(0, 800) }
          : undefined,
      };
    case "internal_new_contact":
      return {
        subject: `[TDP] Novo contato: ${(payload.subject as string) || ""} — ${(payload.sender as string) || ""}`,
        lines: [
          `Novo contato recebido de ${(payload.sender as string) || "?"} <${(payload.email as string) || "?"}>.`,
          `Assunto: ${(payload.subject as string) || ""}${order ? ` · Pedido: ${order}` : ""}`,
          String(payload.message ?? "").slice(0, 1500),
          payload.admin_url ? `Abrir no Admin: ${payload.admin_url}` : "",
        ],
      };
    case "internal_new_order":
      return {
        subject: `[TDP] Novo Order Request ${order}${payload.buyer ? ` — ${payload.buyer}` : ""}`,
        lines: [
          `Novo Order Request ${order} de ${(payload.buyer as string) || "?"}${payload.currency ? ` (${payload.currency})` : ""}.`,
          payload.total ? `Total de produtos: ${payload.total}` : "",
          payload.above_stock ? "ATENÇÃO: há itens acima do estoque disponível (veja o Action Center)." : "",
          payload.admin_url ? `Abrir no Admin: ${payload.admin_url}` : "",
        ],
      };
    case "notify_back_in_stock": {
      const title = (payload.product_title as string) || "";
      const variant = [payload.color as string, payload.size as string].filter(Boolean).join(" / ");
      const base = (process.env.NEXT_PUBLIC_SITE_URL ?? "").replace(/\/$/, "");
      const link = payload.product_slug && base ? `${base}/${locale}/produtos/${payload.product_slug as string}` : "";
      return {
        subject: { en: `Back in stock — ${title}`, es: `De nuevo disponible — ${title}`, pt: `De volta ao estoque — ${title}` }[locale],
        lines: [
          hi,
          {
            en: `${title}${variant ? ` (${variant})` : ""} is available again. Availability moves quickly and is confirmed before payment.`,
            es: `${title}${variant ? ` (${variant})` : ""} vuelve a estar disponible. La disponibilidad cambia rápido y se confirma antes del pago.`,
            pt: `${title}${variant ? ` (${variant})` : ""} está disponível novamente. A disponibilidade muda rápido e é confirmada antes do pagamento.`,
          }[locale],
          link,
        ],
      };
    }
    default:
      return null;
  }
}

const FOOTER_NOTE: Record<Locale, string> = {
  en: "You are receiving this e-mail because you contacted The Dressing Project.",
  es: "Recibes este correo porque te pusiste en contacto con The Dressing Project.",
  pt: "Você recebeu este e-mail porque entrou em contato com a The Dressing Project.",
};

/**
 * E-mail layout (table based, inline styles, so it renders the same in Gmail, Outlook and Apple Mail):
 * logo on top, white card on a soft background, the message, the customer's original message as a
 * quote, and a signature footer.
 */
function toHtml(lines: string[], locale: Locale, quote?: { label: string; text: string }) {
  const [first, ...rest] = lines.filter(Boolean);
  const para = (l: string) => {
    const b = buttonLine(l);
    if (b) {
      const label = escapeHtml(b.label || OPEN[locale]);
      return (
        `<table role="presentation" cellpadding="0" cellspacing="0" align="center" style="margin:8px auto 22px"><tr>` +
        `<td align="center" style="background:#111;border-radius:2px">` +
        `<a href="${escapeHtml(b.url)}" style="display:inline-block;padding:14px 30px;font-size:12px;letter-spacing:.16em;text-transform:uppercase;color:#ffffff;text-decoration:none;font-weight:bold">${label}</a>` +
        `</td></tr></table>`
      );
    }
    return `<p style="margin:0 0 16px;font-size:15px;line-height:1.7;color:#1a1a1a">${linkify(escapeHtml(l)).replace(/\n/g, "<br>")}</p>`;
  };
  const body = [first ? `<p style="margin:0 0 18px;font-size:16px;line-height:1.6;color:#111;font-weight:bold">${escapeHtml(first)}</p>` : "", ...rest.map(para)].join("");
  const quoted = quote
    ? `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="margin:26px 0 0"><tr><td style="border-left:3px solid #111;background:#f6f6f4;padding:14px 18px">` +
      `<p style="margin:0 0 6px;font-size:11px;letter-spacing:.14em;text-transform:uppercase;color:#777">${escapeHtml(quote.label)}</p>` +
      `<p style="margin:0;font-size:13px;line-height:1.65;color:#555">${escapeHtml(quote.text).replace(/\n/g, "<br>")}</p></td></tr></table>`
    : "";
  const origin = (process.env.NEXT_PUBLIC_SITE_URL ?? "").replace(/\/$/, "");
  const site = origin ? `<a href="${origin}" style="color:#777;text-decoration:underline">${origin.replace(/^https?:\/\//, "")}</a>` : "";
  return (
    `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="light"></head>` +
    `<body style="margin:0;padding:0;background:#f0efeb">` +
    `<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f0efeb"><tr><td align="center" style="padding:32px 12px">` +
    `<table role="presentation" width="600" cellpadding="0" cellspacing="0" style="width:100%;max-width:600px;background:#ffffff;border-radius:4px;font-family:Arial,Helvetica,sans-serif">` +
    `<tr><td align="center" style="padding:34px 32px 22px;border-bottom:1px solid #ecebe6">` +
    `<img src="${emailLogoUrl()}" width="130" alt="The Dressing Project" style="display:block;width:130px;max-width:60%;height:auto;border:0;outline:none;margin:0 auto"></td></tr>` +
    `<tr><td style="padding:32px 36px 12px">${body}${quoted}</td></tr>` +
    `<tr><td align="center" style="padding:6px 36px 34px"><table role="presentation" cellpadding="0" cellspacing="0" align="center" style="margin:0 auto"><tr><td align="center" style="border-top:1px solid #111;padding-top:12px;font-size:11px;letter-spacing:.18em;text-transform:uppercase;color:#111;font-weight:bold;text-align:center">${SIGN[locale]}</td></tr></table></td></tr>` +
    `</table>` +
    `<p style="margin:18px 0 0;max-width:560px;font-family:Arial,Helvetica,sans-serif;font-size:11px;line-height:1.6;color:#8a8a85;text-align:center">${quote ? `${escapeHtml(FOOTER_NOTE[locale])}<br>` : ""}${site}</p>` +
    `</td></tr></table></body></html>`
  );
}

export function emailConfigured() {
  return Boolean(process.env.RESEND_API_KEY && process.env.EMAIL_FROM);
}

export interface FlushResult {
  configured: boolean;
  sent: number;
  failed: number;
  held?: number;
  firstError?: string;
}

/** One e-mail through Resend. Returns an error message instead of throwing. Never pretends success. */
export async function sendEmailNow(input: { to: string; subject: string; lines: string[]; locale: string; quote?: { label: string; text: string }; cc?: string[] }): Promise<{ error?: string }> {
  if (!emailConfigured()) return { error: "Provedor de e-mail não configurado (RESEND_API_KEY e EMAIL_FROM)." };
  const l = loc(input.locale);
  const cc = (input.cc ?? []).filter((c) => c.toLowerCase() !== input.to.toLowerCase());
  try {
    const res = await fetch("https://api.resend.com/emails", {
      method: "POST",
      headers: { Authorization: `Bearer ${process.env.RESEND_API_KEY}`, "Content-Type": "application/json" },
      body: JSON.stringify({
        from: process.env.EMAIL_FROM,
        to: [input.to],
        cc: cc.length > 0 ? cc : undefined,
        // item 6: answers go to ricardo@ unless EMAIL_REPLY_TO says otherwise
        reply_to: process.env.EMAIL_REPLY_TO || "ricardo@thedressingproject.com",
        subject: input.subject,
        html: toHtml(input.lines, l, input.quote),
        text: [...input.lines.filter(Boolean), input.quote ? `${input.quote.label}:\n${input.quote.text}` : ""].filter(Boolean).join("\n\n"),
      }),
    });
    if (!res.ok) return { error: `Resend ${res.status}: ${(await res.text()).slice(0, 300)}` };
    return {};
  } catch (err) {
    return { error: err instanceof Error ? err.message : "send failed" };
  }
}

/**
 * Sends queued rows (oldest first). Failed rows are marked and retried on later flushes (up to 5 attempts).
 * Template lookup: approved database template (Admin → Notificações) → template in code → database draft
 * (only when approval is not required). A row whose only template is an unapproved draft stays queued.
 */
export async function flushEmailOutbox(limit = 25): Promise<FlushResult> {
  const result: FlushResult = { configured: emailConfigured(), sent: 0, failed: 0, held: 0 };
  if (!result.configured) return result;

  const supabase = createServiceRoleClient();
  const [{ data: rows }, templates] = await Promise.all([
    supabase
      .from("email_outbox")
      .select("id, to_email, template, locale, payload, status, error")
      .in("status", ["queued", "failed"])
      .order("created_at")
      .limit(limit * 4),
    loadTemplateIndex(supabase),
  ]);

  async function logOutcome(outboxId: string, row: { to_email: string; template: string; locale: string; payload: unknown }, status: "sent" | "failed" | "queued", error: string | null, rendered?: Rendered) {
    const patch = {
      status,
      error,
      provider: "resend",
      subject: rendered?.subject ?? null,
      body: rendered ? [...rendered.lines.filter(Boolean), rendered.quote ? `${rendered.quote.label}:\n${rendered.quote.text}` : ""].filter(Boolean).join("\n\n") : null,
      sent_at: status === "sent" ? new Date().toISOString() : null,
    };
    const { data } = await supabase.from("notification_log").update(patch).eq("email_outbox_id", outboxId).select("id");
    if (!data || data.length === 0) {
      // queued by code that predates the notifications engine: record it now
      const p = (row.payload ?? {}) as Payload;
      await supabase.from("notification_log").insert({
        event: row.template,
        channel: "email",
        locale: loc(row.locale),
        to_address: row.to_email,
        order_id: typeof p.order_id === "string" ? p.order_id : null,
        payload: p,
        email_outbox_id: outboxId,
        ...patch,
      });
    }
  }

  for (const row of rows ?? []) {
    if (result.sent + result.failed >= limit) break;
    const attempts = Number((row.payload as Payload)?._attempts ?? 0);
    if (row.status === "failed" && attempts >= 5) continue;
    const l = loc(row.locale);
    const payload = (row.payload ?? {}) as Payload;

    let rendered: Rendered | null = null;
    const approved = findTemplate(templates, row.template, "email", l, true);
    if (approved) {
      const r = renderTemplateRow(approved, payload, l);
      rendered = { subject: r.subject, lines: r.lines };
    } else {
      rendered = render(row.template, l, payload);
      if (!rendered) {
        const draft = findTemplate(templates, row.template, "email", l, false);
        if (draft && !templates.requireApproval) {
          const r = renderTemplateRow(draft, payload, l);
          rendered = { subject: r.subject, lines: r.lines };
        } else if (draft) {
          // only an unapproved draft exists: hold (stays queued) until the TDP approves it
          result.held = (result.held ?? 0) + 1;
          await logOutcome(row.id, row, "queued", "Aguardando aprovação do template (Admin → Notificações)");
          continue;
        } else if (EMAIL_DRAFTS[row.template]?.[l]) {
          // event with no text in the Admin yet (e.g. a new e-mail): the text in code goes out
          const r = renderTemplateRow(EMAIL_DRAFTS[row.template][l], payload, l);
          rendered = { subject: r.subject, lines: r.lines };
        }
      }
    }
    if (!rendered) {
      await supabase.from("email_outbox").update({ status: "failed", error: `Unknown template ${row.template}`, payload: { ...payload, _attempts: 5 } }).eq("id", row.id);
      await logOutcome(row.id, row, "failed", `Template inexistente: ${row.template}`);
      result.failed++;
      continue;
    }

    const sent = await sendEmailNow({ to: row.to_email, subject: rendered.subject, lines: rendered.lines, locale: l, quote: rendered.quote, cc: row.template === "contact_reply" ? contactReplyCc() : undefined });
    if (!sent.error) {
      await supabase.from("email_outbox").update({ status: "sent", sent_at: new Date().toISOString(), error: null }).eq("id", row.id);
      await logOutcome(row.id, row, "sent", null, rendered);
      result.sent++;
    } else {
      await supabase.from("email_outbox").update({ status: "failed", error: sent.error, payload: { ...payload, _attempts: attempts + 1 } }).eq("id", row.id);
      await logOutcome(row.id, row, "failed", sent.error, rendered);
      result.failed++;
      result.firstError ??= sent.error;
    }
  }
  return result;
}

/**
 * Team members copied (CC) on every reply sent to a contact message, so they get the same e-mail and
 * can continue the conversation. Env CONTACT_REPLY_CC (comma/semicolon separated) overrides the default.
 */
export function contactReplyCc(): string[] {
  const raw = process.env.CONTACT_REPLY_CC ?? "ricardo@thedressingproject.com,marcela@thedressingproject.com";
  return raw
    .split(/[,;\s]+/)
    .map((e) => e.trim().toLowerCase())
    .filter((e) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e));
}

/** Team addresses that receive internal notices (env TEAM_NOTIFY_EMAILS, comma/semicolon separated). */
export function teamNotifyEmails(): string[] {
  return (process.env.TEAM_NOTIFY_EMAILS ?? "")
    .split(/[,;\s]+/)
    .map((e) => e.trim())
    .filter((e) => /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(e));
}

/** Public site origin used for links inside e-mails. */
export function siteOrigin(): string {
  return (process.env.NEXT_PUBLIC_SITE_URL ?? "").replace(/\/$/, "");
}

/** Queues one internal notice per team address (pt-BR). Never throws. */
export async function queueTeamNotice(template: "internal_new_order" | "internal_new_contact", payload: Payload): Promise<void> {
  try {
    const to = teamNotifyEmails();
    if (to.length === 0) return;
    const supabase = createServiceRoleClient();
    await supabase.from("email_outbox").insert(to.map((email) => ({ to_email: email, template, locale: "pt", payload })));
  } catch {
    /* a notice must never break the user's action */
  }
}

/** Queues a buyer-facing e-mail. Never throws; returns false when it could not be queued. */
export async function queueEmail(toEmail: string, template: string, locale: string | null | undefined, payload: Payload): Promise<boolean> {
  try {
    const supabase = createServiceRoleClient();
    const { error } = await supabase.from("email_outbox").insert({ to_email: toEmail, template, locale: loc(locale), payload });
    return !error;
  } catch {
    return false;
  }
}

/**
 * Item 6: e-mails go out when the event happens, not on the hourly round.
 * Call after an action that queued (or made the database queue) an e-mail; the
 * flush runs after the response is sent, so the user never waits for it.
 */
export function flushEmailSoon(limit = 10): void {
  try {
    after(async () => {
      try {
        await flushEmailOutbox(limit);
      } catch (err) {
        console.error("[email] flush after action failed:", err);
      }
    });
  } catch {
    // outside a request (cron/scripts): the hourly flush sends it
  }
}
