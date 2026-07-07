import axios from 'axios'

import { env } from '@/config/env'

/**
 * Shared Axios instance for all API calls.
 * A single place to configure base URL, timeouts, and interceptors.
 */
export const apiClient = axios.create({
  baseURL: env.apiBaseUrl,
  timeout: 15000,
  headers: {
    'Content-Type': 'application/json',
  },
})

// Request interceptor: a hook to attach auth headers later.
apiClient.interceptors.request.use((config) => {
  // Example (wired later): const token = useAuthStore.getState().token
  // if (token) config.headers.Authorization = `Bearer ${token}`
  return config
})

// Response interceptor: unwrap errors into a consistent shape.
apiClient.interceptors.response.use(
  (response) => response,
  (error) => {
    // Central place for logging / global error handling.
    return Promise.reject(error)
  },
)
