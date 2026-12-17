import { createServiceRoleClient } from "@/lib/supabase/server";
import { failRead, siteCached } from "@/lib/data-cache";
import { normalizeWhatsAppSettings, type WhatsAppSettings } from "@/lib/whatsapp";

/** Server-only reader for app_settings (staff-only table, read via service role). */
const readSetting = siteCached(async (key: string): Promise<unknown> => {
  const supabase = createServiceRoleClient();
  const { data, error } = await supabase.from("app_settings").select("value").eq("key", key).maybeSingle();
  if (error) failRead(error.message);
  return data?.value ?? null;
}, "app-setting");

export async function getSetting<T = unknown>(key: string): Promise<T | null> {
  if (!process.env.NEXT_PUBLIC_SUPABASE_URL || !process.env.SUPABASE_SERVICE_ROLE_KEY) return null;
  try {
    return ((await readSetting(key)) as T) ?? null;
  } catch {
    return null;
  }
}

export async function getWhatsAppSettings(): Promise<WhatsAppSettings | null> {
  const value = await getSetting("whatsapp");
  return value ? normalizeWhatsAppSettings(value) : null;
}
