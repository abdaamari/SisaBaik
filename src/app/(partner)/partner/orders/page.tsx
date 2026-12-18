"use client";

import { useState, useEffect, useCallback, useMemo } from "react";
import { useRouter } from "next/navigation";
import Link from "next/link";
import { createClient } from "@/lib/supabase/client";
import { toast } from "sonner";
import { CheckCircle, MapPin, Truck, XCircle } from "lucide-react";
import { Button, buttonVariants } from "@/components/ui/button";
import { Card, CardContent } from "@/components/ui/card";
import { ChoiceChips } from "@/components/ui/choice-chips";
import { ConfirmDialog } from "@/components/ui/confirm-dialog";
import { EmptyState } from "@/components/ui/empty-state";
import { FreshnessMeter } from "@/components/ui/freshness-meter";
import { PageHeader } from "@/components/ui/page-header";
import { PageLoader } from "@/components/ui/page-loader";
import { PickupMap } from "@/components/ui/pickup-map";
import { Pagination } from "@/components/ui/pagination";
import { Reveal } from "@/components/ui/reveal";
import { StatusBadge } from "@/components/ui/status-badge";
import { StatusTimeline, getOrderTimeline } from "@/components/ui/status-timeline";
import { formatDateTime, getProviderName, type ProfileRef } from "@/lib/format";
import { checkAndSendExpiryAlerts } from "@/lib/expiry-alerts";

interface OrderDonation {
  id: string;
  provider_id: string;
  food_name: string;
  category: string;
  quantity: number;
  unit: string;
  status: string;
  expiry_time: string;
  pickup_address: string;
  latitude: number | null;
  longitude: number | null;
  description: string | null;
  profiles?: ProfileRef;
}

interface OrderRow {
  id: string;
  status: string;
  claimed_at: string;
  completed_at: string | null;
  donation_id: string;
  donations: OrderDonation | null;
}

const PAGE_SIZE = 10;

type OrderAction = "in_transit" | "completed" | "cancelled";
type StatusFilter = "all" | "pending" | "in_transit" | "completed" | "cancelled";

const STATUS_OPTIONS: { value: StatusFilter; label: string }[] = [
  { value: "all", label: "Semua" },
  { value: "pending", label: "Menunggu" },
  { value: "in_transit", label: "Dalam pengiriman" },
  { value: "completed", label: "Selesai" },
  { value: "cancelled", label: "Dibatalkan" },
];

// What the confirmation dialog says for each action. The button always names what it will do.
const ACTION_COPY: Record<OrderAction, { title: string; description: string; confirm: string; tone: "default" | "danger" }> = {
  in_transit: {
    title: "Mulai pengiriman?",
    description: "Status pesanan menjadi Dalam pengiriman. Pastikan makanan sudah Anda jemput.",
    confirm: "Mulai pengiriman",
    tone: "default",
  },
  completed: {
    title: "Tandai pesanan selesai?",
    description: "Lakukan ini setelah makanan sampai ke penerima. Status tidak bisa diubah lagi.",
    confirm: "Tandai selesai",
    tone: "default",
  },
  cancelled: {
    title: "Batalkan pesanan ini?",
    description: "Pesanan dibatalkan dan tidak bisa dilanjutkan lagi.",
    confirm: "Batalkan pesanan",
    tone: "danger",
  },
};

