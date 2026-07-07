/**
 * Centralized, typed access to environment configuration.
 * Read values from here rather than touching import.meta.env directly.
 */
export const env = {
  /** InfraGuard server API base URL. Falls back to the local dev server. */
  apiBaseUrl: import.meta.env.VITE_API_BASE_URL ?? 'http://localhost:8443',
} as const
