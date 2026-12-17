"use client";

import { useState } from "react";

export interface ChatProfile {
  id: string;
  username?: string | null;
  full_name: string | null;
  organization_name: string;
  avatar_url: string | null;
  role: string;
}

export function profileName(profile?: ChatProfile) {
  const uname = profile?.username?.trim();
  if (uname) return uname.startsWith("@") ? uname : `@${uname}`;
  return profile?.full_name || profile?.organization_name || "Pengguna";
}

export function ChatAvatar({ profile, label }: { profile?: ChatProfile; label: string }) {
  const [failedUrl, setFailedUrl] = useState<string | null>(null);
  const name = profile ? profileName(profile) : label;
  const initials = name
    .replace(/^@+/, "")
    .split(/\s+/)
    .filter(Boolean)
    .slice(0, 2)
    .map(part => part[0])
    .join("")
    .toUpperCase();
  return <span className="flex size-9 shrink-0 items-center justify-center overflow-hidden rounded-full bg-secondary text-xs font-bold text-secondary-foreground" aria-label={name}>
    {profile?.avatar_url && failedUrl !== profile.avatar_url
      // User-uploaded avatar URLs are already served by Supabase Storage.
      // eslint-disable-next-line @next/next/no-img-element
      ? <img src={profile.avatar_url} alt="" className="size-full object-cover" onError={() => setFailedUrl(profile.avatar_url)} />
      : initials || "?"}
  </span>;
}
