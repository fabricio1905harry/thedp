"use server";

import { revalidatePath } from "next/cache";
import { createClient } from "@/lib/supabase/server";

export interface AddressInput {
  country: string;
  state: string;
  city: string;
  line1: string;
  line2: string;
  postalCode: string;
  phone: string;
}

async function requireCustomerId() {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) throw new Error("Not signed in");
  return { supabase, customerId: user.id };
}

/** INT-09: address collection for international shipping. */
export async function addAddress(input: AddressInput) {
  const { supabase, customerId } = await requireCustomerId();
  // item 14: every field the DHL label needs is required (the complement is optional)
  for (const v of [input.country, input.state, input.city, input.line1, input.postalCode, input.phone]) {
    if (!String(v ?? "").trim()) throw new Error("Please complete all required address fields.");
  }
  const { error } = await supabase.from("addresses").insert({
    customer_id: customerId,
    country: input.country,
    state: input.state || null,
    city: input.city || null,
    line1: input.line1,
    line2: input.line2 || null,
    postal_code: input.postalCode || null,
    phone: input.phone || null,
  });
  if (error) throw new Error(error.message);
  revalidatePath("/minha-conta/enderecos");
}

export async function deleteAddress(addressId: string) {
  const { supabase, customerId } = await requireCustomerId();
  const { error } = await supabase.from("addresses").delete().eq("id", addressId).eq("customer_id", customerId);
  if (error) throw new Error(error.message);
  revalidatePath("/minha-conta/enderecos");
}
