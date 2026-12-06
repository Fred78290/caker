import { forwardRef, useCallback, useEffect, useImperativeHandle, useLayoutEffect, useRef, useState } from 'react';
import { VncScreen, VncScreenHandle } from 'react-vnc';
import { operationWsUrl } from '../utils/websocket';

interface Props {
  operationId: string
  fds: Record<string, string>
  onDisconnected?: () => void
  onConnected?: () => void
  /** Watch only: no keyboard or pointer input reaches the VM. */
  viewOnly?: boolean
  /** Scale the picture to the container instead of resizing the guest display. */
  scale?: boolean
}

// X11 keysyms of the keys a phone's keyboard doesn't have or doesn't report.
const KEYSYM: Record<string, [number, string]> = {
  Backspace: [0xff08, 'Backspace'],
  Tab: [0xff09, 'Tab'],
  Enter: [0xff0d, 'Enter'],
  Escape: [0xff1b, 'Escape'],
  Delete: [0xffff, 'Delete'],
  ArrowLeft: [0xff51, 'ArrowLeft'],
  ArrowUp: [0xff52, 'ArrowUp'],
  ArrowRight: [0xff53, 'ArrowRight'],
  ArrowDown: [0xff54, 'ArrowDown'],
}
const CONTROL_L = 0xffe3
const ALT_L = 0xffe9

function charKeysym(ch: string): number {
  const cp = ch.codePointAt(0) ?? 0
  return cp < 0x100 ? cp : 0x01000000 + cp
}

export interface VGAConsoleHandle {
  toggleFullScreen: () => void
}

