import { Offcanvas } from 'bootstrap';
import { useEffect, useRef } from 'react';
import { NavLink, Outlet, useLocation } from 'react-router-dom';
import { useAuth } from '../context/AuthContext';
import { AboutDialog } from './AboutDialog';

interface NavItemProps {
  to: string
  icon: string
  label: string
}

function NavItem({ to, icon, label }: NavItemProps) {
  return (
    <NavLink
      to={to}
      className={({ isActive }) =>
        'nav-link mb-1 rounded px-3 py-2 d-flex align-items-center gap-2 ' +
        (isActive ? 'bg-primary text-white' : 'text-white-50 link-light')
      }
      style={{ fontSize: '0.9rem' }}
    >
      <i className={`bi bi-${icon}`} style={{ fontSize: '1rem' }} />
      {label}
    </NavLink>
  )
}

function NavSection({ label }: { label: string }) {
  return (
    <div
      className="text-uppercase text-secondary mt-3 mb-1 px-3"
      style={{ fontSize: '0.7rem', letterSpacing: '0.08em' }}
    >
      {label}
    </div>
  )
}

export function Layout() {
  const { logout, authMethods } = useAuth()
  const hasPasswordAuth = authMethods.includes('basic') || authMethods.includes('bearer')

  const location = useLocation()

  const navRef = useRef<HTMLElement>(null)

  // Signing out replaces the whole layout: an open drawer must not leave the page's scrolling disabled.
  useEffect(() => {
    const el = navRef.current
    return () => {
      if (el) Offcanvas.getInstance(el)?.hide()
    }
  }, [])

  // The drawer (small screens) closes once a page was picked.
  useEffect(() => {
    const el = document.getElementById('appSidebar')
    if (el) Offcanvas.getInstance(el)?.hide()
  }, [location.pathname])

  return (
    <div className="app-shell d-flex flex-column flex-md-row" style={{ minHeight: '100vh' }}>
      {/* ── Top bar (small screens) ─────────────────────────── */}
      <header className="d-md-none d-flex align-items-center gap-3 px-3 py-2 text-white flex-shrink-0" style={{ background: '#1e2030' }}>
        <button
          className="btn btn-sm btn-outline-light border-0 fs-5 py-0"
          type="button"
          aria-label="Open the menu"
          data-bs-toggle="offcanvas"
          data-bs-target="#appSidebar"
          aria-controls="appSidebar"
        >
          <i className="bi bi-list" />
        </button>
        <span className="d-flex align-items-center gap-2">
          <i className="bi bi-box-fill text-primary fs-5" />
          <span className="fs-5 fw-bold">Caker</span>
        </span>
      </header>

      {/* ── Sidebar ─────────────────────────────────────────── */}
      <nav
        ref={navRef}
        id="appSidebar"
        tabIndex={-1}
        className="app-sidebar offcanvas-md offcanvas-start d-flex flex-column py-3 px-2 text-white flex-shrink-0"
      >
        {/* Brand */}
        <NavLink
          to="/dashboard"
          className="d-flex align-items-center gap-2 mb-3 px-3 text-decoration-none"
        >
          <i className="bi bi-box-fill text-primary fs-5" />
          <span className="fs-5 fw-bold text-white">Caker</span>
        </NavLink>

        <NavItem to="/dashboard" icon="speedometer2" label="Dashboard" />

        <NavSection label="Compute" />
        <NavItem to="/instances" icon="hdd-stack" label="Instances" />
        <NavItem to="/images" icon="layers" label="Images" />
        <NavItem to="/remotes" icon="cloud-arrow-down" label="Remotes" />
        <NavItem to="/networks" icon="diagram-3" label="Networks" />

        <NavSection label="Monitor" />
        <NavItem to="/operations" icon="clock-history" label="Operations" />

        <NavSection label="Security" />
        <NavItem to="/auth/groups" icon="people-fill" label="Groups" />
        <NavItem to="/auth/identities" icon="person-badge" label="Identities" />
        <NavItem to="/certificates" icon="shield-lock" label="Certificates" />

        {/* Bottom actions */}
        <div className="mt-auto d-flex flex-column gap-1">
          <button
            className="nav-link rounded px-3 py-2 d-flex align-items-center gap-2 text-white-50 link-light border-0 bg-transparent w-100 text-start"
            style={{ fontSize: '0.9rem' }}
            data-bs-toggle="modal"
            data-bs-target="#aboutModal"
          >
            <i className="bi bi-info-circle" style={{ fontSize: '1rem' }} />
            About
          </button>
          {/* Sign out — only when password auth is active (not mTLS-only) */}
          {hasPasswordAuth && (
            <button
              onClick={logout}
              className="nav-link rounded px-3 py-2 d-flex align-items-center gap-2 text-white-50 link-light border-0 bg-transparent w-100 text-start"
              style={{ fontSize: '0.9rem' }}
            >
              <i className="bi bi-box-arrow-left" style={{ fontSize: '1rem' }} />
              Sign out
            </button>
          )}
        </div>
      </nav>

      {/* Outside the drawer: inside it the modal's backdrop (z-index 1050) would cover the dialog (the drawer's stacking context is 1045). */}
      <AboutDialog id="aboutModal" />

      {/* ── Main content ────────────────────────────────────── */}
      <main className="app-main flex-grow-1 bg-light overflow-auto" style={{ position: 'relative' }}>
        <div className="p-3 p-md-4">
          <Outlet />
        </div>
      </main>
    </div>
  )
}
