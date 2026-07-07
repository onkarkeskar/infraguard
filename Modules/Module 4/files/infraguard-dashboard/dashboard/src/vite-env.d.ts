/// <reference types="vite/client" />

interface ImportMetaEnv {
  /** Base URL of the InfraGuard server API. */
  readonly VITE_API_BASE_URL: string
}

interface ImportMeta {
  readonly env: ImportMetaEnv
}
