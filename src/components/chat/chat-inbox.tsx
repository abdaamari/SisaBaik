"use client";

import { Suspense, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useSearchParams, useRouter } from "next/navigation";
import { ArrowLeft, ImagePlus, Loader2, MessageCircle, Send, Smile, X } from "lucide-react";
import { ChatAvatar, profileName, type ChatProfile } from "@/components/chat/chat-avatar";
import { useChatTyping } from "@/hooks/use-chat-typing";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { EmptyState } from "@/components/ui/empty-state";
import { Input } from "@/components/ui/input";
import { PageHeader } from "@/components/ui/page-header";
import { PageLoader } from "@/components/ui/page-loader";
import { createClient } from "@/lib/supabase/client";
import { getChatThreadId, useNotifications } from "@/hooks/use-notifications";
import { cn } from "@/lib/utils";

export type ChatRole = "provider" | "partner" | "admin";
type ThreadKind = "donation" | "provider_admin" | "partner_admin";

interface ChatThread {
  id: string;
  kind: ThreadKind;
  donation_id: string | null;
  provider_id: string | null;
  partner_id: string | null;
  requester_id: string | null;
  subject: string;
  last_message_at: string;
  created_at: string;
}

interface ChatMessage {
  id: string;
  thread_id: string;
  sender_id: string;
  body: string;
  image_url?: string | null;
  created_at: string;
}

interface ThreadPreview {
  thread_id: string;
  sender_id: string;
  body: string;
  image_url: string | null;
  created_at: string;
}

const IMAGE_BUCKET = process.env.NEXT_PUBLIC_SUPABASE_STORAGE_BUCKET_IMAGES ?? "donation-images";
const MAX_CHAT_IMAGE_BYTES = 5 * 1024 * 1024;

export function ChatInbox({ role }: { role: ChatRole }) {
  return (
    <Suspense fallback={<PageLoader variant="list" label="Memuat pesan" />}>
      <ChatInboxContent role={role} />
    </Suspense>
  );
}

