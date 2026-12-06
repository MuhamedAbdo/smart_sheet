import { serve } from 'https://deno.land/std@0.168.0/http/server.ts'
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2'

const CLOUDINARY_CLOUD_NAME = 'f0yihpiy'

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

// Derives the Cloudinary public_id (folder + UUID, no extension) that a stored
// customer image URL points to, but only when the URL is a Smart Sheet asset
// inside the authenticated factory folder. Supports both the new
// assets/folders/home/smart_sheet/<factoryId>/<UUID>.webp format and the
// legacy smart_sheet/<factoryId>/<...> format. Returns null otherwise.
function publicIdFromCustomerUrl(
  value: unknown,
  expectedFactoryId: string,
): string | null {
  if (typeof value !== 'string') return null
  const clean = value.split('?')[0].split('#')[0]
  // Try new format first: assets/folders/home/smart_sheet/<factoryId>/<UUID>.webp
  const newMatch = clean.match(
    /^https:\/\/res\.cloudinary\.com\/f0yihpiy\/image\/upload\/(?:v[0-9]+\/)?assets\/folders\/home\/smart_sheet\/([^/]+)\/([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.webp$/i,
  )
  if (newMatch) {
    if (newMatch[1] !== expectedFactoryId) return null
    return `assets/folders/home/smart_sheet/${newMatch[1]}/${newMatch[2]}`
  }
  // Try legacy format: smart_sheet/<factoryId>/<rest>.<ext>
  const legacyMatch = clean.match(
    /^https:\/\/res\.cloudinary\.com\/f0yihpiy\/image\/upload\/(?:v[0-9]+\/)?smart_sheet\/([^/]+)\/(.+)$/i,
  )
  if (!legacyMatch) return null
  const legacyFactoryId = legacyMatch[1]
  if (legacyFactoryId !== expectedFactoryId) return null
  const rest = legacyMatch[2]
  const lastSlash = rest.lastIndexOf('/')
  const fileName = lastSlash === -1 ? rest : rest.slice(lastSlash + 1)
  if (!/\.webp$/i.test(fileName)) return null
  const nameWithoutExt = fileName.slice(0, fileName.length - 5)
  const prefix = lastSlash === -1 ? '' : rest.slice(0, lastSlash + 1)
  return `smart_sheet/${legacyFactoryId}/${prefix}${nameWithoutExt}`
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

  const syncId = typeof body.syncId === 'string' ? body.syncId.trim() : ''
  const publicId =
    typeof body.publicId === 'string' ? body.publicId.trim() : ''
  if (!syncId || syncId.length > 200) {
    return jsonResponse({ error: 'A valid customer sync ID is required' }, 400)
  }
  // The full public ID must be folder/UUID (new format) or
  // smart_sheet/<factoryId>/<rest> (legacy format), with no extension.
  if (
    !publicId ||
    publicId.length > 512 ||
    publicId.endsWith('.webp') ||
    !(
      /^assets\/folders\/home\/smart_sheet\/[^/]+\/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(
        publicId,
      ) ||
      /^smart_sheet\/[^/]+\/.+$/.test(publicId)
    )
  ) {
    return jsonResponse({ error: 'A valid Cloudinary public ID is required' }, 400)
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

    // Derive factory ownership from the authenticated user's profile only.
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

    // Validate the public ID belongs to the authenticated factory (new or legacy format).
    const newExpectedFolder = `assets/folders/home/smart_sheet/${factoryId}/`
    const legacyPrefix = `smart_sheet/${factoryId}/`
    if (
      !publicId.startsWith(newExpectedFolder) &&
      !publicId.startsWith(legacyPrefix)
    ) {
      return jsonResponse({ error: 'Public ID is outside the factory folder' }, 403)
    }

    // The customer must belong to the authenticated factory.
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

    // A recorded cancellation (tombstone) must exist for this asset.
    const { data: cancellation, error: cancellationError } = await adminClient
      .from('customer_image_cancellations')
      .select('cloudinary_public_id')
      .eq('factory_id', factoryId)
      .eq('customer_sync_id', syncId)
      .eq('cloudinary_public_id', publicId)
      .maybeSingle()
    if (cancellationError) throw cancellationError
    if (!cancellation) {
      return jsonResponse({ error: 'No cancellation record for this image' }, 409)
    }

    // Refuse to delete while any customer record still references the asset.
    const { data: customers, error: customersError } = await adminClient
      .from('customers')
      .select('image_paths')
      .eq('factory_id', factoryId)
    if (customersError) throw customersError
    for (const record of customers ?? []) {
      const paths = Array.isArray(record.image_paths)
        ? record.image_paths
        : []
      for (const path of paths) {
        if (publicIdFromCustomerUrl(path, factoryId) === publicId) {
          return jsonResponse(
            { error: 'Image is still referenced by a customer record' },
            409,
          )
        }
      }
    }

    const timestamp = Math.floor(Date.now() / 1000).toString()
    const signature = await signCloudinaryParameters(
      { public_id: publicId, timestamp },
      apiSecret,
    )

    const destroyResponse = await fetch(
      `https://api.cloudinary.com/v1_1/${CLOUDINARY_CLOUD_NAME}/image/destroy`,
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
        body: new URLSearchParams({
          public_id: publicId,
          timestamp,
          api_key: apiKey,
          signature,
        }).toString(),
      },
    )

    if (!destroyResponse.ok) {
      console.error(
        'Cloudinary destroy failed with status',
        destroyResponse.status,
      )
      return jsonResponse({ error: 'Cloudinary deletion failed' }, 502)
    }

    const result = await destroyResponse.json().catch(() => ({}))
    const cloudinaryResult =
      typeof result?.result === 'string' ? result.result : 'unknown'
    // "not found" means the asset is already gone: idempotent success.
    if (cloudinaryResult === 'not found') {
      return jsonResponse({ result: 'not found' }, 200)
    }
    if (cloudinaryResult !== 'ok' && cloudinaryResult !== 'success') {
      console.error('Unexpected Cloudinary destroy result:', cloudinaryResult)
      return jsonResponse({ error: 'Cloudinary deletion failed' }, 502)
    }

    return jsonResponse({ result: cloudinaryResult }, 200)
  } catch (error) {
    console.error('Cloudinary image deletion request failed:', error)
    return jsonResponse({ error: 'Unable to delete image' }, 500)
  }
})