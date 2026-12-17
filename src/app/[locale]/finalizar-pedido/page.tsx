import { redirect } from "next/navigation";
import { getTranslations } from "next-intl/server";
import { getCurrentCustomer } from "@/lib/auth";
import { createClient } from "@/lib/supabase/server";
import { CheckoutPanel } from "@/components/checkout-panel";

export default async function CheckoutPage() {
  const customer = await getCurrentCustomer();
  if (!customer) redirect("/login");

  const supabase = await createClient();
  const { data: addresses } = await supabase
    .from("addresses")
    .select("id, country, state, city, line1, line2, phone, postal_code")
    .eq("customer_id", customer.id)
    .order("created_at", { ascending: false });
  // wholesale application data (delivery address + signup country) as defaults
  const { data: profile } = await supabase
    .from("customers")
    .select("name, company_name, delivery_address, country, phone")
    .eq("id", customer.id)
    .maybeSingle();

  const t = await getTranslations("checkout");

  return (
    <div className="max-w-6xl mx-auto px-4 py-12 lg:py-16 space-y-6">
      <div className="border-b border-border pb-4">
        <span className="text-[10px] uppercase tracking-[0.25em] text-accent font-semibold">
          {t("eyebrow")}
        </span>
        <h1 className="font-serif text-3xl sm:text-4xl font-normal text-foreground">
          {t("pageTitle")}
        </h1>
      </div>

      <CheckoutPanel
        addresses={addresses ?? []}
        defaults={{
          recipientName: profile?.name ?? profile?.company_name ?? "",
          deliveryAddress: profile?.delivery_address ?? "",
          country: profile?.country ?? "",
          phone: profile?.phone ?? "",
        }}
      />
    </div>
  );
}
