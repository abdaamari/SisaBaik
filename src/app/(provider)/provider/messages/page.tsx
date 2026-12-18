import { ChatInbox } from "@/components/chat/chat-inbox";
import { requireRole } from "@/lib/auth/require-role";

export const dynamic = "force-dynamic";

export default async function ProviderMessagesPage() {
  await requireRole("provider");
  return <ChatInbox role="provider" />;
}
