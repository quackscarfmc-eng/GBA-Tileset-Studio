"use client";

import { useEffect, useState } from "react";
import { MonitorSmartphone } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";

/**
 * Minimal typing for the (non-standard) beforeinstallprompt event.
 * Avoids `any` while staying honest about what we use.
 */
interface BeforeInstallPromptEvent extends Event {
  preventDefault: () => void;
  prompt: () => Promise<{ outcome: string }>;
}

type DeferredPrompt = Pick<BeforeInstallPromptEvent, "prompt"> | null;

export function PwaButton() {
  const [deferredPrompt, setDeferredPrompt] = useState<DeferredPrompt>(null);
  const [hasPrompt, setHasPrompt] = useState(false);

  useEffect(() => {
    const onBeforeInstallPrompt = (event: Event) => {
      const bipEvent = event as unknown as BeforeInstallPromptEvent;
      bipEvent.preventDefault();
      setDeferredPrompt(() => ({
        prompt: bipEvent.prompt.bind(bipEvent),
      }));
      setHasPrompt(true);
    };

    const onAppInstalled = () => {
      setDeferredPrompt(null);
      setHasPrompt(false);
      toast.success("App installed", {
        description: "GBA Tileset Studio now works offline.",
      });
    };

    window.addEventListener("beforeinstallprompt", onBeforeInstallPrompt);
    window.addEventListener("appinstalled", onAppInstalled);

    return () => {
      window.removeEventListener("beforeinstallprompt", onBeforeInstallPrompt);
      window.removeEventListener("appinstalled", onAppInstalled);
    };
  }, []);

  if (!hasPrompt) return null;

  const handleInstall = () => {
    deferredPrompt
      ?.prompt()
      .then((res) => {
        if (res?.outcome === "accepted") setHasPrompt(false);
      })
      .catch(() => {})
      .finally(() => {
        setHasPrompt(false);
        setDeferredPrompt(null);
      });
  };

  return (
    <Button
      variant="outline"
      size="sm"
      onClick={handleInstall}
      aria-label="Install app as offline PWA"
    >
      <MonitorSmartphone className="h-4 w-4" />
      Install App
    </Button>
  );
}
