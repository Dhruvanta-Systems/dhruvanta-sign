const REVOKE_DELAY_MS = 60_000

export function parseDownloadFilename (url, resp) {
  const disposition = resp?.headers?.get?.('content-disposition') || ''
  const utf8Match = disposition.match(/filename\*=UTF-8''([^;\s]+)/i)
  if (utf8Match?.[1]) return decodeURIComponent(utf8Match[1])

  const asciiMatch = disposition.match(/filename="?([^";]+)"?/i)
  if (asciiMatch?.[1]) return asciiMatch[1]

  return decodeURI(url.split('?')[0].split('/').pop() || 'document.pdf')
}

export async function fetchVerifiedBlob (url, { forceOctetStream = false } = {}) {
  const resp = await fetch(url, { credentials: 'same-origin' })
  if (!resp.ok) {
    throw new Error(`Failed to download file (${resp.status})`)
  }

  const blob = await resp.blob()
  if (!blob.size) {
    throw new Error('Downloaded file is empty')
  }

  const filename = parseDownloadFilename(url, resp)
  const contentType = (resp.headers?.get?.('content-type') || blob.type || '').toLowerCase()
  if (filename.toLowerCase().endsWith('.pdf') || contentType.includes('application/pdf')) {
    const header = await blob.slice(0, 5).text()
    if (header !== '%PDF-') {
      throw new Error('Downloaded PDF payload was invalid')
    }
  }

  const finalBlob = forceOctetStream
    ? blob.slice(0, blob.size, 'application/octet-stream')
    : blob

  return { blob: finalBlob, filename }
}

export function triggerBlobDownload (blob, filename) {
  const blobUrl = URL.createObjectURL(blob)
  const link = document.createElement('a')

  link.href = blobUrl
  link.setAttribute('download', filename)
  link.style.display = 'none'
  document.body.appendChild(link)
  link.click()
  link.remove()

  setTimeout(() => URL.revokeObjectURL(blobUrl), REVOKE_DELAY_MS)
}

export async function downloadUrlAsFile (url, options = {}) {
  const { blob, filename } = await fetchVerifiedBlob(url, options)
  triggerBlobDownload(blob, filename)
}
