import { useEffect, useRef, useState } from 'react'
import { api, resolveMediaUrl, uploadFile } from '../../shared/api'
import { ErrorState, Loading } from '../../shared/ui'

const allowed = ['image/jpeg', 'image/png', 'image/webp']
const maxBytes = 5 * 1024 * 1024

export default function ProviderStoreSettings({ token, onClose }) {
  const [provider, setProvider] = useState(null)
  const [form, setForm] = useState({ addressLine1: '', ward: '', district: '', province: '' })
  const [loading, setLoading] = useState(true), [saving, setSaving] = useState(false), [uploading, setUploading] = useState(false)
  const [progress, setProgress] = useState(0), [dragging, setDragging] = useState(false), [imageFailed, setImageFailed] = useState(false)
  const [coverVersion, setCoverVersion] = useState(0), [error, setError] = useState(''), [success, setSuccess] = useState('')
  const inputRef = useRef(null)

  const load = async () => {
    setLoading(true)
    try {
      const value = await api('/provider/me', {}, token)
      setProvider(value)
      setForm({ addressLine1: value.address_line1 || value.addressLine1 || '', ward: value.ward || '', district: value.district || '', province: value.province || '' })
      setImageFailed(false)
      setError('')
    } catch (requestError) { setError(requestError.message) } finally { setLoading(false) }
  }
  useEffect(() => { load() }, [token])

  async function save(event) {
    event.preventDefault()
    if (!form.addressLine1 || !form.province) return setError('Vui lòng nhập địa chỉ chi tiết và tỉnh/thành.')
    setSaving(true)
    try { await api('/provider/me', { method: 'PUT', body: JSON.stringify(form) }, token); setSuccess('Đã lưu địa chỉ hoạt động.'); await load() }
    catch (requestError) { setError(requestError.message) } finally { setSaving(false) }
  }

  async function choose(file) {
    if (!file || uploading) return
    if (!allowed.includes(file.type)) return setError('Chỉ chấp nhận ảnh JPEG, PNG hoặc WebP.')
    if (file.size > maxBytes) return setError('Ảnh vượt quá 5 MiB. Vui lòng chọn ảnh nhỏ hơn.')
    setUploading(true); setProgress(0); setError('')
    try {
      const result = await uploadFile('/provider/me/cover', file, token, setProgress)
      const rawUrl = result.coverImageUrl || result.cover_image_url
      if (!resolveMediaUrl(rawUrl)) throw new Error('Máy chủ trả về đường dẫn ảnh không hợp lệ.')
      setProvider(current => ({ ...current, cover_image_url: rawUrl, coverImageUrl: rawUrl }))
      setCoverVersion(Date.now())
      setImageFailed(false)
      setSuccess('Đã cập nhật ảnh nền cơ sở.')
      await load()
    } catch (requestError) { setError(requestError.message || 'Không thể tải ảnh lên. Vui lòng thử lại.') } finally { setUploading(false) }
  }

  async function remove() {
    if (!provider?.cover_image_url && !provider?.coverImageUrl) return
    if (!window.confirm('Xóa ảnh nền cơ sở? Customer sẽ thấy ảnh fallback PawCare.')) return
    setUploading(true); setError('')
    try {
      await api('/provider/me/cover', { method: 'DELETE' }, token)
      setProvider(current => ({ ...current, cover_image_url: null, coverImageUrl: null }))
      setImageFailed(false); setSuccess('Đã xóa ảnh nền cơ sở.')
    } catch (requestError) { setError(requestError.message) } finally { setUploading(false) }
  }

  if (loading) return <Loading />
  const rawCover = provider?.coverImageUrl || provider?.cover_image_url
  const cover = imageFailed ? null : resolveMediaUrl(rawCover, coverVersion)
  const geocode = provider?.geocode_status || provider?.geocodeStatus
  const locationText = !form.addressLine1 ? 'Cần cập nhật địa chỉ' : geocode === 'SUCCESS' ? 'Đã geocode thành công' : geocode === 'PENDING' ? 'Đang geocode địa chỉ' : 'Chưa xác định được vị trí'

  return <form onSubmit={save} className="provider-store-settings">
    {error && <ErrorState error={error} retry={load} />}{success && <div className="success-banner">✓ {success}</div>}
    <section className="store-settings-section"><div><h4>Địa chỉ hoạt động</h4><p>Khoảng cách và thứ tự “Gần tôi” do backend quyết định.</p></div><div className="form-grid"><div className="form-group form-full"><label className="form-label" htmlFor="address-line1">Địa chỉ chi tiết</label><input id="address-line1" className="form-input" value={form.addressLine1} onChange={event => setForm({ ...form, addressLine1: event.target.value })} required /></div><div className="form-group"><label className="form-label" htmlFor="ward">Phường / xã</label><input id="ward" className="form-input" value={form.ward} onChange={event => setForm({ ...form, ward: event.target.value })} /></div><div className="form-group"><label className="form-label" htmlFor="district">Quận / huyện</label><input id="district" className="form-input" value={form.district} onChange={event => setForm({ ...form, district: event.target.value })} /></div><div className="form-group form-full"><label className="form-label" htmlFor="province">Tỉnh / thành</label><input id="province" className="form-input" value={form.province} onChange={event => setForm({ ...form, province: event.target.value })} required /></div></div><div className={`location-status ${geocode === 'SUCCESS' ? 'success' : 'warning'}`}><b>Vị trí: {locationText}</b><span>{geocode === 'SUCCESS' ? 'Backend đã xác định vị trí hoạt động.' : 'Backend sẽ cập nhật vị trí sau khi địa chỉ được lưu.'}</span></div></section>
    <section className="store-settings-section"><div><h4>Ảnh nền cơ sở</h4><p>JPEG, PNG hoặc WebP, tối đa 5 MiB. Ảnh không có sẽ dùng fallback trên Customer Mobile.</p></div><input ref={inputRef} className="cover-file-input" type="file" accept="image/jpeg,image/png,image/webp" onChange={event => choose(event.target.files?.[0])} /><div className={`cover-preview ${dragging ? 'is-dragging' : ''}`} role="button" tabIndex="0" aria-label="Chọn ảnh nền cơ sở" onClick={() => !uploading && inputRef.current?.click()} onKeyDown={event => { if (event.key === 'Enter' || event.key === ' ') inputRef.current?.click() }} onDragOver={event => { event.preventDefault(); setDragging(true) }} onDragLeave={() => setDragging(false)} onDrop={event => { event.preventDefault(); setDragging(false); choose(event.dataTransfer.files?.[0]) }}>{cover ? <img src={cover} alt="Ảnh nền cơ sở" onError={() => setImageFailed(true)} /> : <><strong>{rawCover ? 'Không thể tải ảnh nền' : 'Kéo thả ảnh vào đây'}</strong><span>{rawCover ? 'Hãy thử thay ảnh khác.' : 'hoặc bấm để chọn ảnh'}</span></>}{uploading && <div className="cover-uploading">Đang tải ảnh… {progress}%</div>}</div><div className="cover-actions"><button type="button" className="btn-secondary" disabled={uploading} onClick={() => inputRef.current?.click()}>{rawCover ? 'Thay ảnh' : 'Tải ảnh lên'}</button>{rawCover && <button type="button" className="btn-danger" disabled={uploading} onClick={remove}>Xóa ảnh</button>}</div></section>
    <div className="modal-actions"><button type="button" className="btn-secondary" disabled={saving || uploading} onClick={onClose}>Đóng</button><button className="btn-primary" disabled={saving || uploading}>{saving ? 'Đang lưu…' : 'Lưu địa chỉ'}</button></div>
  </form>
}
