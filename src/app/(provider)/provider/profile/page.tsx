import { ProfilePage } from "@/components/profile/profile-page";
import { requireRole } from "@/lib/auth/require-role";

export const dynamic = "force-dynamic";

export default async function ProviderProfilePage() {
  await requireRole("provider");
  return <ProfilePage />;
}
