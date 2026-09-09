import type { Metadata, Viewport } from "next";
import { Geist, Geist_Mono } from "next/font/google";
import { ThemeProvider } from "next-themes";
import "./globals.css";
import { Toaster } from "@/components/ui/sonner";
import { RegisterSw } from "@/components/studio/register-sw";

const geistSans = Geist({
  variable: "--font-geist-sans",
  subsets: ["latin"],
});

const geistMono = Geist_Mono({
  variable: "--font-geist-mono",
  subsets: ["latin"],
});

export const metadata: Metadata = {
  title: "GBA Tileset Studio",
  description:
    "Browser-based GBA tilesheet & metatile editor for pokeemerald — 15-bit color quantization, Porymap-compatible export, works offline.",
  keywords: [
    "GBA",
    "pokeemerald",
    "tileset",
    "metatile",
    "Porymap",
    "pixel art",
    "PWA",
  ],
  authors: [{ name: "GBA Tileset Studio" }],
  icons: {
    icon: "/icons/icon.svg",
    apple: "/icons/icon-192.png",
  },
  openGraph: {
    title: "GBA Tileset Studio",
    description:
      "Browser-based GBA tilesheet & metatile editor for pokeemerald — 15-bit color quantization, Porymap-compatible export, works offline.",
    type: "website",
    siteName: "GBA Tileset Studio",
  },
  twitter: {
    card: "summary_large_image",
    title: "GBA Tileset Studio",
    description:
      "Browser-based GBA tilesheet & metatile editor for pokeemerald — 15-bit color quantization, Porymap-compatible export, works offline.",
  },
};

export const viewport: Viewport = {
  themeColor: "#059669",
  width: "device-width",
  initialScale: 1,
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en" suppressHydrationWarning>
      <body
        className={`${geistSans.variable} ${geistMono.variable} antialiased bg-background text-foreground`}
      >
        <ThemeProvider
          attribute="class"
          defaultTheme="system"
          enableSystem
          disableTransitionOnChange
        >
          {children}
          <RegisterSw />
          {/* Single global toast viewport — sonner toasts render once per
              <Toaster> mount, so exactly one must exist for the whole app. */}
          <Toaster richColors closeButton position="bottom-right" />
        </ThemeProvider>
      </body>
    </html>
  );
}
