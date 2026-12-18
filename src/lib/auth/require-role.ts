import "server-only";
import { redirect } from "next/navigation";
import { createClient } from "@/lib/supabase/server";

export type AppRole = "provider" | "partner" | "admin";

/**
 * Defense-in-depth server-side auth & role guard for Server Components.
 * Always verifies the user against Supabase Auth (getUser) and checks
 * public.profiles.role rather than relying solely on src/proxy.ts.
 */
export async function requireRole(expectedRole: AppRole) {
  const supabase = await createClient();
  const {
    data: { user },
    error: authError,
  } = await supabase.auth.getUser();

  if (authError || !user) {
    redirect("/login");
  }

  const { data: profile, error: profileError } = (await supabase
    .from("profiles")
    .select("role")
    .eq("id", user.id)
    .single()) as { data: { role: AppRole } | null; error: Error | null };

  if (profileError || !profile) {
    redirect("/complete-profile");
  }

  if (profile.role !== expectedRole) {
    redirect("/");
  }

  return { user, role: profile.role };
}
