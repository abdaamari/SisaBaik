import { ChatInbox } from "@/components/chat/chat-inbox";
import { requireRole } from "@/lib/auth/require-role";

export const dynamic = "force-dynamic";

export default async function PartnerMessagesPage() {
  await requireRole("partner");
  return <ChatInbox role="partner" />;
}
