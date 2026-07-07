import { AppBar, Box, IconButton, Toolbar, Typography } from '@mui/material'
import { Menu as MenuIcon, ShieldCheck } from 'lucide-react'
import { Outlet } from 'react-router-dom'

import { useUiStore } from '@/stores/useUiStore'

/**
 * App shell: top bar + routed content outlet.
 * Intentionally minimal - feature layouts/pages come later.
 */
export function RootLayout() {
  const toggleSidebar = useUiStore((s) => s.toggleSidebar)

  return (
    <Box sx={{ minHeight: '100vh', display: 'flex', flexDirection: 'column' }}>
      <AppBar position="static" color="primary" elevation={0}>
        <Toolbar>
          <IconButton
            edge="start"
            color="inherit"
            aria-label="toggle navigation"
            onClick={toggleSidebar}
            sx={{ mr: 1 }}
          >
            <MenuIcon size={20} />
          </IconButton>
          <ShieldCheck size={22} style={{ marginRight: 8 }} />
          <Typography variant="h6" component="div">
            InfraGuard
          </Typography>
        </Toolbar>
      </AppBar>

      <Box component="main" sx={{ flex: 1, p: 3 }}>
        <Outlet />
      </Box>
    </Box>
  )
}
