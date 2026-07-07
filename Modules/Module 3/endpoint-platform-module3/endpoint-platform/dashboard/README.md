# InfraGuard Dashboard

React + TypeScript admin dashboard for the InfraGuard endpoint management
platform. Built with Vite.

This module is **initialized only** — the toolchain, providers, and folder
structure are in place, but no business pages exist yet.

## Stack

- **Vite** + **React 18** + **TypeScript**
- **Material UI** (theme + CssBaseline)
- **React Router** (data router)
- **TanStack Query** (server state, with devtools in dev)
- **Zustand** (client/UI state)
- **Axios** (HTTP client, pre-configured instance)
- **Lucide React** (icons)

## Getting started

```bash
cd dashboard
npm install
cp .env.example .env      # then edit VITE_API_BASE_URL if needed
npm run dev
```

Open the URL Vite prints (default http://localhost:5173). You should see the
"Dashboard initialized" screen with the wired-library checklist.

## Scripts

| Command           | Purpose                              |
| ----------------- | ------------------------------------ |
| `npm run dev`     | Start the Vite dev server            |
| `npm run build`   | Type-check and build for production   |
| `npm run preview` | Preview the production build          |
| `npm run lint`    | Run ESLint                            |

## Environment

`VITE_API_BASE_URL` — base URL of the InfraGuard server API (default
`http://localhost:8443`). Read it through `src/config/env.ts`, not directly.

## Folder structure

```
dashboard/
├── index.html
├── vite.config.ts            # React plugin + '@' -> ./src alias
├── tsconfig*.json            # referenced project configs
├── eslint.config.js
├── .env.example
├── public/
└── src/
    ├── main.tsx              # entry: renders <AppProviders />
    ├── app/
    │   ├── providers/        # AppProviders, QueryProvider, ThemeProvider
    │   ├── router/           # React Router config
    │   └── theme/            # MUI theme
    ├── lib/
    │   └── api/              # axios instance + query client
    ├── stores/               # Zustand stores
    ├── components/           # shared components + layout shell
    ├── hooks/                # shared hooks
    ├── config/               # typed env access
    └── types/                # shared TypeScript types
```

## Notes

- Import from `@/...` (e.g. `@/lib/api/axios`) instead of long relative paths.
- The `server` and `agent` modules are untouched by this project.
