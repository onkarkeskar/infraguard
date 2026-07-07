import { create } from 'zustand'

/**
 * Global UI state (Zustand).
 * Holds cross-cutting interface state such as the sidebar toggle.
 * Feature/domain stores can live alongside this one as the app grows.
 */
interface UiState {
  sidebarOpen: boolean
  toggleSidebar: () => void
  setSidebarOpen: (open: boolean) => void
}

export const useUiStore = create<UiState>((set) => ({
  sidebarOpen: true,
  toggleSidebar: () => set((state) => ({ sidebarOpen: !state.sidebarOpen })),
  setSidebarOpen: (open) => set({ sidebarOpen: open }),
}))
