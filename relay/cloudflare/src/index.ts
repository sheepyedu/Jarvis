import { edgeFetch } from './edge.mjs'
export { Room } from './room'

export interface Env {
  ROOMS: DurableObjectNamespace
  RELAY_ACCESS_TOKEN?: string
  APNS_MODE?: 'apns' | 'mock' | 'queue'
  APNS_KEY_PEM?: string
  APNS_KEY_ID?: string
  APNS_TEAM_ID?: string
  APNS_BUNDLE_ID?: string
}

export default {
  fetch(request: Request, env: Env): Promise<Response> {
    return edgeFetch(request, env)
  },
} satisfies ExportedHandler<Env>
