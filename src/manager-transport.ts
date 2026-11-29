import { Channel as TauriChannel, invoke as tauriInvoke } from "@tauri-apps/api/core";
import { listen as tauriListen, type EventCallback } from "@tauri-apps/api/event";

interface ManagerBridge {
  postMessage(message: { command: string; args: Record<string, unknown> }): Promise<unknown>;
}

const bridge = (window as Window & {
  webkit?: { messageHandlers?: { diehaoManager?: ManagerBridge } };
}).webkit?.messageHandlers?.diehaoManager;

export const isSwiftHost = bridge !== undefined;
let navigation: ((payload: unknown) => void) | undefined;
const listeners = new Map<string, Set<(payload: unknown) => void>>();

class SwiftNavigationChannel<T> {
  constructor(callback?: (payload: T) => void) { navigation = payload => callback?.(payload as T); }
  toJSON(): boolean { return true; }
}

export const Channel = bridge ? SwiftNavigationChannel : TauriChannel;
export type Channel<T> = SwiftNavigationChannel<T> | TauriChannel<T>;

if (bridge) {
  Object.defineProperty(window, "diehaoManagerNavigation", {
    value: (payload: unknown) => navigation?.(payload),
  });
  Object.defineProperty(window, "diehaoManagerEvent", {
    value: (name: string, payload: unknown) => {
      for (const listener of listeners.get(name) ?? []) listener(payload);
    },
  });
}

export async function invoke<T>(command: string, args: Record<string, unknown> = {}): Promise<T> {
  if (!bridge) return tauriInvoke<T>(command, args);
  const payload: Record<string, unknown> = JSON.parse(JSON.stringify(args));
  return await bridge.postMessage({ command, args: payload }) as T;
}

export async function listen<T>(event: string, callback: EventCallback<T>): Promise<() => void> {
  if (!bridge) return tauriListen(event, callback);
  const handlers = listeners.get(event) ?? new Set<(payload: unknown) => void>();
  const listener = (payload: unknown) => callback({ event, id: 0, payload: payload as T });
  handlers.add(listener);
  listeners.set(event, handlers);
  return () => {
    handlers.delete(listener);
    if (!handlers.size) listeners.delete(event);
  };
}
