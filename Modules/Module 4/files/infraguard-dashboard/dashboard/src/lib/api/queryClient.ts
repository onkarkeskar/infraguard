import { QueryClient } from '@tanstack/react-query'

/**
 * Application-wide TanStack Query client.
 * Tune caching/retry defaults here in one place.
 */
export const queryClient = new QueryClient({
  defaultOptions: {
    queries: {
      staleTime: 30_000, // 30s before data is considered stale
      retry: 1,
      refetchOnWindowFocus: false,
    },
  },
})
