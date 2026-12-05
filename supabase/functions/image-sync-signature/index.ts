import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers':
    'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
  'Content-Type': 'application/json',
  'Cache-Control': 'no-store',
}

function jsonResponse(body: Record<string, unknown>, status: number) {
  return new Response(JSON.stringify(body), { status, headers: corsHeaders })
}

function requiredSecret(name: string): string {
  const value = Deno.env.get(name)?.trim()
  if (!value) throw new Error(`Missing Edge Function secret: ${name}`)
  return value
}

async function signCloudinaryParameters(
  parameters: Record<string, string>,
  apiSecret: string,
): Promise<string> {
  const canonical = Object.entries(parameters)
    .sort(([left], [right]) => left.localeCompare(right))
    .map(([key, value]) => `${key}=${value}`)
    .join('&')
  const digest = await crypto.subtle.digest(
    'SHA-1',
    new TextEncoder().encode(`${canonical}${apiSecret}`),
  )
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, '0'))
    .join('')
}

serve(async (request: Request) => {
  if (request.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders })
  }
  if (request.method !== 'POST') {
    return jsonResponse({ error: 'Method not allowed' }, 405)
  }

  const authorization = request.headers.get('Authorization') ?? ''
  const bearerMatch = authorization.match(/^Bearer\s+([^\s]+)$/i)
  if (!bearerMatch) return jsonResponse({ error: 'Unauthorized' }, 401)

  let body: Record<string, unknown>
  try {
    const parsed: unknown = await request.json()
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) {
      return jsonResponse({ error: 'Invalid request body' }, 400)
    }
    body = parsed as Record<string, unknown>
  } catch {
    return jsonResponse({ error: 'Invalid request body' }, 400)
  }

  const recordType = typeof body.recordType === 'string'
    ? body.recordType.trim()
    : ''
  const syncId = typeof body.syncId === 'string' ? body.syncId.trim() : ''
  const requestedFolder =
    typeof body.folder === 'string' ? body.folder.trim() : ''
  const publicId =
    typeof body.publicId === 'string' ? body.publicId.trim() : ''
  if (recordType !== 'customers') {
    return jsonResponse({ error: 'Unsupported record type' }, 400)
  }
  if (!syncId || syncId.length > 200) {
    return jsonResponse({ error: 'A valid customer sync ID is required' }, 400)
  }
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(publicId)) {
    return jsonResponse({ error: 'A valid image public ID is required' }, 400)
  }

  try {
    const supabaseUrl = requiredSecret('SUPABASE_URL')
    const supabaseAnonKey = requiredSecret('SUPABASE_ANON_KEY')
    const serviceRoleKey = requiredSecret('SUPABASE_SERVICE_ROLE_KEY')
    const apiKey = requiredSecret('CLOUDINARY_API_KEY')
    const apiSecret = requiredSecret('CLOUDINARY_API_SECRET')

    const authClient = createClient(supabaseUrl, supabaseAnonKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    })
    const { data: authData, error: authError } = await authClient.auth.getUser(
      bearerMatch[1],
    )
    if (authError || !authData.user) {
      return jsonResponse({ error: 'Unauthorized' }, 401)
    }

    const adminClient = createClient(supabaseUrl, serviceRoleKey, {
      auth: { autoRefreshToken: false, persistSession: false },
    })
    const { data: profile, error: profileError } = await adminClient
      .from('profiles')
      .select('factory_id, status')
      .eq('id', authData.user.id)
      .maybeSingle()
    if (profileError) throw profileError
    const factoryId = typeof profile?.factory_id === 'string'
      ? profile.factory_id.trim()
      : ''
    if (!profile || profile.status !== 'active' || !factoryId) {
      return jsonResponse({ error: 'An active factory profile is required' }, 403)
    }
    if (!/^[A-Za-z0-9_-]{1,80}$/.test(factoryId)) {
      return jsonResponse({ error: 'Invalid factory association' }, 403)
    }

    const { data: customer, error: customerError } = await adminClient
      .from('customers')
      .select('sync_id')
      .eq('sync_id', syncId)
      .eq('factory_id', factoryId)
      .maybeSingle()
    if (customerError) throw customerError
    if (!customer) {
      return jsonResponse({ error: 'Customer not found for this factory' }, 403)
    }

    const folder = `assets/folders/home/smart_sheet/${factoryId}`
    if (requestedFolder !== folder) {
      return jsonResponse({ error: 'Invalid factory asset folder' }, 403)
    }
    const timestamp = Math.floor(Date.now() / 1000).toString()
    // The client persists this UUID before upload, so overwrite targets its retry path.
    const overwrite = 'true'
    const signature = await signCloudinaryParameters(
      { folder, public_id: publicId, timestamp, overwrite },
      apiSecret,
    )

    return jsonResponse({
      api_key: apiKey,
      timestamp,
      folder,
      public_id: publicId,
      signature,
      overwrite,
      expiresAt: new Date(Date.now() + 5 * 60 * 1000).toISOString(),
    }, 200)
  } catch (error) {
    console.error('Image upload signature request failed:', error)
    return jsonResponse({ error: 'Unable to authorize image upload' }, 500)
  }
})