export default function PartnerOrdersPage() {
  const router = useRouter();
  const supabase = createClient();
  const [isLoading, setIsLoading] = useState(true);
  const [orders, setOrders] = useState<OrderRow[]>([]);
  const [statusFilter, setStatusFilter] = useState<StatusFilter>("all");
  const [page, setPage] = useState(1);
  const [totalCount, setTotalCount] = useState(0);
  const [pending, setPending] = useState<{ order: OrderRow; next: OrderAction } | null>(null);
  const [pickupCode, setPickupCode] = useState("");
  const [pickupCodeError, setPickupCodeError] = useState<string | null>(null);
  const [updatingId, setUpdatingId] = useState<string | null>(null);

  const totalPages = Math.max(1, Math.ceil(totalCount / PAGE_SIZE));

  const fetchOrders = useCallback(async () => {
    setIsLoading(true);
    try {
      const { data: { user } } = await supabase.auth.getUser();
      if (!user) { router.push("/login"); return; }

      const from = (page - 1) * PAGE_SIZE;
      const to = from + PAGE_SIZE - 1;

      const { data, error, count } = await supabase
        .from("orders")
        .select("id, status, claimed_at, completed_at, donation_id, donations!inner(id, provider_id, food_name, category, quantity, unit, status, expiry_time, pickup_address, latitude, longitude, description, profiles!donations_provider_id_fkey(organization_name))", { count: "exact" })
        .eq("partner_id", user.id)
        .order("claimed_at", { ascending: false })
        .range(from, to);
      if (error) throw error;
      setTotalCount(count ?? 0);
      setOrders((data as unknown as OrderRow[]) ?? []);
    } catch (err: unknown) {
      const msg = err instanceof Error ? err.message : "Gagal memuat pesanan";
      toast.error(msg);
    } finally { setIsLoading(false); }

    // Cek pesanan yang donasi-nya akan kadaluwarsa
    await checkAndSendExpiryAlerts();
  }, [supabase, router, page]);

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void fetchOrders();
  }, [fetchOrders]);

  function changeStatusFilter(value: StatusFilter) {
    setStatusFilter(value);
    setPage(1);
  }

  const counts = useMemo(() => {
    const result: Record<StatusFilter, number> = { all: totalCount, pending: 0, in_transit: 0, completed: 0, cancelled: 0 };
    for (const order of orders) {
      if (order.status in result) result[order.status as StatusFilter] += 1;
    }
    return result;
  }, [orders, totalCount]);

  const handleUpdate = async () => {
    if (!pending) return;
    const { order, next } = pending;
    const cleanCode = pickupCode.replace(/\D/g, "").slice(0, 4);
    if (next === "completed" && cleanCode.length !== 4) {
      setPickupCodeError("Masukkan 4 digit kode serah-terima dari penyedia.");
      return;
    }
    setPickupCodeError(null);
    setUpdatingId(order.id);
    try {
      const rpcClient = supabase as unknown as {
        rpc: (n: string, a: Record<string, string>) => Promise<{ data: { success: boolean; error?: string }; error: unknown }>;
      };
      const { data, error } =
        next === "completed"
          ? await rpcClient.rpc("complete_order_with_code", { p_order_id: order.id, p_pickup_code: cleanCode })
          : await rpcClient.rpc("update_order_status", { p_order_id: order.id, p_new_status: next });
      if (error) throw error;
      if (!data?.success) throw new Error(data?.error ?? "Gagal memperbarui status");

      // Kirim notifikasi ke provider tentang perubahan status order
      const { data: { user } } = await supabase.auth.getUser();
      if (user && pending.order.donations) {
        try {
          const statusLabels: Record<string, string> = {
            in_transit: "Dalam pengiriman",
            completed: "Selesai",
            cancelled: "Dibatalkan",
          };
          // eslint-disable-next-line @typescript-eslint/no-explicit-any
          await (supabase as any).from("notifications").insert({
            user_id: pending.order.donations.provider_id,
            type: "order_status_changed",
            title: "Status pesanan berubah",
            message: `Pesanan "${pending.order.donations.food_name}" sekarang berstatus ${statusLabels[next] ?? next}.`,
            data: JSON.stringify({ order_id: pending.order.id, donation_id: pending.order.donation_id, new_status: next }),
          });
        } catch {
          // Gagal kirim notifikasi tidak boleh gagalkan update status
        }
      }

      toast.success(next === "completed" ? "Pesanan selesai." : next === "cancelled" ? "Pesanan dibatalkan." : "Status diperbarui.");
      setPending(null);
      setPickupCode("");
      setPickupCodeError(null);
      await fetchOrders();
    } catch (err: unknown) {
      const msg = err instanceof Error ? err.message : "Gagal memperbarui pesanan";
      if (next === "completed") setPickupCodeError(msg);
      toast.error(msg);
    } finally { setUpdatingId(null); }
  };

  const filtered = orders.filter((o) => statusFilter === "all" || o.status === statusFilter);

  if (isLoading) {
    return <PageLoader variant="list" label="Memuat pesanan" />;
  }

  return (
    <div>
      <Reveal delayIndex={0}>
        <PageHeader
          title="Pesanan saya"
          description="Pantau tiap donasi yang Anda klaim, dari penjemputan sampai makanan sampai."
          action={
            <Link href="/partner/donations" className={buttonVariants({ variant: "outline", size: "lg" })}>
              Cari donasi
            </Link>
          }
        />
      </Reveal>

      {totalCount === 0 ? (
        <EmptyState
          icon={<Truck className="size-6" />}
          title="Belum ada pesanan"
          description="Klaim donasi dari halaman Donasi tersedia, lalu kelola penjemputannya di sini."
          action={
            <Link href="/partner/donations" className={buttonVariants()}>
              Jelajahi donasi
            </Link>
          }
        />
      ) : (
        <div className="space-y-6">
          <ChoiceChips
            label="Filter status pesanan"
            value={statusFilter}
            onChange={changeStatusFilter}
            options={STATUS_OPTIONS.map((option) => ({ ...option, count: counts[option.value] }))}
          />

          {filtered.length === 0 ? (
            <EmptyState
              icon={<Truck className="size-6" />}
              title="Tidak ada pesanan di tahap ini"
              description="Pilih tahap lain untuk melihat pesanan Anda."
              action={
                <Button variant="outline" onClick={() => changeStatusFilter("all")}>
                  Tampilkan semua
                </Button>
              }
            />
          ) : (
            <>
              <ul className="grid gap-4">
                {filtered.map((o) => {
                  const d = o.donations;
                  const isPending = o.status === "pending";
                  const isTransit = o.status === "in_transit";
                  const busy = updatingId === o.id;
                  return (
                    <li key={o.id}>
                      <Card>
                        <CardContent className="space-y-5">
                          <div className="flex flex-wrap items-start justify-between gap-3">
                            <div className="min-w-0">
                              <h2 className="truncate font-heading text-xl font-bold">{d?.food_name ?? "Donasi"}</h2>
                              <p className="mt-0.5 text-sm text-muted-foreground">
                                {d ? getProviderName(d.profiles) : "Penyedia"}
                                {d && (
                                  <>
                                    {" "}
                                    <span aria-hidden="true">·</span> {d.category}{" "}
                                    <span aria-hidden="true">·</span>{" "}
                                    <span className="tabular-nums">
                                      {d.quantity} {d.unit}
                                    </span>
                                  </>
                                )}
                              </p>
                            </div>
                            <StatusBadge status={o.status} type="order" />
                          </div>

                          <StatusTimeline steps={getOrderTimeline(o.status)} orientation="horizontal" />

                          {d && (isPending || isTransit) && (
                            <div className="rounded-xl bg-muted px-4 py-3">
                              <FreshnessMeter expiryTime={d.expiry_time} />
                            </div>
                          )}

                          <div className="space-y-1.5 text-sm text-muted-foreground">
                            {d && (
                              <p className="flex items-start gap-2">
                                <MapPin className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
                                <span>{d.pickup_address}</span>
                              </p>
                            )}
                            <p>Diklaim {formatDateTime(o.claimed_at)}</p>
                            {o.completed_at && <p>Selesai {formatDateTime(o.completed_at)}</p>}
                          </div>

                          {d && (
                            <details className="rounded-xl border border-border p-4">
                              <summary className="cursor-pointer rounded text-sm font-semibold focus-visible:outline-2 focus-visible:outline-ring">
                                Lihat peta pengambilan
                              </summary>
                              <div className="mt-4">
                                <PickupMap latitude={d.latitude} longitude={d.longitude} address={d.pickup_address} />
                              </div>
                            </details>
                          )}

                          <div className="flex flex-wrap items-center gap-2 border-t border-border pt-4">
                            {isPending && (
                              <Button disabled={busy} onClick={() => setPending({ order: o, next: "in_transit" })}>
                                <Truck aria-hidden="true" />
                                Mulai pengiriman
                              </Button>
                            )}
                            {isTransit && (
                              <Button
                                disabled={busy}
                                onClick={() => {
                                  setPickupCode("");
                                  setPickupCodeError(null);
                                  setPending({ order: o, next: "completed" });
                                }}
                              >
                                <CheckCircle aria-hidden="true" />
                                Tandai selesai
                              </Button>
                            )}
                            {(isPending || isTransit) && (
                              <Button variant="destructive" disabled={busy} onClick={() => setPending({ order: o, next: "cancelled" })}>
                                <XCircle aria-hidden="true" />
                                Batalkan
                              </Button>
                            )}
                            {d && (
                              <Link href={`/partner/donations/${d.id}`} className={buttonVariants({ variant: "ghost", className: "sm:ml-auto" })}>
                                Lihat donasi
                              </Link>
                            )}
                          </div>
                        </CardContent>
                      </Card>
                    </li>
                  );
                })}
              </ul>
              <Pagination page={page} totalPages={totalPages} onPageChange={setPage} />
            </>
          )}
        </div>
      )}

      <ConfirmDialog
        open={pending !== null && pending.next !== "completed"}
        onOpenChange={(open) => {
          if (!open) setPending(null);
        }}
        title={pending && pending.next !== "completed" ? ACTION_COPY[pending.next].title : ""}
        description={pending && pending.next !== "completed" ? ACTION_COPY[pending.next].description : undefined}
        confirmLabel={pending && pending.next !== "completed" ? ACTION_COPY[pending.next].confirm : "Konfirmasi"}
        tone={pending && pending.next !== "completed" ? ACTION_COPY[pending.next].tone : "default"}
        loading={updatingId !== null}
        onConfirm={handleUpdate}
      />

      {pending?.next === "completed" && (
        <div
          className="fixed inset-0 z-50 flex items-center justify-center bg-black/50 p-4"
          role="dialog"
          aria-modal="true"
          aria-labelledby="pickup-code-dialog-title"
        >
          <div className="w-full max-w-md rounded-2xl border border-border bg-card p-6 shadow-xl">
            <h2 id="pickup-code-dialog-title" className="font-heading text-lg font-bold">
              Verifikasi kode serah-terima
            </h2>
            <p className="mt-1.5 text-sm text-muted-foreground">
              Minta kode 4 digit dari penyedia makanan saat penjemputan untuk menyelesaikan pesanan ini.
            </p>
            <div className="mt-4 space-y-2">
              <label htmlFor="pickup-code-input" className="text-sm font-semibold">
                Kode 4 digit
              </label>
              <input
                id="pickup-code-input"
                type="text"
                inputMode="numeric"
                autoComplete="one-time-code"
                maxLength={4}
                value={pickupCode}
                onChange={(e) => {
                  const digits = e.target.value.replace(/\D/g, "").slice(0, 4);
                  setPickupCode(digits);
                  if (pickupCodeError) setPickupCodeError(null);
                }}
                placeholder="••••"
                className="w-full rounded-xl border border-input bg-background px-4 py-3 text-center font-mono text-2xl font-bold tracking-[0.5em] focus:outline-none focus:ring-2 focus:ring-ring"
              />
              {pickupCodeError && (
                <p role="alert" className="text-sm text-destructive">
                  {pickupCodeError}
                </p>
              )}
            </div>
            <div className="mt-6 flex justify-end gap-2">
              <Button
                type="button"
                variant="outline"
                disabled={updatingId !== null}
                onClick={() => {
                  setPending(null);
                  setPickupCode("");
                  setPickupCodeError(null);
                }}
              >
                Batal
              </Button>
              <Button
                type="button"
                disabled={updatingId !== null || pickupCode.replace(/\D/g, "").length !== 4}
                onClick={() => void handleUpdate()}
              >
                {updatingId !== null ? "Memverifikasi..." : "Selesaikan pesanan"}
              </Button>
            </div>
          </div>
        </div>
      )}
    </div>
  );
}
