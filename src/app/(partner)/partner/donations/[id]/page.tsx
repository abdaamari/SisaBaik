import { requireRole } from "@/lib/auth/require-role";
import PartnerDonationDetailClient from "./client";

export const dynamic = "force-dynamic";

export default async function PartnerDonationDetailPage() {
  await requireRole("partner");
  return <PartnerDonationDetailClient />;
}
