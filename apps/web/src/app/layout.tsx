import { brandColors } from "@zooget/core";
import type { Metadata, Viewport } from "next";
import type { CSSProperties, ReactNode } from "react";
import "./styles.css";

export const metadata: Metadata = {
  applicationName: "ZooGet",
  title: "ZooGet | Ramanathapuram",
  description: "Browse everyday groceries from ZooGet for Ramanathapuram city center."
};

export const viewport: Viewport = { themeColor: brandColors.cream };

const theme = {
  "--navy": brandColors.navy,
  "--marigold": brandColors.marigold,
  "--cream": brandColors.cream,
  "--paper": brandColors.paper,
  "--gold-wash": brandColors.goldWash,
  "--line": brandColors.line,
  "--muted": brandColors.muted
} as CSSProperties;

export default function RootLayout({ children }: { children: ReactNode }) {
  return <html lang="en" style={theme}><body>{children}</body></html>;
}
