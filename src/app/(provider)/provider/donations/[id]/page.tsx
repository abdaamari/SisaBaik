import { requireRole } from "@/lib/auth/require-role";
import ProviderDonationDetailClient from "./client";

export const dynamic = "force-dynamic";

export default async function ProviderDonationDetailPage() {
  await requireRole("provider");
  return <ProviderDonationDetailClient />;
}
