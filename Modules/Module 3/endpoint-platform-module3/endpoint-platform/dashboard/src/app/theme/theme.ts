import { createTheme } from '@mui/material/styles'

/**
 * Base MUI theme for InfraGuard. Extend palette/typography/components here.
 */
export const theme = createTheme({
  palette: {
    mode: 'light',
    primary: { main: '#2e75b6' },
    secondary: { main: '#1f3a5f' },
    background: { default: '#f5f7fa' },
  },
  shape: { borderRadius: 8 },
  typography: {
    fontFamily: [
      'Inter',
      'Segoe UI',
      'Roboto',
      'Helvetica',
      'Arial',
      'sans-serif',
    ].join(','),
  },
})
