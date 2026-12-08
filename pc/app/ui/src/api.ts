// The one place that talks to Rust. Without Tauri (a browser preview) it talks to the in-memory mock instead.
import { mock } from "./mock";

interface TauriGlobal {
  core: { invoke: (cmd: string, args?: Record<string, unknown>) => Promise<unknown> };
  event: { listen: (name: string, cb: (e: { payload: unknown }) => void) => Promise<() => void> };
}
declare global {
  interface Window {
    __TAURI__?: TauriGlobal;
  }
}

export const inTauri = typeof window !== "undefined" && !!window.__TAURI__;

export async function call<T>(cmd: string, args?: Record<string, unknown>): Promise<T> {
  if (window.__TAURI__) return (await window.__TAURI__.core.invoke(cmd, args)) as T;
  return (await mock.call(cmd, args)) as T;
}

export function listen<T>(name: string, cb: (payload: T) => void): void {
  if (window.__TAURI__) {
    void window.__TAURI__.event.listen(name, (e) => cb(e.payload as T));
  } else {
    mock.on(name, cb as (p: unknown) => void);
  }
}

// `?still=1` (screenshots) behaves like "reduce motion" and also freezes CSS animations.
const still = new URLSearchParams(location.search).has("still");
if (still) document.documentElement.classList.add("still");
export const reducedMotion = (): boolean => still || window.matchMedia("(prefers-reduced-motion: reduce)").matches;
