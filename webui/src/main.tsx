import 'bootstrap-icons/font/bootstrap-icons.min.css';
import 'bootstrap/dist/css/bootstrap.min.css';
// One copy of Bootstrap's JS: the pages import `Modal`/`Offcanvas` from 'bootstrap', and a second copy (the bundle) would
// run every data-bs-* handler twice (two drawers, two backdrops).
import 'bootstrap';
import './layout.css';

import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import App from './App';

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <App />
  </StrictMode>,
)
