import { describe, expect, it } from 'vitest'
import { resolveMediaUrl } from './api'

describe('resolveMediaUrl', () => {
  const api = 'https://api.pawcare.test/api/v1'

  it('resolves a public API path through the API origin once', () => {
    expect(resolveMediaUrl('/api/v1/media/provider-covers/cover.webp', null, api, 'https://portal.pawcare.test'))
      .toBe('https://api.pawcare.test/api/v1/media/provider-covers/cover.webp')
  })

  it('keeps an absolute URL and safely versions a just-replaced cover', () => {
    expect(resolveMediaUrl('https://cdn.pawcare.test/cover.png', 42, api, 'https://portal.pawcare.test'))
      .toBe('https://cdn.pawcare.test/cover.png?v=42')
  })

  it('returns null for absent media', () => {
    expect(resolveMediaUrl(null, null, api, 'https://portal.pawcare.test')).toBeNull()
    expect(resolveMediaUrl('  ', null, api, 'https://portal.pawcare.test')).toBeNull()
  })
})
