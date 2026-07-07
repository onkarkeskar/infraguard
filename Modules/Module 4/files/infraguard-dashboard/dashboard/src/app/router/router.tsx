import { createBrowserRouter } from 'react-router-dom'

import { RootLayout } from '@/components/layout/RootLayout'
import { WelcomePlaceholder } from '@/components/WelcomePlaceholder'

/**
 * Application router. Business routes get added as children of RootLayout
 * as features are built.
 */
export const router = createBrowserRouter([
  {
    path: '/',
    element: <RootLayout />,
    children: [{ index: true, element: <WelcomePlaceholder /> }],
  },
])
