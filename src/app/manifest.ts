import type { MetadataRoute } from "next";

export default function manifest(): MetadataRoute.Manifest {
  return {
    name: "GBA Tileset Studio",
    short_name: "Tileset Studio",
    description:
      "Browser-based GBA tilesheet & metatile editor for pokeemerald — 15-bit color quantization with Porymap-compatible export.",
    start_url: "/",
    id: "/",
    display: "standalone",
    orientation: "any",
    background_color: "#0f172a",
    theme_color: "#059669",
    categories: ["graphics", "productivity"],
    icons: [
      {
        src: "/icons/icon-192.png",
        sizes: "192x192",
        type: "image/png",
      },
      {
        src: "/icons/icon-512.png",
        sizes: "512x512",
        type: "image/png",
        purpose: "any",
      },
      {
        src: "/icons/icon-maskable-512.png",
        sizes: "512x512",
        type: "image/png",
        purpose: "maskable",
      },
    ],
  };
}
