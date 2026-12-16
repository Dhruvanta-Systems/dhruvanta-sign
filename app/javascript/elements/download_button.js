import { target, targetable } from '@github/catalyst/lib/targetable'
import { downloadUrlAsFile, fetchVerifiedBlob, triggerBlobDownload } from '../utils/download_blob'

export default targetable(class extends HTMLElement {
  static [target.static] = ['defaultButton', 'loadingButton']

  connectedCallback () {
    this.addEventListener('click', () => this.downloadFiles())
    this.addEventListener('keydown', (e) => {
      if (e.key === 'Enter' || e.key === ' ') {
        e.preventDefault()
        this.downloadFiles()
      }
    })
  }

  toggleState () {
    this.defaultButton?.classList?.toggle('hidden')
    this.loadingButton?.classList?.toggle('hidden')
  }

  downloadFiles () {
    if (!this.dataset.src) return

    const download = window.webkit?.messageHandlers?.download

    if (download) {
      this.toggleState()

      document.addEventListener('native:download-end', () => this.toggleState(), { once: true })

      return download.postMessage({ src: this.dataset.src })
    }

    this.toggleState()

    fetch(this.dataset.src).then(async (response) => {
      if (response.ok) {
        const urls = await response.json()
        const isMobileSafariIos = 'ontouchstart' in window && navigator.maxTouchPoints > 0 && /AppleWebKit/i.test(navigator.userAgent)
        const isSafariIos = isMobileSafariIos || /iPhone|iPad|iPod/i.test(navigator.userAgent)

        if (isSafariIos && urls.length > 1) {
          this.downloadSafariIos(urls)
        } else {
          this.downloadUrls(urls)
        }
      } else {
        alert('Failed to download files')
      }
    })
  }

  downloadUrls (urls) {
    const fileRequests = urls.map((url) => {
      return () => downloadUrlAsFile(url)
    })

    fileRequests.reduce(
      (prevPromise, request) => prevPromise.then(() => request()),
      Promise.resolve()
    ).catch((err) => {
      alert(err?.message || 'Failed to download files')
    }).finally(() => {
      this.toggleState()
    })
  }

  downloadSafariIos (urls) {
    const fileRequests = urls.map((url) => {
      return fetchVerifiedBlob(url, { forceOctetStream: true })
    })

    Promise.all(fileRequests).then((files) => {
      files.forEach(({ blob, filename }, index) => {
        setTimeout(() => {
          triggerBlobDownload(blob, filename)
        }, index * 50)
      })
    }).catch((err) => {
      alert(err?.message || 'Failed to download files')
    }).finally(() => {
      this.toggleState()
    })
  }
})
