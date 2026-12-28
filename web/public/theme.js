// Before the first paint, so a theme set against the system's doesn't flash. See src/state/settings.ts.
try {
  const { theme } = JSON.parse(localStorage.getItem('privsong.settings')) ?? {}
  if (theme === 'light' || theme === 'dark') document.documentElement.dataset.theme = theme
} catch { /* the system's theme will do */ }
