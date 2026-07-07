import { Card, CardContent, Chip, Stack, Typography } from '@mui/material'
import { CheckCircle2 } from 'lucide-react'

import { useUiStore } from '@/stores/useUiStore'

const WIRED = [
  'Vite + React + TypeScript',
  'Material UI (theme + CssBaseline)',
  'React Router',
  'TanStack Query',
  'Zustand',
  'Axios',
  'Lucide React',
]

/**
 * Placeholder shown after initialization. Not a business page - it exists only
 * to confirm the toolchain and providers are wired and rendering.
 */
export function WelcomePlaceholder() {
  // Reading Zustand state here proves the store is connected.
  const sidebarOpen = useUiStore((s) => s.sidebarOpen)

  return (
    <Card sx={{ maxWidth: 560, mx: 'auto', mt: 4 }}>
      <CardContent>
        <Typography variant="h5" gutterBottom>
          Dashboard initialized
        </Typography>
        <Typography variant="body2" color="text.secondary" sx={{ mb: 2 }}>
          The project scaffold is ready. No business pages yet. Sidebar state
          (Zustand) is currently{' '}
          <strong>{sidebarOpen ? 'open' : 'closed'}</strong> — toggle it from the
          menu icon above.
        </Typography>

        <Stack spacing={1}>
          {WIRED.map((item) => (
            <Stack key={item} direction="row" spacing={1} alignItems="center">
              <CheckCircle2 size={18} color="#2e7d32" />
              <Typography variant="body2">{item}</Typography>
            </Stack>
          ))}
        </Stack>

        <Chip label="Ready for development" color="success" sx={{ mt: 2 }} />
      </CardContent>
    </Card>
  )
}
