import type { NextConfig } from "next";

export default {
  agentRules: false,
  experimental: { agentUpgrade: false },
  poweredByHeader: false,
  transpilePackages: ["@zooget/core"]
} satisfies NextConfig;
