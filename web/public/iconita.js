// Lets the owner put their own icon on the Home Screen without uploading it: the picture is turned into a
// 180×180 PNG on the phone and set as a data: apple-touch-icon, which Safari reads for "Add to Home Screen".
const SIZE = 180;
const KEY = 'newsro-home-icon';
const $ = (id) => document.getElementById(id);

// If iOS ever opens this page from the Home Screen, go to the app.
if (navigator.standalone || matchMedia('(display-mode: standalone)').matches) location.replace('/');

function apply(dataURL) {
  document.querySelector('link[rel="apple-touch-icon"]').href = dataURL;
  $('preview').src = dataURL;
  $('status').textContent = 'Iconița e pregătită.';
  $('steps').hidden = false;
}

/** Square around the solid pixels: Mac icons have a transparent margin and a soft shadow, which iOS would show as black. */
function solidBounds(ctx, w, h) {
  const { data } = ctx.getImageData(0, 0, w, h);
  let left = w, top = h, right = -1, bottom = -1;
  for (let y = 0; y < h; y++) {
    for (let x = 0; x < w; x++) {
      if (data[(y * w + x) * 4 + 3] < 230) continue;
      if (x < left) left = x;
      if (x > right) right = x;
      if (y < top) top = y;
      if (y > bottom) bottom = y;
    }
  }
  if (right < 0) return { x: 0, y: 0, w, h };
  return { x: left, y: top, w: right - left + 1, h: bottom - top + 1 };
}

function canvas(w, h) {
  const c = document.createElement('canvas');
  c.width = w;
  c.height = h;
  return c;
}

function makeIcon(img) {
  const scale = Math.min(1, 1024 / Math.max(img.naturalWidth, img.naturalHeight));
  const src = canvas(Math.round(img.naturalWidth * scale), Math.round(img.naturalHeight * scale));
  const sctx = src.getContext('2d', { willReadFrequently: true });
  sctx.drawImage(img, 0, 0, src.width, src.height);
  const b = solidBounds(sctx, src.width, src.height);

  const out = canvas(SIZE, SIZE);
  const ctx = out.getContext('2d');
  ctx.imageSmoothingQuality = 'high';
  ctx.fillStyle = '#fff';
  ctx.fillRect(0, 0, SIZE, SIZE);
  // An enlarged copy underneath fills the rounded corners with the icon's own edge colours.
  const grow = SIZE * 0.2;
  ctx.drawImage(src, b.x, b.y, b.w, b.h, -grow, -grow, SIZE + 2 * grow, SIZE + 2 * grow);
  ctx.drawImage(src, b.x, b.y, b.w, b.h, 0, 0, SIZE, SIZE);
  return out.toDataURL('image/png');
}

$('file').addEventListener('change', async (event) => {
  const file = event.target.files[0];
  if (!file) return;
  const url = URL.createObjectURL(file);
  try {
    const img = new Image();
    img.src = url;
    await img.decode();
    const icon = makeIcon(img);
    apply(icon);
    try { localStorage.setItem(KEY, icon); } catch { /* private mode: works until the page is closed */ }
  } catch {
    $('status').textContent = 'Imaginea nu a putut fi citită. Alege un PNG sau un JPG.';
  } finally {
    URL.revokeObjectURL(url);
  }
});

try {
  const saved = localStorage.getItem(KEY);
  if (saved) apply(saved);
} catch { /* storage unavailable */ }
