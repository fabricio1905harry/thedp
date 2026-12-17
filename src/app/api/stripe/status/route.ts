import { NextResponse } from "next/server";
import { isApiBlocked } from "@/lib/app-target";
import { stripeMode } from "@/lib/stripe";
import { isInternalRequest } from "@/lib/internal-token";

export const dynamic = "force-dynamic";

/**
 * Lets the Admin check how Stripe is configured on the SITE deployment (the one that
 * receives the webhook). Only booleans and the mode — never a key or secret.
 * Item 21: closed to visitors — only the Admin (internal token) gets an answer.
 */
export async function GET(request: Request) {
  if (isApiBlocked("/api/stripe/status")) return new NextResponse("Not found", { status: 404 });
  if (!isInternalRequest(request, "stripe-status")) return new NextResponse("Not found", { status: 404 });
  return NextResponse.json(
    {
      mode: stripeMode(),
      secretKey: Boolean(process.env.STRIPE_SECRET_KEY),
      webhookSecret: Boolean(process.env.STRIPE_WEBHOOK_SECRET),
      siteUrl: Boolean(process.env.NEXT_PUBLIC_SITE_URL),
    },
    { headers: { "cache-control": "no-store" } }
  );
}