export const VGAConsole = forwardRef<VGAConsoleHandle, Props>(
  function VGAConsole({ operationId, fds, onDisconnected, onConnected, viewOnly = false, scale = false }, ref) {
    const containerRef = useRef<HTMLDivElement>(null)
    const vncRef = useRef<VncScreenHandle>(null)
    const [status, setStatus] = useState<'connecting' | 'connected' | 'error'>('connecting')
    const [errorMsg, setErrorMsg] = useState('')
    const isIntentionalDisconnect = useRef(false)

    const url = operationWsUrl(operationId, fds['0'])
    const vncPassword: string = fds['vnc-password'] ?? ''
    const vncCredentials = vncPassword
      ? { username: '', password: vncPassword, target: '' }
      : undefined

    // useLayoutEffect cleanups are synchronous and fire before any useEffect
    // cleanup in the subtree, so the flag is set before VncScreen's disconnect.
    useLayoutEffect(() => {
      isIntentionalDisconnect.current = false
      return () => {
        isIntentionalDisconnect.current = true
      }
    }, [url])

    // Soft keyboard (phones): a hidden textarea takes the focus so the system keyboard opens, and what is typed is sent to the VM.
    const inputRef = useRef<HTMLTextAreaElement>(null)
    const [keyboardOpen, setKeyboardOpen] = useState(false)
    const [ctrl, setCtrlState] = useState(false)
    const [alt, setAltState] = useState(false)
    // Read synchronously by the send functions: one input event can hold several characters, and only the first one gets the modifiers.
    const modifiers = useRef({ ctrl: false, alt: false })

    const setCtrl = useCallback((on: boolean) => {
      modifiers.current.ctrl = on
      setCtrlState(on)
    }, [])

    const setAlt = useCallback((on: boolean) => {
      modifiers.current.alt = on
      setAltState(on)
    }, [])

    const sendWithModifiers = useCallback((send: () => void) => {
      const vnc = vncRef.current
      if (!vnc) return
      const { ctrl: withCtrl, alt: withAlt } = modifiers.current
      // Ctrl and Alt are one-shot, like on a phone's accessory bar.
      if (withCtrl) setCtrl(false)
      if (withAlt) setAlt(false)
      if (withCtrl) vnc.sendKey(CONTROL_L, 'ControlLeft', true)
      if (withAlt) vnc.sendKey(ALT_L, 'AltLeft', true)
      send()
      if (withAlt) vnc.sendKey(ALT_L, 'AltLeft', false)
      if (withCtrl) vnc.sendKey(CONTROL_L, 'ControlLeft', false)
    }, [setCtrl, setAlt])

    const sendNamedKey = useCallback((name: string) => {
      const key = KEYSYM[name]
      if (key) sendWithModifiers(() => vncRef.current?.sendKey(key[0], key[1]))
    }, [sendWithModifiers])

    const sendText = useCallback((text: string) => {
      for (const ch of Array.from(text)) {
        if (ch === '\n' || ch === '\r') sendNamedKey('Enter')
        else sendWithModifiers(() => vncRef.current?.sendKey(charKeysym(ch), ''))
      }
    }, [sendNamedKey, sendWithModifiers])

    const flushInput = useCallback(() => {
      const el = inputRef.current
      if (!el || !el.value) return
      const text = el.value
      el.value = ''
      sendText(text)
    }, [sendText])

    const toggleKeyboard = useCallback(() => {
      const el = inputRef.current
      if (!el) return
      if (document.activeElement === el) el.blur()
      else el.focus()
    }, [])

    // React doesn't expose the native `beforeinput` for deletions, and an Android keyboard reports Backspace only that way (even
    // when the box is empty). A Backspace `keydown` that is handled is prevented, so this never fires twice for one key.
    useEffect(() => {
      const el = inputRef.current
      if (!el) return
      const onBeforeInput = (e: InputEvent) => {
        if (e.inputType === 'deleteContentBackward' && !e.isComposing) {
          e.preventDefault()
          sendNamedKey('Backspace')
        }
      }
      el.addEventListener('beforeinput', onBeforeInput)
      return () => el.removeEventListener('beforeinput', onBeforeInput)
    }, [sendNamedKey, viewOnly])

    // iPhone's Safari has no Fullscreen API for an element: the console then fills the viewport instead (position: fixed).
    const [pseudoFull, setPseudoFull] = useState(false)

    const toggleFullScreen = useCallback(() => {
      const el = containerRef.current as (HTMLDivElement & { webkitRequestFullscreen?: () => void }) | null
      if (!el) return
      const doc = document as Document & { webkitFullscreenElement?: Element; webkitExitFullscreen?: () => void }
      const nativeElement = document.fullscreenElement ?? doc.webkitFullscreenElement
      if (nativeElement) {
        if (document.exitFullscreen) document.exitFullscreen().catch(console.error)
        else doc.webkitExitFullscreen?.()
        return
      }
      if (pseudoFull) {
        setPseudoFull(false)
      } else if (el.requestFullscreen) {
        el.requestFullscreen().catch(() => setPseudoFull(true))
      } else if (el.webkitRequestFullscreen) {
        el.webkitRequestFullscreen()
      } else {
        setPseudoFull(true)
      }
    }, [pseudoFull])

    useEffect(() => {
      if (!pseudoFull) return
      const onKey = (e: KeyboardEvent) => { if (e.key === 'Escape') setPseudoFull(false) }
      window.addEventListener('keydown', onKey)
      return () => window.removeEventListener('keydown', onKey)
    }, [pseudoFull])

    useImperativeHandle(ref, () => ({ toggleFullScreen }), [toggleFullScreen])

    return (
      <div
        ref={containerRef}
        style={
          pseudoFull
            ? { position: 'fixed', inset: 0, width: '100vw', height: '100dvh', zIndex: 2000, background: '#000' }
            : { position: 'relative', width: '100%', height: '100%', background: '#000' }
        }
      >
        {/* Status overlay */}
        <div
          style={{
            position: 'absolute',
            inset: 0,
            display: status === 'connecting' || status === 'error' ? 'flex' : 'none',
            alignItems: 'center',
            justifyContent: 'center',
            background: status === 'connecting'
              ? 'rgba(0,0,0,0.7)'
              : status === 'error'
              ? 'rgba(0,0,0,0.8)'
              : 'transparent',
            color: status === 'error' ? '#f38ba8' : '#fff',
            zIndex: 10,
            flexDirection: 'column',
            gap: status === 'error' ? 8 : 12,
            padding: status === 'error' ? 24 : undefined,
            textAlign: status === 'error' ? 'center' : undefined,
            pointerEvents: 'none',
            opacity: status === 'connecting' || status === 'error' ? 1 : 0,
            transition: 'opacity 0.3s',
          }}
        >
          {status === 'connecting' && <><div className="spinner-border text-primary" /><span>Connecting to VGA console…</span></>}
          {status === 'error' && <><i className="bi bi-exclamation-triangle fs-2" /><span>{errorMsg || 'VGA console error'}</span></>}
        </div>
        {/* key=url forces a full remount when the session changes */}
        <VncScreen
          key={url}
          ref={vncRef}
          url={url}
          rfbOptions={vncCredentials ? { credentials: vncCredentials } : undefined}
          scaleViewport={scale}
          resizeSession={!scale}
          viewOnly={viewOnly}
          focusOnClick={!viewOnly}
          showDotCursor={false}
          style={{ width: '100%', height: '100%' }}
          onConnect={() => {
            setStatus('connected')
            onConnected?.()
            window.setTimeout(() => vncRef.current?.focus(), 0)
          }}
          onDisconnect={() => {
            if (isIntentionalDisconnect.current) return
            setStatus('error')
            setErrorMsg('VNC connection lost')
            onDisconnected?.()
          }}
          onCredentialsRequired={() => {
            if (vncCredentials) {
              vncRef.current?.sendCredentials(vncCredentials)
            } else {
              setStatus('error')
              setErrorMsg('VNC server requires a password but none was provided')
              onDisconnected?.()
              isIntentionalDisconnect.current = true
              vncRef.current?.disconnect()
            }
          }}
        />
        {!viewOnly && (
          <>
            {/* Takes the focus so the system keyboard opens; the typed text goes to the VM. */}
            <textarea
              ref={inputRef}
              aria-label="Keyboard input"
              autoCapitalize="off"
              autoCorrect="off"
              autoComplete="off"
              spellCheck={false}
              rows={1}
              style={{ position: 'absolute', left: 0, bottom: 0, width: 1, height: 1, opacity: 0.01, border: 0, padding: 0, resize: 'none', fontSize: 16 }}
              onFocus={() => setKeyboardOpen(true)}
              onBlur={() => setKeyboardOpen(false)}
              onKeyDown={(e) => {
                if (e.nativeEvent.isComposing) return
                if (KEYSYM[e.key]) {
                  e.preventDefault()
                  sendNamedKey(e.key)
                } else if (e.key.length === 1 && (modifiers.current.ctrl || modifiers.current.alt || e.ctrlKey || e.altKey || e.metaKey)) {
                  e.preventDefault()
                  const vnc = vncRef.current
                  const hwCtrl = e.ctrlKey && !modifiers.current.ctrl
                  const hwAlt = e.altKey && !modifiers.current.alt
                  if (hwCtrl) vnc?.sendKey(CONTROL_L, 'ControlLeft', true)
                  if (hwAlt) vnc?.sendKey(ALT_L, 'AltLeft', true)
                  sendWithModifiers(() => vnc?.sendKey(charKeysym(e.key), ''))
                  if (hwAlt) vnc?.sendKey(ALT_L, 'AltLeft', false)
                  if (hwCtrl) vnc?.sendKey(CONTROL_L, 'ControlLeft', false)
                }
              }}
              onInput={() => {
                const el = inputRef.current
                if (el && !(el.dataset.composing === '1')) flushInput()
              }}
              onCompositionStart={() => { if (inputRef.current) inputRef.current.dataset.composing = '1' }}
              onCompositionEnd={() => {
                if (inputRef.current) inputRef.current.dataset.composing = '0'
                flushInput()
              }}
            />
            <div className="d-flex flex-wrap gap-1" style={{ position: 'absolute', top: 8, left: 8, zIndex: 11, maxWidth: 'calc(100% - 100px)' }}>
              {/* A tap on a button must not take the focus from the keyboard box. */}
              <button
                type="button"
                className={`btn btn-sm shadow ${keyboardOpen ? 'btn-primary' : 'btn-dark'}`}
                title={keyboardOpen ? 'Hide the keyboard' : 'Show the keyboard'}
                onPointerDown={(e) => e.preventDefault()}
                onClick={toggleKeyboard}
              >
                <i className="bi bi-keyboard" />
              </button>
              {keyboardOpen && (
                <>
                  {(['Escape', 'Tab'] as const).map((k) => (
                    <button key={k} type="button" className="btn btn-sm btn-dark shadow" onPointerDown={(e) => e.preventDefault()} onClick={() => sendNamedKey(k)}>
                      {k === 'Escape' ? 'Esc' : 'Tab'}
                    </button>
                  ))}
                  <button type="button" className={`btn btn-sm shadow ${ctrl ? 'btn-primary' : 'btn-dark'}`} onPointerDown={(e) => e.preventDefault()} onClick={() => setCtrl(!modifiers.current.ctrl)}>
                    Ctrl
                  </button>
                  <button type="button" className={`btn btn-sm shadow ${alt ? 'btn-primary' : 'btn-dark'}`} onPointerDown={(e) => e.preventDefault()} onClick={() => setAlt(!modifiers.current.alt)}>
                    Alt
                  </button>
                  {([['ArrowLeft', 'bi-arrow-left'], ['ArrowUp', 'bi-arrow-up'], ['ArrowDown', 'bi-arrow-down'], ['ArrowRight', 'bi-arrow-right']] as const).map(([k, icon]) => (
                    <button key={k} type="button" className="btn btn-sm btn-dark shadow" onPointerDown={(e) => e.preventDefault()} onClick={() => sendNamedKey(k)}>
                      <i className={`bi ${icon}`} />
                    </button>
                  ))}
                </>
              )}
            </div>
          </>
        )}
        {pseudoFull && (
          <button
            type="button"
            className="btn btn-dark btn-sm shadow"
            style={{ position: 'absolute', top: 8, right: 8, zIndex: 11 }}
            title="Exit full screen"
            onClick={() => setPseudoFull(false)}
          >
            <i className="bi bi-fullscreen-exit me-1" />
            Exit
          </button>
        )}
      </div>
    )
  }
)