function ChatInboxContent({ role }: { role: ChatRole }) {
  const router = useRouter();
  const searchParams = useSearchParams();
  const requestedThreadId = searchParams.get("thread");
  const requestedDonationId = searchParams.get("donation");
  const supabase = useMemo(() => createClient(), []);
  const [threads, setThreads] = useState<ChatThread[]>([]);
  const [profiles, setProfiles] = useState<Record<string, ChatProfile>>({});
  const [previews, setPreviews] = useState<Record<string, ThreadPreview>>({});
  const [activeThreadId, setActiveThreadId] = useState<string | null>(null);
  const [userId, setUserId] = useState<string | null>(null);
  const [isLoading, setIsLoading] = useState(true);
  const [loadError, setLoadError] = useState<string | null>(null);
  const { notifications, markAsRead } = useNotifications(userId);
  // Batas "pesan baru" per thread: waktu notifikasi chat paling lama yang belum dibaca.
  const [unreadSinceByThread, setUnreadSinceByThread] = useState<Record<string, string>>({});

  const loadInbox = useCallback(async () => {
    setIsLoading(true);
    setLoadError(null);
    try {
      const { data: { user }, error: authError } = await supabase.auth.getUser();
      if (authError || !user) {
        router.replace("/login");
        return;
      }
      setUserId(user.id);

      let supportThreadId: string | null = null;
      if (role !== "admin") {
        const { data, error } = await supabase.rpc("get_or_create_support_chat", {} as never);
        if (error) {
          // Jangan gagalkan seluruh inbox hanya karena thread bantuan belum bisa dibuat.
          // Biasanya ini terjadi kalau migrasi DB belum di-sync atau role tidak sesuai.
          console.warn("Thread bantuan belum bisa dimuat:", error.message);
        } else {
          supportThreadId = data;
        }
      }

      let donationThreads: ChatThread[] = [];
      if (role !== "admin") {
        const participantColumn = role === "provider" ? "provider_id" : "partner_id";
        const { data, error } = await supabase
          .from("chat_threads")
          .select("id, kind, donation_id, provider_id, partner_id, requester_id, subject, last_message_at, created_at")
          .eq("kind", "donation")
          .eq(participantColumn, user.id)
          .order("last_message_at", { ascending: false });
        if (error) throw error;
        donationThreads = (data ?? []) as ChatThread[];
      }

      const threadQuery = supabase
        .from("chat_threads")
        .select("id, kind, donation_id, provider_id, partner_id, requester_id, subject, last_message_at, created_at")
        .in("kind", role === "admin" ? ["provider_admin", "partner_admin"] : [role === "provider" ? "provider_admin" : "partner_admin"])
        .order("last_message_at", { ascending: false });

      const { data: supportThreads, error: supportError } = role === "admin"
        ? await threadQuery
        : await threadQuery.eq("id", supportThreadId ?? "00000000-0000-0000-0000-000000000000").limit(1);
      if (supportError) throw supportError;

      const allThreads = [
        ...((supportThreads ?? []) as ChatThread[]),
        ...donationThreads,
      ].sort((a, b) => new Date(b.last_message_at).getTime() - new Date(a.last_message_at).getTime());
      setThreads(allThreads);
      const { data: displayProfiles } = await supabase.rpc("get_chat_profiles_v2", {} as never);
      if (Array.isArray(displayProfiles)) {
        setProfiles(Object.fromEntries((displayProfiles as ChatProfile[]).map(p => [p.id, p])));
      }
      const { data: previewRows } = await supabase.rpc("get_chat_thread_previews", {} as never);
      if (Array.isArray(previewRows)) {
        setPreviews(Object.fromEntries((previewRows as ThreadPreview[]).map(p => [p.thread_id, p])));
      }

      const requested = requestedThreadId
        ? allThreads.find((thread) => thread.id === requestedThreadId)
        : requestedDonationId
          ? allThreads.find((thread) => thread.kind === "donation" && thread.donation_id === requestedDonationId)
          : undefined;
      const defaultSupport = supportThreadId
        ? allThreads.find((thread) => thread.id === supportThreadId)
        : undefined;
      setActiveThreadId(requested?.id ?? defaultSupport?.id ?? allThreads[0]?.id ?? null);
    } catch (error) {
      console.error("Chat inbox load error:", error);
      setLoadError("Pesan belum bisa dimuat. Pastikan migration chat sudah dijalankan, lalu coba lagi.");
    } finally {
      setIsLoading(false);
    }
  }, [requestedDonationId, requestedThreadId, role, router, supabase]);

  useEffect(() => {
    let active = true;
    const timer = window.setTimeout(() => {
      if (active) void loadInbox();
    }, 0);
    return () => {
      active = false;
      window.clearTimeout(timer);
    };
  }, [loadInbox]);

  const activeThread = threads.find((thread) => thread.id === activeThreadId) ?? null;

  // Catat batas pesan baru sebelum notifikasi ditandai terbaca,
  // supaya chat tetap menampilkan penanda "Pesan baru" di tempat yang tepat.
  useEffect(() => {
    if (!activeThreadId) return;
    // eslint-disable-next-line react-hooks/set-state-in-effect
    setUnreadSinceByThread((current) => {
      if (current[activeThreadId]) return current;
      const timestamps = notifications
        .filter((notification) => !notification.read && getChatThreadId(notification) === activeThreadId)
        .map((notification) => notification.created_at)
        .sort();
      if (timestamps.length === 0) return current;
      return { ...current, [activeThreadId]: timestamps[0] };
    });
  }, [activeThreadId, notifications]);

  // Notifikasi chat untuk thread yang sedang dibuka ditandai sudah dibaca,
  // sehingga badge di menu "Pesan" langsung hilang.
  useEffect(() => {
    if (!activeThreadId || !userId) return;
    const related = notifications.filter(
      (notification) => !notification.read && getChatThreadId(notification) === activeThreadId,
    );
    if (related.length === 0) return;
    for (const notification of related) {
      void markAsRead(notification.id);
    }
  }, [activeThreadId, markAsRead, notifications, userId]);

  if (isLoading) return <PageLoader variant="list" label="Memuat pesan" />;

  if (loadError) {
    return (
      <div className="space-y-6">
        <PageHeader title="Pesan" description="Percakapan privat di Sisabaik." />
        <EmptyState
          icon={<MessageCircle className="size-6" />}
          title="Pesan belum tersedia"
          description={loadError}
          action={<Button variant="outline" onClick={() => void loadInbox()}>Coba lagi</Button>}
        />
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <PageHeader
        title="Pesan"
        description={role === "admin" ? "Percakapan bantuan dari provider dan mitra." : "Percakapan privat dengan mitra donasi dan Admin."}
      />

      <section className="grid h-[calc(100dvh_-_16rem)] overflow-hidden rounded-2xl border border-border bg-card md:h-[calc(100dvh_-_9rem)] md:grid-cols-[minmax(15rem,20rem)_minmax(0,1fr)]" aria-label="Kotak masuk pesan">
        <aside className={cn("flex h-full min-h-0 flex-col overflow-hidden border-b border-border md:border-b-0 md:border-r", activeThreadId ? "hidden md:flex" : "flex")}>
          <div className="border-b border-border px-5 py-4">
            <h2 className="font-heading text-lg font-bold">Percakapan</h2>
            <p className="mt-1 text-xs text-muted-foreground">Hanya peserta percakapan yang dapat membaca pesan.</p>
          </div>
          {threads.length === 0 ? (
            <div className="flex-1 p-5 text-sm text-muted-foreground">Belum ada percakapan.</div>
          ) : (
            <ul className="min-h-0 flex-1 divide-y divide-border overflow-y-auto">
              {threads.map((thread) => (
                <li key={thread.id}>
                  <button
                    type="button"
                    onClick={() => setActiveThreadId(thread.id)}
                    aria-current={activeThreadId === thread.id ? "true" : undefined}
                    className={cn(
                      "w-full px-5 py-4 text-left transition-colors hover:bg-muted/70 focus-visible:outline-2 focus-visible:outline-inset focus-visible:outline-ring",
                      activeThreadId === thread.id && "bg-secondary/70",
                    )}
                  >
                    <span className="flex items-center gap-3">
                      <ChatAvatar profile={profiles[otherParticipant(thread, userId, profiles)]} label={thread.kind === "donation" ? thread.subject : "Admin SisaBaik"} />
                      <span className="min-w-0 flex-1">
                        <span className="block truncate text-sm font-semibold text-foreground">{thread.subject}</span>
                        <span className="mt-0.5 block truncate text-xs text-muted-foreground">
                          {formatThreadPreview(previews[thread.id], userId)}
                        </span>
                        <span className="mt-0.5 block text-[11px] text-muted-foreground/80">
                          {thread.kind === "donation" ? "Chat donasi" : "Chat bantuan Admin"}
                          <span aria-hidden="true"> · </span>
                          {formatChatTime(previews[thread.id]?.created_at ?? thread.last_message_at)}
                        </span>
                      </span>
                    </span>
                  </button>
                </li>
              ))}
            </ul>
          )}
        </aside>

        <div className={cn("h-full min-h-0 min-w-0 overflow-hidden", activeThreadId ? "block" : "hidden md:flex md:items-center md:justify-center")}>
          {activeThread && userId ? (
            <ChatConversation
              key={activeThread.id}
              thread={activeThread}
              role={role}
              userId={userId}
              profiles={profiles}
              unreadSince={unreadSinceByThread[activeThread.id] ?? null}
              onBack={() => setActiveThreadId(null)}
            />
          ) : (
            <div className="hidden p-8 text-center text-sm text-muted-foreground md:block">
              Pilih percakapan untuk mulai membaca pesan.
            </div>
          )}
        </div>
      </section>
    </div>
  );
}

function ChatConversation({
  thread,
  role,
  userId,
  unreadSince,
  onBack,
  profiles,
}: {
  thread: ChatThread;
  role: ChatRole;
  userId: string;
  unreadSince: string | null;
  onBack: () => void;
  profiles: Record<string, ChatProfile>;
}) {
  const supabase = useMemo(() => createClient(), []);
  const [messages, setMessages] = useState<ChatMessage[]>([]);
  const [draft, setDraft] = useState("");
  const [emojiOpen, setEmojiOpen] = useState(false);
  const [pendingPhoto, setPendingPhoto] = useState<{ file: File; previewUrl: string } | null>(null);
  const [lightboxImage, setLightboxImage] = useState<{ url: string; caption?: string } | null>(null);
  const inputRef = useRef<HTMLInputElement>(null);
  const fileInputRef = useRef<HTMLInputElement>(null);
  const { typing, update: updateTyping, stop: stopTyping } = useChatTyping(thread.id, userId);
  const counterpart = profiles[otherParticipant(thread, userId, profiles)];
  const [isLoading, setIsLoading] = useState(true);
  const [isSending, setIsSending] = useState(false);
  const [liveDividerId, setLiveDividerId] = useState<string | null>(null);
  const [localBoundary] = useState<string | null>(() => {
    try {
      return window.localStorage.getItem(`sisabaik:chat-terakhir-dibaca:${thread.id}`);
    } catch {
      return null;
    }
  });
  const hasLoadedRef = useRef(false);
  const bottomRef = useRef<HTMLDivElement>(null);
  const storageKey = `sisabaik:chat-terakhir-dibaca:${thread.id}`;

  const fetchMessages = useCallback(async () => {
    const { data, error } = await supabase
      .from("chat_messages")
      .select("id, thread_id, sender_id, body, image_url, created_at")
      .eq("thread_id", thread.id)
      .order("created_at", { ascending: true });
    if (error) throw error;
    setMessages((data ?? []) as ChatMessage[]);
  }, [supabase, thread.id]);

  useEffect(() => {
    let active = true;
    const channel = supabase
      .channel(`chat-messages:${thread.id}`)
      .on(
        "postgres_changes",
        { event: "INSERT", schema: "public", table: "chat_messages", filter: `thread_id=eq.${thread.id}` },
        (payload) => {
          const incoming = payload.new as ChatMessage;
          setMessages((current) => current.some((item) => item.id === incoming.id)
            ? current
            : [...current, incoming].sort((a, b) => new Date(a.created_at).getTime() - new Date(b.created_at).getTime()));
          // Pesan masuk dari lawan → tandai batas "Pesan baru".
          if (
            hasLoadedRef.current &&
            incoming.sender_id.toLowerCase() !== userId.toLowerCase()
          ) {
            setLiveDividerId((current) => current ?? incoming.id);
          }
        },
      )
      .subscribe();

    const timer = window.setTimeout(() => {
      void fetchMessages()
        .catch(() => toast.error("Pesan percakapan gagal dimuat."))
        .finally(() => {
          if (!active) return;
          hasLoadedRef.current = true;
          setIsLoading(false);
        });
    }, 0);

    return () => {
      active = false;
      window.clearTimeout(timer);
      void supabase.removeChannel(channel);
    };
  }, [fetchMessages, supabase, thread.id, userId]);

  useEffect(() => {
    bottomRef.current?.scrollIntoView({ behavior: "smooth", block: "end" });
  }, [messages]);

  // Batas "Pesan baru" versi lokal per perangkat: independent dari role
  // (provider/mitra/admin) sehingga penanda tetap muncul untuk semua akun.
  useEffect(() => {
    if (isLoading || messages.length === 0) return;
    const lastSeen = messages[messages.length - 1].created_at;
    try {
      window.localStorage.setItem(storageKey, lastSeen);
    } catch {
      // abaikan bila storage tidak tersedia
    }
  }, [isLoading, messages, storageKey]);

  useEffect(() => {
    const previewUrl = pendingPhoto?.previewUrl;
    return () => {
      if (previewUrl) URL.revokeObjectURL(previewUrl);
    };
  }, [pendingPhoto?.previewUrl]);

  const handlePhotoChange = (event: React.ChangeEvent<HTMLInputElement>) => {
    const file = event.target.files?.[0];
    event.target.value = "";
    if (!file) return;
    if (!file.type.startsWith("image/")) {
      toast.error("File harus berupa gambar (JPG, PNG, WebP).");
      return;
    }
    if (file.size > MAX_CHAT_IMAGE_BYTES) {
      toast.error("Ukuran foto maksimal 5 MB.");
      return;
    }
    setPendingPhoto({ file, previewUrl: URL.createObjectURL(file) });
    setEmojiOpen(false);
  };

  const sendMessage = async (event: React.FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const body = draft.trim();
    const photo = pendingPhoto;
    if ((!body && !photo) || isSending) return;
    setIsSending(true);
    stopTyping();
    setEmojiOpen(false);

    // Optimistic: tampilkan pesan sendiri langsung di kanan.
    const optimisticId = `optimistic-${Date.now()}`;
    const optimisticMessage: ChatMessage = {
      id: optimisticId,
      thread_id: thread.id,
      sender_id: userId,
      body: body || (photo ? "📷" : ""),
      image_url: photo?.previewUrl ?? null,
      created_at: new Date().toISOString(),
    };
    setMessages((current) =>
      [...current, optimisticMessage].sort(
        (a, b) => new Date(a.created_at).getTime() - new Date(b.created_at).getTime(),
      ),
    );

    let uploadedPath: string | null = null;
    try {
      if (photo) {
        const ext = photo.file.name.split(".").pop()?.toLowerCase().replace(/[^a-z0-9]/g, "") || "jpg";
        const path = `${userId}/chat/${Date.now()}-${Math.random().toString(36).slice(2)}.${ext}`;
        const { error: uploadError } = await supabase.storage
          .from(IMAGE_BUCKET)
          .upload(path, photo.file, { contentType: photo.file.type || "image/jpeg", upsert: false });
        if (uploadError) throw uploadError;
        uploadedPath = path;
        const { data: urlData } = supabase.storage.from(IMAGE_BUCKET).getPublicUrl(path);
        const { error } = await supabase.rpc("send_chat_photo_message", {
          p_thread_id: thread.id,
          p_image_url: urlData.publicUrl,
          p_body: body,
        } as never);
        if (error) throw error;
      } else {
        const { error } = await supabase.rpc("send_chat_message", {
          p_thread_id: thread.id,
          p_body: body,
        } as never);
        if (error) throw error;
      }
      setDraft("");
      setPendingPhoto(null);
      await fetchMessages();
    } catch (error) {
      if (uploadedPath) {
        await supabase.storage.from(IMAGE_BUCKET).remove([uploadedPath]).catch(() => {});
      }
      // Rollback optimistic message on error.
      setMessages((current) => current.filter((m) => m.id !== optimisticId));
      const message = error instanceof Error ? error.message : "Pesan gagal dikirim. Coba lagi.";
      toast.error(message);
    } finally {
      setIsSending(false);
    }
  };

  const senderLabel = (message: ChatMessage) => {
    if (message.sender_id.toLowerCase() === userId.toLowerCase()) return "Anda";
    if (profiles[message.sender_id]) return profileName(profiles[message.sender_id]);
    if (thread.kind === "donation") return role === "provider" ? "Mitra penyalur" : "Penyedia makanan";
    return role === "admin" ? "Pengguna" : "Admin Sisabaik";
  };

  // Id pesan tepat sebelum pesan baru dimulai (batas "Pesan baru").
  const dividerId = useMemo(() => {
    if (liveDividerId) return liveDividerId;
    // Utamakan batas dari notifikasi server (lintas perangkat), cadangan dari localStorage.
    const boundary = unreadSince ?? localBoundary;
    if (!boundary) return null;
    const boundaryTime = new Date(boundary).getTime();
    const firstNew = messages.find(
      (message) => new Date(message.created_at).getTime() >= boundaryTime,
    );
    return firstNew?.id ?? null;
  }, [liveDividerId, localBoundary, messages, unreadSince]);

  return (
    <div className="flex h-full min-h-0 min-w-0 flex-col">
      <header className="flex shrink-0 items-center gap-3 border-b border-border px-4 py-4 sm:px-6">
        <Button type="button" variant="ghost" size="icon-sm" className="md:hidden" onClick={onBack} aria-label="Kembali ke daftar percakapan">
          <ArrowLeft aria-hidden="true" />
        </Button>
        <ChatAvatar profile={counterpart} label={thread.kind === "donation" ? thread.subject : "Admin SisaBaik"} />
        <div className="min-w-0">
          <h2 className="truncate text-sm font-bold text-foreground">{thread.subject}</h2>
          <p className="text-xs text-muted-foreground">{thread.kind === "donation" ? "Percakapan privat donasi" : "Percakapan privat dengan Admin"}</p>
        </div>
      </header>

      <div className="min-h-0 flex-1 space-y-4 overflow-y-auto overscroll-contain px-4 py-5 sm:px-6" aria-live="polite">
        {isLoading ? (
          <p className="py-8 text-center text-sm text-muted-foreground">Memuat pesan…</p>
        ) : messages.length === 0 ? (
          <div className="py-10 text-center">
            <p className="font-semibold text-foreground">Mulai percakapan</p>
            <p className="mt-1 text-sm text-muted-foreground">Pesan hanya terlihat oleh peserta percakapan ini.</p>
          </div>
        ) : messages.map((message) => {
          const mine = message.sender_id.toLowerCase() === userId.toLowerCase();
          const shouldAlignRight = mine;
          const showDivider = message.id === dividerId;
          return (
            <div key={message.id}>
              {showDivider && (
                <div className="flex items-center gap-3 py-1" role="separator" aria-label="Pesan baru">
                  <span className="h-px flex-1 bg-border" aria-hidden="true" />
                  <span className="rounded-full bg-secondary px-3 py-1 text-[11px] font-semibold text-muted-foreground">
                    Pesan baru
                  </span>
                  <span className="h-px flex-1 bg-border" aria-hidden="true" />
                </div>
              )}
              <div className={cn("flex items-end gap-2", shouldAlignRight ? "justify-end" : "justify-start")}>
                {!mine && <ChatAvatar profile={profiles[message.sender_id]} label={senderLabel(message)} />}
                <article className={cn("max-w-[min(85%,38rem)] rounded-2xl px-4 py-3", shouldAlignRight ? "rounded-br-md bg-primary text-primary-foreground" : "rounded-bl-md bg-muted text-foreground")}>
                  <p className={cn("mb-1 text-[11px] font-semibold", shouldAlignRight ? "text-primary-foreground/75" : "text-muted-foreground")}>{senderLabel(message)}</p>
                  {message.image_url && (
                    <button
                      type="button"
                      onClick={() => setLightboxImage({
                        url: message.image_url!,
                        caption: message.body.trim() === "📷" ? senderLabel(message) : message.body,
                      })}
                      className="mb-1.5 block overflow-hidden rounded-xl focus-visible:outline-2 focus-visible:outline-ring"
                      aria-label="Perbesar foto pesan"
                    >
                      {/* User-uploaded chat image served from Supabase Storage. */}
                      {/* eslint-disable-next-line @next/next/no-img-element */}
                      <img
                        src={message.image_url}
                        alt={message.body.trim() === "📷" ? "Foto pesan" : message.body}
                        className="max-h-64 w-full max-w-[16rem] rounded-xl object-cover transition-opacity hover:opacity-95"
                      />
                    </button>
                  )}
                  {(!message.image_url || message.body.trim() !== "📷") && (
                    <p className="whitespace-pre-wrap break-words text-sm leading-relaxed">{message.body}</p>
                  )}
                  <time className={cn("mt-1 block text-[10px]", shouldAlignRight ? "text-right text-primary-foreground/70" : "text-left text-muted-foreground")} dateTime={message.created_at}>
                    {formatChatTime(message.created_at)}
                  </time>
                </article>
              </div>
            </div>
          );
        })}
        <div ref={bottomRef} />
      </div>

      <div className="h-7 shrink-0 px-4 text-xs text-muted-foreground sm:px-6" role="status" aria-live="polite">
        {typing && <span className="inline-flex items-center gap-2">
          Sedang mengetik
          <span className="inline-flex gap-1" aria-hidden="true">
            {[0, 1, 2].map(i => <span key={i} className="size-1 rounded-full bg-current motion-safe:animate-pulse" style={{ animationDelay: `${i * 180}ms` }} />)}
          </span>
        </span>}
      </div>
      {pendingPhoto && (
        <div className="flex shrink-0 items-center gap-3 border-t border-border bg-muted/40 px-4 py-2.5 sm:px-6">
          {/* Local preview URL created with URL.createObjectURL. */}
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img
            src={pendingPhoto.previewUrl}
            alt="Pratinjau foto"
            className="size-12 shrink-0 rounded-lg border border-border object-cover"
          />
          <div className="min-w-0 flex-1">
            <p className="truncate text-xs font-semibold text-foreground">{pendingPhoto.file.name}</p>
            <p className="text-[11px] text-muted-foreground">Foto siap dikirim · Tambah keterangan (opsional)</p>
          </div>
          <Button
            type="button"
            variant="ghost"
            size="icon-sm"
            disabled={isSending}
            aria-label="Hapus foto"
            onClick={() => setPendingPhoto(null)}
          >
            <X className="size-4" aria-hidden="true" />
          </Button>
        </div>
      )}
      {emojiOpen && <div id={`emoji-${thread.id}`} className="flex shrink-0 flex-wrap gap-1 border-t border-border px-4 py-2" role="group" aria-label="Pilih emoji">
        {["😊", "😀", "😂", "❤️", "👍", "🙏", "🎉", "🤝", "🍱", "🍞", "🚚", "📍", "✅", "👋", "🥰", "😅"].map(emoji =>
          <button key={emoji} type="button" aria-label={`Tambahkan ${emoji}`} className="size-10 rounded-lg text-xl hover:bg-muted focus-visible:outline-2 focus-visible:outline-ring"
            onClick={() => {
              const input = inputRef.current;
              const start = input?.selectionStart ?? draft.length;
              const end = input?.selectionEnd ?? start;
              const next = draft.slice(0, start) + emoji + draft.slice(end);
              if (next.length > 2000) return;
              setDraft(next);
              updateTyping(next);
              input?.focus();
              requestAnimationFrame(() => input?.setSelectionRange(start + emoji.length, start + emoji.length));
            }}>{emoji}</button>)}
      </div>}
      <form onSubmit={sendMessage} className="flex shrink-0 items-end gap-2 border-t border-border bg-card p-4 sm:gap-3 sm:px-6">
        <input
          ref={fileInputRef}
          type="file"
          accept="image/*"
          className="hidden"
          onChange={handlePhotoChange}
        />
        <Button
          type="button"
          variant="ghost"
          size="icon-lg"
          disabled={isSending}
          aria-label="Lampirkan foto"
          onClick={() => fileInputRef.current?.click()}
        >
          <ImagePlus aria-hidden="true" />
        </Button>
        <Button type="button" variant="ghost" size="icon-lg" disabled={isSending} aria-label="Pilih emoji" aria-expanded={emojiOpen} aria-controls={`emoji-${thread.id}`} onClick={() => setEmojiOpen(open => !open)}>
          <Smile aria-hidden="true" />
        </Button>
        <Input
          ref={inputRef}
          value={draft}
          onChange={(event) => { const value = event.target.value.slice(0, 2000); setDraft(value); updateTyping(value); }}
          onBlur={stopTyping}
          onKeyDown={event => { if (event.key === "Escape") setEmojiOpen(false); }}
          placeholder={pendingPhoto ? "Tambah keterangan foto (opsional)…" : "Tulis pesan…"}
          aria-label="Tulis pesan"
          autoComplete="off"
          disabled={isSending}
          className="min-h-11"
        />
        <Button type="submit" size="icon-lg" disabled={(!draft.trim() && !pendingPhoto) || isSending} aria-label="Kirim pesan">
          {isSending ? <Loader2 className="animate-spin" aria-hidden="true" /> : <Send aria-hidden="true" />}
        </Button>
      </form>
      <p className="shrink-0 bg-card px-4 pb-3 text-center text-[11px] text-muted-foreground sm:px-6">Pesan dilindungi akses privat berbasis akun.</p>
      {lightboxImage && (
        <div
          role="dialog"
          aria-modal="true"
          aria-label="Tampilan penuh foto pesan"
          className="fixed inset-0 z-50 flex flex-col items-center justify-center bg-black/90 p-4"
          onClick={() => setLightboxImage(null)}
        >
          <Button
            type="button"
            variant="ghost"
            size="icon-lg"
            aria-label="Tutup foto"
            className="absolute right-4 top-4 text-white hover:bg-white/15 hover:text-white"
            onClick={() => setLightboxImage(null)}
          >
            <X className="size-6" aria-hidden="true" />
          </Button>
          {/* Fullscreen chat image served from Supabase Storage. */}
          {/* eslint-disable-next-line @next/next/no-img-element */}
          <img
            src={lightboxImage.url}
            alt={lightboxImage.caption ?? "Foto pesan"}
            className="max-h-[82vh] max-w-[92vw] rounded-xl object-contain"
            onClick={(event) => event.stopPropagation()}
          />
          {lightboxImage.caption && (
            <p className="mt-3 max-w-lg rounded-full bg-white/15 px-4 py-1.5 text-center text-xs font-medium text-white">
              {lightboxImage.caption}
            </p>
          )}
        </div>
      )}
    </div>
  );
}

function otherParticipant(thread: ChatThread, userId: string | null, profiles: Record<string, ChatProfile>) {
  if (thread.kind === "donation") return (thread.provider_id === userId ? thread.partner_id : thread.provider_id) ?? "";
  return thread.requester_id !== userId ? thread.requester_id ?? "" : Object.values(profiles).find(p => p.role === "admin")?.id ?? "";
}

function formatThreadPreview(preview: ThreadPreview | undefined, userId: string | null) {
  if (!preview) return "Belum ada pesan";
  const prefix = userId && preview.sender_id.toLowerCase() === userId.toLowerCase() ? "Anda: " : "";
  const cleaned = preview.body.replace(/\s+/g, " ").trim();
  if (preview.image_url) {
    const caption = cleaned === "📷" ? "" : cleaned;
    return prefix + (caption ? `📷 ${caption}` : "📷 Foto");
  }
  return prefix + (cleaned || "Belum ada pesan");
}

function formatChatTime(value: string) {
  return new Date(value).toLocaleString("id-ID", {
    day: "numeric",
    month: "short",
    hour: "2-digit",
    minute: "2-digit",
  });
}
