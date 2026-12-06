import { useEffect, useRef, useState } from 'react'
import { api, rowsOf } from '../../shared/api'
import { dateTime } from '../../shared/format'
import { Empty, ErrorState, Loading } from '../../shared/ui'
import { Icons } from '../../shared/icons'

const newClientId = () =>
  globalThis.crypto?.randomUUID?.() || `provider-${Date.now()}-${Math.random()}`

export default function MessagesPage({ token, initialConversation, onOpened }) {
  const [conversations, setConversations] = useState([])
  const [active, setActive] = useState(initialConversation || null)
  const [messages, setMessages] = useState([])
  const [loading, setLoading] = useState(true)
  const [refreshing, setRefreshing] = useState(false)
  const [error, setError] = useState('')
  const [content, setContent] = useState('')
  const [pending, setPending] = useState(null)
  const [mobileShowThread, setMobileShowThread] = useState(Boolean(initialConversation))

  const activeRef = useRef(active)
  activeRef.current = active

  const loadInbox = async (manual = false) => {
    if (manual) setRefreshing(true)
    try {
      setConversations(rowsOf(await api('/conversations?page=0&size=20', {}, token)))
      setError('')
    } catch (e) {
      setError(e.message)
    } finally {
      setLoading(false)
      setRefreshing(false)
    }
  }

  const open = async (conv, { switchMobileView = true } = {}) => {
    if (!conv) return
    setActive(conv)
    if (switchMobileView) setMobileShowThread(true)
    try {
      const id = conv.id
      const list = rowsOf(await api(`/conversations/${id}/messages?size=50`, {}, token))
      setMessages(list)
      await api(`/conversations/${id}/read`, { method: 'POST' }, token)
      loadInbox()
    } catch (e) {
      setError(e.message)
    }
  }

  useEffect(() => {
    loadInbox()
  }, [token])

  useEffect(() => {
    if (initialConversation) {
      open(initialConversation, { switchMobileView: true })
    }
  }, [initialConversation])

  useEffect(() => {
    if (!active) return
    const tick = () => {
      if (document.visibilityState === 'visible' && activeRef.current) {
        open(activeRef.current, { switchMobileView: false })
      }
    }
    const id = setInterval(tick, 5000)
    window.addEventListener('focus', tick)
    return () => {
      clearInterval(id)
      window.removeEventListener('focus', tick)
    }
  }, [active?.id])

  async function send(retry = pending) {
    const text = (retry?.content ?? content).trim()
    if (!text || !active) return
    const clientMessageId = retry?.clientMessageId || newClientId()
    setPending({ content: text, clientMessageId })
    if (!retry) setContent('')
    try {
      await api(
        `/conversations/${active.id}/messages`,
        { method: 'POST', body: JSON.stringify({ content: text, clientMessageId }) },
        token
      )
      setPending(null)
      open(active, { switchMobileView: false })
      onOpened?.()
    } catch (e) {
      setError(e.message)
    }
  }

  return (
    <div className="messages-page">
      <header className="page-header">
        <div className="page-header-left">
          <div className="page-title-row">
            <h1 className="page-title">Tin nhắn khách hàng</h1>
            <span className="badge badge-neutral">{conversations.length} hội thoại</span>
          </div>
          <p className="page-subtitle">
            Trao đổi trực tiếp với khách hàng theo từng lịch hẹn chăm sóc thú cưng.
          </p>
        </div>
        <div className="page-header-actions">
          <button
            type="button"
            className="btn-secondary"
            onClick={() => loadInbox(true)}
            disabled={refreshing || loading}
          >
            <Icons.Refresh size={16} className={refreshing ? 'animate-spin' : ''} />
            <span>{refreshing ? 'Đang làm mới…' : 'Làm mới'}</span>
          </button>
        </div>
      </header>

      {error && <ErrorState error={error} retry={() => loadInbox(true)} />}

      <section className={`inbox-shell ${mobileShowThread && active ? 'is-thread-open' : ''}`}>
        <aside className="inbox-list">
          {loading ? (
            <Loading />
          ) : conversations.length ? (
            conversations.map(c => (
              <button
                key={c.id}
                type="button"
                className={`conversation-row ${active?.id === c.id ? 'active' : ''}`}
                onClick={() => {
                  setMessages([])
                  open(c, { switchMobileView: true })
                }}
              >
                <div className="conversation-row-main">
                  <strong>{c.customer_name || 'Khách hàng'}</strong>
                  <span>{c.service_name || `Booking #${c.booking_id}`}</span>
                  <p>{c.last_message || 'Chưa có tin nhắn'}</p>
                </div>
                <div className="conversation-row-meta">
                  <small>{dateTime(c.last_message_at || c.created_at)}</small>
                  {Number(c.unread_count) > 0 && (
                    <b className="chat-unread-badge">{c.unread_count}</b>
                  )}
                </div>
              </button>
            ))
          ) : (
            <Empty
              icon={<Icons.Chat size={36} />}
              title="Chưa có cuộc trò chuyện"
              note="Mở chat từ chi tiết booking để bắt đầu trao đổi với khách hàng."
            />
          )}
        </aside>

        <div className="chat-panel">
          {active ? (
            <>
              <div className="chat-heading">
                <button
                  type="button"
                  className="btn-secondary btn-sm inbox-back-btn"
                  onClick={() => setMobileShowThread(false)}
                >
                  <Icons.ArrowLeft size={14} />
                  <span>Hội thoại</span>
                </button>
                <div className="chat-heading-info">
                  <b>{active.customer_name || 'Khách hàng'}</b>
                  <span>{active.service_name || `Booking #${active.booking_id}`}</span>
                </div>
              </div>
              <div className="message-history">
                {messages.map(m => (
                  <article
                    className={`message-bubble ${
                      String(m.sender_profile_id) === String(active.provider_profile_id)
                        ? 'outgoing'
                        : 'incoming'
                    }`}
                    key={m.id}
                  >
                    <p>{m.recalled_at ? 'Tin nhắn đã được thu hồi' : m.content}</p>
                    <small>{dateTime(m.sent_at)}</small>
                  </article>
                ))}
                {pending && (
                  <article className="message-bubble outgoing pending">
                    <p>{pending.content}</p>
                    <small>Đang gửi…</small>
                  </article>
                )}
              </div>
              <form
                className="chat-composer"
                onSubmit={e => {
                  e.preventDefault()
                  send()
                }}
              >
                <textarea
                  id="chat-message"
                  aria-label="Tin nhắn"
                  value={content}
                  maxLength="2000"
                  placeholder="Nhập tin nhắn phản hồi khách hàng…"
                  onChange={e => setContent(e.target.value)}
                />
                <div className="chat-composer-actions">
                  {pending && (
                    <button
                      type="button"
                      className="btn-secondary"
                      onClick={() => send(pending)}
                    >
                      Gửi lại
                    </button>
                  )}
                  <button
                    type="submit"
                    className="btn-primary"
                    disabled={!content.trim() || !!pending}
                  >
                    Gửi
                  </button>
                </div>
              </form>
            </>
          ) : (
            <Empty
              icon={<Icons.Chat size={36} />}
              title="Chọn một cuộc trò chuyện"
              note="Danh sách hội thoại với khách hàng hiển thị ở cột bên trái."
            />
          )}
        </div>
      </section>
    </div>
  )
}
