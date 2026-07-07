import { RouterProvider } from 'react-router-dom'

import { router } from '@/app/router/router'
import { QueryProvider } from '@/app/providers/QueryProvider'
import { ThemeProvider } from '@/app/providers/ThemeProvider'

/**
 * Root composition of all app-wide providers.
 * Order: data (Query) -> presentation (Theme) -> routing (Router).
 */
export function AppProviders() {
  return (
    <QueryProvider>
      <ThemeProvider>
        <RouterProvider router={router} />
      </ThemeProvider>
    </QueryProvider>
  )
}
