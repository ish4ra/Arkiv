// Sizes the 900-unit canvas to the requested output (?w=1600&h=900) and
// zooms it to fit. Shared by every poster. Design-time only.
(() => {
  const q = new URLSearchParams(location.search);
  const w = Number(q.get('w') || 1600), h = Number(q.get('h') || 900);
  const stage = document.querySelector('.stage');
  stage.style.setProperty('--W', Math.round(900 * w / h) + 'px');
  stage.style.zoom = h / 900;
  document.documentElement.style.width = document.body.style.width = w + 'px';
  document.documentElement.style.height = document.body.style.height = h + 'px';
  document.body.dataset.aspect = (w / h > 1.85) ? 'wide' : 'standard';
})();
