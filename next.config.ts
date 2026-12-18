import type { NextConfig } from "next";

const DEFAULT_SUPABASE_HOST = "llfwmekdxalzwzljfefc.supabase.co";

function getSupabaseHostname(): string {
  const raw = process.env.NEXT_PUBLIC_SUPABASE_URL;
  if (!raw) return DEFAULT_SUPABASE_HOST;
  try {
    const parsed = new URL(raw);
    if (parsed.protocol === "https:" && parsed.hostname.endsWith(".supabase.co")) {
      return parsed.hostname;
    }
  } catch {
    // Fallback to pinned project host
  }
  return DEFAULT_SUPABASE_HOST;
}

const supabaseHost = getSupabaseHostname();

const securityHeaders = [
  { key: "X-Frame-Options", value: "DENY" },
  { key: "X-Content-Type-Options", value: "nosniff" },
  { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
  {
    key: "Permissions-Policy",
    value: "camera=(self), geolocation=(self), microphone=()",
  },
  {
    key: "Content-Security-Policy",
    value: "frame-ancestors 'none'",
  },
];

const nextConfig: NextConfig = {
  poweredByHeader: false,
  experimental: {
    agentUpgrade: "security",
  },
  turbopack: {
    rules: {
      "*.css": {
        loaders: ["@tailwindcss/turbopack"],
        as: "*.css",
      },
    },
  },
  images: {
    remotePatterns: [
      {
        protocol: "https",
        hostname: supabaseHost,
        pathname: "/storage/v1/object/public/donation-images/**",
      },
    ],
  },
  async headers() {
    return [
      {
        source: "/(.*)",
        headers: securityHeaders,
      },
    ];
  },
};

export default nextConfig;
