import { useEffect, useRef, useState } from 'react'
import { dateTime } from '../../shared/format'
import { Badge, Empty, ErrorState, Loading, Modal } from '../../shared/ui'
import { Icons } from '../../shared/icons'
import {
  MAX_DISPUTE_CONTENT_LENGTH,
  MAX_DISPUTE_FILES,
  disputeStatusMeta,
  fetchBookingDispute,
  fetchDisputeAttachmentFile,
  fetchDisputeDetail,
  formatByteSize,
  newDisputeClientMessageId,
  normalizeDisputeForProvider,
  prepareDisputeAttachments,
  submitDisputeMessage,
  validateDisputeMessageDraft,
} from './disputeModel'

export default function DisputeCorrespondenceModal({
  isOpen = true,
  token,
  booking,
  complaintId: initialComplaintId = null,
  initialDispute = null,
  onClose,
  onBackToBooking,
  onDisputeLoaded,
}) {
  const [dispute, setDispute] = useState(() =>
    initialDispute ? normalizeDisputeForProvider(initialDispute) : null
  )
  const [loading, setLoading] = useState(!initialDispute)
  const [refreshing, setRefreshing] = useState(false)
  const [accessState, setAccessState] = useState('ok') // 'ok' | 'not_found' | 'forbidden' | 'error'
  const [loadError, setLoadError] = useState('')

  // Composer state
  const [content, setContent] = useState('')
  const [attachments, setAttachments] = useState([])
  const [dragging, setDragging] = useState(false)
  const [encodingFiles, setEncodingFiles] = useState(false)
  const [fileError, setFileError] = useState('')

  // Submission, progress, anti-duplicate, and retry state
  const [sending, setSending] = useState(false)
  const [uploadProgress, setUploadProgress] = useState(0)
  const [sendError, setSendError] = useState('')
  const [serverResult, setServerResult] = useState(null)
  const [pendingRetry, setPendingRetry] = useState(null)

  // Attachment preview / download state
  const [busyAttachmentId, setBusyAttachmentId] = useState(null)
  const [attachmentError, setAttachmentError] = useState('')
  const [previewItem, setPreviewItem] = useState(null) // { url, filename, contentType }

  const fileInputRef = useRef(null)
  const sendingLockRef = useRef(false)
  const previewUrlRef = useRef('')

  const revokePreviewUrl = () => {
    if (previewUrlRef.current && typeof URL !== 'undefined' && URL.revokeObjectURL) {
      URL.revokeObjectURL(previewUrlRef.current)
      previewUrlRef.current = ''
    }
  }

  useEffect(() => {
    return () => {
      revokePreviewUrl()
    }
  }, [])

  const bookingId = booking?.id ?? dispute?.bookingId ?? null
  const activeComplaintId = dispute?.id ?? initialComplaintId ?? null

  const loadDispute = async ({ manual = false } = {}) => {
    if (!token || (!bookingId && !activeComplaintId)) return
    if (manual) setRefreshing(true)
    else setLoading(true)

    try {
      const loaded = activeComplaintId
        ? await fetchDisputeDetail(activeComplaintId, token)
        : await fetchBookingDispute(bookingId, token)
      setDispute(loaded)
      setAccessState('ok')
      setLoadError('')
      onDisputeLoaded?.(loaded)
    } catch (error) {
      if (error?.status === 404) {
        setDispute(null)
        setAccessState('not_found')
        setLoadError('')
        onDisputeLoaded?.(null, 'not_found')
      } else if (error?.status === 403) {
        setDispute(null)
        setAccessState('forbidden')
        setLoadError(error.message || 'Bạn không có quyền xem hồ sơ tranh chấp này.')
        onDisputeLoaded?.(null, 'forbidden')
      } else {
        setAccessState('error')
        setLoadError(error?.message || 'Không thể tải hồ sơ tranh chấp. Vui lòng thử lại.')
      }
    } finally {
      setLoading(false)
      setRefreshing(false)
    }
  }

  useEffect(() => {
    if (!isOpen) return
    if (initialDispute) {
      const normalized = normalizeDisputeForProvider(initialDispute)
      setDispute(normalized)
      setAccessState('ok')
      setLoading(false)
      // Refresh silently to ensure latest messages & responseStates
      fetchDisputeDetail(normalized.id, token)
        .then(fresh => {
          setDispute(fresh)
          onDisputeLoaded?.(fresh)
        })
        .catch(() => {})
      return
    }
    loadDispute()
  }, [isOpen, token, bookingId, initialComplaintId])

  const handleContentChange = value => {
    setContent(value)
    setSendError('')
    // Editing text invalidates previous clientMessageId so modified payload gets a fresh key
    if (pendingRetry) setPendingRetry(null)
  }

  const handleSelectFiles = async fileList => {
    if (!fileList || fileList.length === 0 || sending || encodingFiles) return
    setEncodingFiles(true)
    setFileError('')
    setSendError('')
    if (pendingRetry) setPendingRetry(null)

    try {
      const { prepared, errors } = await prepareDisputeAttachments(fileList, {
        existingCount: attachments.length,
      })
      if (errors.length > 0) {
        setFileError(errors.join(' '))
      }
      if (prepared.length > 0) {
        setAttachments(prev => [...prev, ...prepared].slice(0, MAX_DISPUTE_FILES))
      }
    } finally {
      setEncodingFiles(false)
      if (fileInputRef.current) fileInputRef.current.value = ''
    }
  }

  const removeSelectedFile = localId => {
    if (sending) return
    setAttachments(prev => prev.filter(item => item.localId !== localId))
    setFileError('')
    if (pendingRetry) setPendingRetry(null)
  }

  const handleSend = async (e, retryPayload = null) => {
    if (e?.preventDefault) e.preventDefault()
    if (sendingLockRef.current || sending || !dispute?.id) return

    const draftContent = retryPayload ? retryPayload.content : content
    const draftAttachments = retryPayload ? retryPayload.attachments : attachments

    const validationErr = validateDisputeMessageDraft(draftContent, draftAttachments)
    if (validationErr) {
      setSendError(validationErr)
      return
    }

    const clientMessageId =
      retryPayload?.clientMessageId ||
      pendingRetry?.clientMessageId ||
      newDisputeClientMessageId(dispute.id)

    const submission = {
      clientMessageId,
      content: draftContent.trim(),
      attachments: draftAttachments,
    }

    sendingLockRef.current = true
    setSending(true)
    setUploadProgress(5)
    setSendError('')
    setServerResult(null)
    setPendingRetry(submission)

    try {
      const res = await submitDisputeMessage(dispute.id, submission, token, {
        onProgress: pct => setUploadProgress(Math.max(5, pct)),
      })
      const ids = Array.isArray(res?.ids) ? res.ids : []
      const idempotent = Boolean(res?.idempotent)

      setContent('')
      setAttachments([])
      setFileError('')
      setPendingRetry(null)
      setUploadProgress(100)
      setServerResult({
        ids,
        idempotent,
        message: idempotent
          ? `Giải trình đã được hệ thống ghi nhận trước đó, không tạo bản ghi trùng${
              ids.length ? ` (Mã bản ghi #${ids.join(', #')})` : ''
            }.`
          : `Đã gửi giải trình và bằng chứng cho Admin thành công${
              ids.length ? ` (Mã bản ghi #${ids.join(', #')})` : ''
            }.`,
      })

      await loadDispute({ manual: true })
    } catch (error) {
      setSendError(error?.message || 'Không thể gửi giải trình. Bạn có thể bấm "Thử lại gửi" mà không lo trùng tin.')
      if (error?.status === 409) {
        // Reload in case the dispute was closed concurrently
        loadDispute({ manual: true }).catch(() => {})
      }
    } finally {
      sendingLockRef.current = false
      setSending(false)
    }
  }

  const handleAttachmentAction = async (attachment, mode = 'download') => {
    if (!attachment?.id || busyAttachmentId) return
    setBusyAttachmentId(attachment.id)
    setAttachmentError('')

    try {
      const { blob, contentType, filename } = await fetchDisputeAttachmentFile(
        attachment.id,
        token
      )
      const resolvedName = filename || attachment.filename || `bang-chung-${attachment.id}`
      const resolvedType = contentType || attachment.mediaType || 'application/octet-stream'

      if (mode === 'preview' && typeof URL !== 'undefined' && URL.createObjectURL) {
        revokePreviewUrl()
        const url = URL.createObjectURL(blob)
        previewUrlRef.current = url
        setPreviewItem({
          url,
          filename: resolvedName,
          contentType: resolvedType,
        })
        return
      }

      if (typeof URL !== 'undefined' && URL.createObjectURL && typeof document !== 'undefined') {
        const downloadUrl = URL.createObjectURL(blob)
        const link = document.createElement('a')
        link.href = downloadUrl
        link.download = resolvedName
        link.rel = 'noopener'
        document.body.appendChild(link)
        link.click()
        document.body.removeChild(link)
        setTimeout(() => URL.revokeObjectURL(downloadUrl), 1000)
      }
    } catch (error) {
      if (error?.status === 403) {
        setAttachmentError('Bạn không có quyền truy cập tệp bằng chứng này.')
      } else if (error?.status === 404) {
        setAttachmentError('Tệp bằng chứng không tồn tại hoặc đã bị gỡ.')
      } else {
        setAttachmentError(error?.message || 'Không thể tải tệp bằng chứng. Vui lòng thử lại.')
      }
    } finally {
      setBusyAttachmentId(null)
    }
  }

  const closePreview = () => {
    revokePreviewUrl()
    setPreviewItem(null)
  }

  if (!isOpen) return null

  const statusMeta = dispute ? disputeStatusMeta(dispute.status) : null
  const modalTitle = dispute?.id
    ? `Hồ sơ tranh chấp #${dispute.id}${bookingId ? ` · Booking #${bookingId}` : ''}`
    : bookingId
      ? `Hồ sơ tranh chấp · Booking #${bookingId}`
      : 'Hồ sơ tranh chấp & Giải trình'

  const modalSubtitle = dispute?.createdAt
    ? `Mở hồ sơ lúc ${dateTime(dispute.createdAt)} · Kênh làm việc riêng giữa Cơ sở và Admin`
    : 'Trao đổi giải trình và cung cấp bằng chứng trực tiếp cho Quản trị viên PawCare'

  return (
    <Modal
      isOpen={isOpen}
      title={modalTitle}
      subtitle={modalSubtitle}
      onClose={() => {
        closePreview()
        onClose?.()
      }}
      maxWidth={740}
    >
      <div className="dispute-modal-content">
        {/* Top Navigation & Refresh Bar */}
        <div className="dispute-toolbar">
          <div className="dispute-toolbar-left">
            {onBackToBooking && (
              <button
                type="button"
                className="btn-secondary btn-sm"
                onClick={() => {
                  closePreview()
                  onBackToBooking()
                }}
              >
                <Icons.ArrowLeft size={14} />
                <span>Chi tiết Booking</span>
              </button>
            )}
            {statusMeta && (
              <Badge variant={statusMeta.badgeVariant} dot>
                {statusMeta.label}
              </Badge>
            )}
            {dispute?.awaitingProviderResponse && dispute?.isOpen && (
              <Badge variant="warning" dot>
                Admin chờ bạn phản hồi
              </Badge>
            )}
          </div>

          <button
            type="button"
            className="btn-secondary btn-sm"
            onClick={() => loadDispute({ manual: true })}
            disabled={loading || refreshing || sending}
          >
            <Icons.Refresh size={14} className={refreshing ? 'animate-spin' : ''} />
            <span>{refreshing ? 'Đang tải…' : 'Làm mới'}</span>
          </button>
        </div>

        {/* Privacy Notice */}
        <div className="modal-callout escrow-callout dispute-privacy-callout">
          <div className="callout-header">
            <Icons.Shield size={15} />
            <strong>Kênh trao đổi riêng tư với Quản trị viên (Admin):</strong>
          </div>
          <p className="callout-text">
            Bạn chỉ xem được giải trình, bằng chứng do cơ sở gửi và các phản hồi hoặc yêu cầu mà Admin gửi riêng cho cơ sở.
            Nội dung trao đổi riêng của Khách hàng không hiển thị tại đây.
          </p>
        </div>

        {/* Loading / Access States */}
        {loading ? (
          <Loading message="Đang tải hồ sơ tranh chấp..." />
        ) : accessState === 'not_found' ? (
          <Empty
            icon={<Icons.Shield size={38} className="text-teal" />}
            title="Booking này hiện không có hồ sơ tranh chấp"
            note="Hồ sơ tranh chấp chỉ phát sinh khi Khách hàng gửi khiếu nại trong thời gian chờ xác nhận hoàn tất dịch vụ. Cơ sở không cần gửi giải trình cho đơn này."
          />
        ) : accessState === 'forbidden' ? (
          <div className="dispute-access-denied" role="alert">
            <div className="dispute-denied-icon">
              <Icons.AlertCircle size={28} />
            </div>
            <h4>Không có quyền truy cập hồ sơ</h4>
            <p>{loadError || 'Tài khoản hiện tại không có quyền xem hồ sơ tranh chấp của Booking này.'}</p>
          </div>
        ) : accessState === 'error' ? (
          <ErrorState error={loadError} retry={() => loadDispute({ manual: true })} />
        ) : dispute ? (
          <>
            {/* Admin Request Highlight */}
            {dispute.awaitingProviderResponse && dispute.isOpen && (
              <div className="modal-callout dispute-request-callout" role="status">
                <div className="callout-header">
                  <Icons.AlertCircle size={16} />
                  <strong>Admin đang yêu cầu cơ sở bổ sung giải trình / bằng chứng</strong>
                </div>
                <p className="callout-text">
                  Vui lòng xem yêu cầu mới nhất từ Quản trị viên bên dưới và gửi nội dung giải trình kèm hình ảnh hoặc tài liệu PDF chứng minh thực tế phục vụ.
                </p>
              </div>
            )}

            {/* Closed Read-Only Banner */}
            {dispute.isClosed && (
              <div className="modal-callout note-callout" role="status">
                <div className="callout-header">
                  <Icons.CheckCircle size={15} />
                  <strong>Hồ sơ tranh chấp đã đóng (Chỉ đọc):</strong>
                </div>
                <p className="callout-text">
                  Hồ sơ đang ở trạng thái <strong>{statusMeta?.label}</strong>. Lịch sử trao đổi và bằng chứng được lưu trữ bất biến, không thể gửi thêm tin nhắn hoặc tệp mới.
                </p>
              </div>
            )}

            {/* Server Result Confirmation */}
            {serverResult && (
              <div className="success-alert" role="status" style={{ marginBottom: '14px' }}>
                <Icons.CheckCircle size={18} />
                <span>{serverResult.message}</span>
              </div>
            )}

            {/* Attachment Error */}
            {attachmentError && (
              <div className="error-alert" role="alert" style={{ marginBottom: '14px' }}>
                <div className="error-alert-icon">
                  <Icons.AlertCircle size={18} />
                </div>
                <div className="error-alert-content">{attachmentError}</div>
                <button
                  type="button"
                  className="btn-ghost btn-sm"
                  aria-label="Đóng lỗi tải tệp"
                  onClick={() => setAttachmentError('')}
                >
                  <Icons.Close size={14} />
                </button>
              </div>
            )}

            {/* Inline Attachment Preview Box */}
            {previewItem && (
              <div className="dispute-preview-box">
                <div className="dispute-preview-header">
                  <strong>Xem trước bằng chứng: {previewItem.filename}</strong>
                  <button
                    type="button"
                    className="btn-ghost btn-sm"
                    onClick={closePreview}
                  >
                    <Icons.Close size={14} />
                    <span>Đóng xem trước</span>
                  </button>
                </div>
                <div className="dispute-preview-body">
                  {previewItem.contentType === 'application/pdf' ? (
                    <iframe
                      title={previewItem.filename}
                      src={previewItem.url}
                      className="dispute-pdf-frame"
                    />
                  ) : (
                    <img
                      src={previewItem.url}
                      alt={previewItem.filename}
                      className="dispute-preview-image"
                    />
                  )}
                </div>
              </div>
            )}

            {/* Correspondence Thread */}
            <section className="dispute-thread-section" aria-label="Lịch sử trao đổi với Admin">
              <div className="dispute-section-header">
                <h4>Lịch sử trao đổi &amp; bằng chứng ({dispute.messages.length})</h4>
                <span className="text-muted" style={{ fontSize: '12px' }}>
                  Nhánh làm việc: Cơ sở (Provider) ↔ Admin
                </span>
              </div>

              {dispute.messages.length > 0 ? (
                <div className="dispute-message-list">
                  {dispute.messages.map(msg => {
                    const isAdmin = msg.senderRole === 'ADMIN'
                    const isRequest = isAdmin && msg.messageType === 'REQUEST'
                    return (
                      <article
                        key={msg.id}
                        className={`dispute-message-card ${
                          isRequest
                            ? 'from-admin-request'
                            : isAdmin
                              ? 'from-admin'
                              : 'from-provider'
                        }`}
                      >
                        <div className="dispute-message-meta">
                          <div className="dispute-sender-group">
                            <span
                              className={`dispute-sender-badge ${
                                isAdmin ? 'admin' : 'provider'
                              }`}
                            >
                              {isAdmin ? 'Quản trị viên PawCare (Admin)' : 'Cơ sở của bạn (Provider)'}
                            </span>
                            {isRequest ? (
                              <Badge variant="warning">Yêu cầu bổ sung bằng chứng</Badge>
                            ) : isAdmin ? (
                              <Badge variant="primary">Phản hồi từ Admin</Badge>
                            ) : (
                              <Badge variant="neutral">Giải trình đã gửi</Badge>
                            )}
                          </div>
                          <span className="dispute-message-time">
                            <Icons.Clock size={12} />
                            {dateTime(msg.createdAt)}
                          </span>
                        </div>

                        <p className="dispute-message-body">{msg.content}</p>

                        {msg.attachments.length > 0 && (
                          <div className="dispute-attachments-grid">
                            {msg.attachments.map(att => {
                              const isPdf = att.mediaType === 'application/pdf'
                              const isPreviewable =
                                att.mediaType === 'image/png' ||
                                att.mediaType === 'image/jpeg' ||
                                isPdf
                              const isBusy = busyAttachmentId === att.id
                              return (
                                <div key={att.id} className="dispute-attachment-chip">
                                  <div className="dispute-attachment-info">
                                    <span className="dispute-attachment-icon">
                                      {isPdf ? <Icons.FileText size={16} /> : <Icons.Paperclip size={16} />}
                                    </span>
                                    <div className="dispute-attachment-text">
                                      <strong title={att.filename}>{att.filename}</strong>
                                      <span>
                                        {isPdf ? 'PDF' : att.mediaType === 'image/png' ? 'PNG' : 'JPEG'} ·{' '}
                                        {formatByteSize(att.byteSize)}
                                      </span>
                                    </div>
                                  </div>

                                  <div className="dispute-attachment-actions">
                                    {isPreviewable && (
                                      <button
                                        type="button"
                                        className="btn-ghost btn-sm"
                                        disabled={isBusy}
                                        onClick={() => handleAttachmentAction(att, 'preview')}
                                        title="Xem tệp"
                                      >
                                        <Icons.Eye size={14} />
                                        <span>Xem</span>
                                      </button>
                                    )}
                                    <button
                                      type="button"
                                      className="btn-secondary btn-sm"
                                      disabled={isBusy}
                                      onClick={() => handleAttachmentAction(att, 'download')}
                                      title="Tải tệp xuống"
                                    >
                                      <Icons.Download size={14} />
                                      <span>{isBusy ? 'Đang tải…' : 'Tải về'}</span>
                                    </button>
                                  </div>
                                </div>
                              )
                            })}
                          </div>
                        )}
                      </article>
                    )
                  })}
                </div>
              ) : (
                <div className="dispute-empty-thread">
                  <p>
                    {dispute.isOpen
                      ? 'Chưa có tin nhắn nào trong nhánh làm việc giữa Cơ sở và Admin. Bạn có thể chủ động gửi nội dung giải trình và hình ảnh/tài liệu thực tế bên dưới.'
                      : 'Không có nội dung trao đổi nào được ghi nhận trong hồ sơ này.'}
                  </p>
                </div>
              )}
            </section>

            {/* Submission Composer (Only when Dispute is OPEN or IN_PROGRESS) */}
            {dispute.isOpen && (
              <form className="dispute-composer" onSubmit={e => handleSend(e)}>
                <div className="dispute-section-header">
                  <h4>Gửi giải trình &amp; bằng chứng cho Admin</h4>
                  <span className="dispute-char-counter">
                    {content.trim().length.toLocaleString('vi-VN')} / {MAX_DISPUTE_CONTENT_LENGTH.toLocaleString('vi-VN')} ký tự
                  </span>
                </div>

                {sendError && (
                  <div className="error-alert" role="alert" style={{ marginBottom: '12px' }}>
                    <div className="error-alert-icon">
                      <Icons.AlertCircle size={18} />
                    </div>
                    <div className="error-alert-content">
                      <strong>Gửi chưa thành công:</strong> {sendError}
                    </div>
                    {pendingRetry && (
                      <button
                        type="button"
                        className="error-alert-retry"
                        disabled={sending}
                        onClick={() => handleSend(null, pendingRetry)}
                      >
                        <Icons.Refresh size={14} /> Thử lại gửi
                      </button>
                    )}
                  </div>
                )}

                {fileError && (
                  <div className="error-alert" role="alert" style={{ marginBottom: '12px' }}>
                    <div className="error-alert-icon">
                      <Icons.AlertCircle size={18} />
                    </div>
                    <div className="error-alert-content">{fileError}</div>
                  </div>
                )}

                <div className="form-group">
                  <label className="form-label" htmlFor="dispute-explanation-input">
                    Nội dung giải trình thực tế phục vụ <span style={{ color: 'var(--coral-600)' }}>*</span>
                  </label>
                  <textarea
                    id="dispute-explanation-input"
                    className="form-textarea"
                    rows="4"
                    maxLength={MAX_DISPUTE_CONTENT_LENGTH}
                    placeholder="Trình bày chi tiết quá trình tiếp nhận, chăm sóc thú cưng, thỏa thuận với khách hàng và thông tin đối chiếu..."
                    value={content}
                    onChange={e => handleContentChange(e.target.value)}
                    disabled={sending}
                    required
                  />
                </div>

                {/* File Upload Dropzone & Limits */}
                <div className="dispute-upload-section">
                  <input
                    ref={fileInputRef}
                    type="file"
                    multiple
                    accept="image/png,image/jpeg,application/pdf,.png,.jpg,.jpeg,.pdf"
                    style={{ display: 'none' }}
                    onChange={e => handleSelectFiles(e.target.files)}
                  />

                  <div
                    className={`dispute-dropzone ${dragging ? 'is-dragging' : ''} ${
                      attachments.length >= MAX_DISPUTE_FILES || sending ? 'is-disabled' : ''
                    }`}
                    role="button"
                    tabIndex={attachments.length >= MAX_DISPUTE_FILES || sending ? -1 : 0}
                    onClick={() => {
                      if (!sending && !encodingFiles && attachments.length < MAX_DISPUTE_FILES) {
                        fileInputRef.current?.click()
                      }
                    }}
                    onKeyDown={e => {
                      if (
                        (e.key === 'Enter' || e.key === ' ') &&
                        !sending &&
                        !encodingFiles &&
                        attachments.length < MAX_DISPUTE_FILES
                      ) {
                        e.preventDefault()
                        fileInputRef.current?.click()
                      }
                    }}
                    onDragOver={e => {
                      e.preventDefault()
                      if (!sending && attachments.length < MAX_DISPUTE_FILES) setDragging(true)
                    }}
                    onDragLeave={() => setDragging(false)}
                    onDrop={e => {
                      e.preventDefault()
                      setDragging(false)
                      if (!sending && attachments.length < MAX_DISPUTE_FILES) {
                        handleSelectFiles(e.dataTransfer.files)
                      }
                    }}
                  >
                    <Icons.Paperclip size={18} className="text-teal" />
                    <div className="dispute-dropzone-text">
                      <strong>
                        {encodingFiles
                          ? 'Đang kiểm tra và chuẩn bị tệp...'
                          : attachments.length >= MAX_DISPUTE_FILES
                            ? `Đã chọn tối đa ${MAX_DISPUTE_FILES}/${MAX_DISPUTE_FILES} tệp`
                            : 'Bấm để chọn hoặc kéo thả ảnh / tài liệu bằng chứng'}
                      </strong>
                      <span>
                        Giới hạn: tối đa {MAX_DISPUTE_FILES} tệp/lần gửi · tối đa 2 MiB/tệp · định dạng PNG, JPEG hoặc PDF (ảnh tối đa 25 MP)
                      </span>
                    </div>
                  </div>

                  {attachments.length > 0 && (
                    <div className="dispute-selected-files">
                      {attachments.map(att => (
                        <div key={att.localId} className="dispute-selected-chip">
                          <div className="dispute-attachment-info">
                            <span className="dispute-attachment-icon">
                              {att.mediaType === 'application/pdf' ? (
                                <Icons.FileText size={15} />
                              ) : (
                                <Icons.Paperclip size={15} />
                              )}
                            </span>
                            <div className="dispute-attachment-text">
                              <strong title={att.filename}>{att.filename}</strong>
                              <span>{formatByteSize(att.byteSize)}</span>
                            </div>
                          </div>
                          <button
                            type="button"
                            className="btn-ghost btn-sm"
                            disabled={sending}
                            aria-label={`Xóa tệp ${att.filename}`}
                            onClick={() => removeSelectedFile(att.localId)}
                          >
                            <Icons.Close size={14} />
                          </button>
                        </div>
                      ))}
                    </div>
                  )}
                </div>

                {/* Upload Progress Indicator */}
                {sending && (
                  <div className="dispute-progress-wrap" role="status" aria-live="polite">
                    <div className="dispute-progress-labels">
                      <span>Đang tải giải trình &amp; bằng chứng lên máy chủ…</span>
                      <strong>{uploadProgress}%</strong>
                    </div>
                    <div className="dispute-progress-track">
                      <div
                        className="dispute-progress-fill"
                        style={{ width: `${uploadProgress}%` }}
                      />
                    </div>
                  </div>
                )}

                <div className="dispute-composer-actions">
                  {pendingRetry && !sending && (
                    <button
                      type="button"
                      className="btn-secondary"
                      onClick={() => handleSend(null, pendingRetry)}
                    >
                      <Icons.Refresh size={15} />
                      <span>Thử lại với cùng mã gửi</span>
                    </button>
                  )}
                  <button
                    type="submit"
                    className="btn-primary"
                    disabled={sending || encodingFiles || !content.trim()}
                  >
                    <Icons.Check size={16} />
                    <span>{sending ? 'Đang gửi giải trình…' : 'Gửi giải trình cho Admin'}</span>
                  </button>
                </div>
              </form>
            )}
          </>
        ) : null}

        <div className="modal-actions-footer">
          {onBackToBooking && (
            <button
              type="button"
              className="btn-secondary"
              onClick={() => {
                closePreview()
                onBackToBooking()
              }}
              disabled={sending}
            >
              Quay lại Booking
            </button>
          )}
          <button
            type="button"
            className="btn-secondary"
            onClick={() => {
              closePreview()
              onClose?.()
            }}
            disabled={sending}
          >
            Đóng
          </button>
        </div>
      </div>
    </Modal>
  )
}
